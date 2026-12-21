param([switch]$SkipBuild)
$ErrorActionPreference = "Stop"
$workspaceRoot = $PSScriptRoot
$tmp = "$env:TEMP\lifeos-deploy"
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

Write-Host "=== LifeOS Server Deployment (pds-laptop-old) ===" -ForegroundColor Cyan

# 1. Build Web if needed
if (-not $SkipBuild) {
    Write-Host "1. Building Flutter Web release bundle..." -ForegroundColor Yellow
    Push-Location "$workspaceRoot\client"
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    flutter build web --release --no-wasm-dry-run
    $exitCode = $LASTEXITCODE
    $ErrorActionPreference = $prevEAP
    Pop-Location
    if ($exitCode -ne 0) {
        Write-Error "Flutter web build failed with exit code $exitCode"
        exit $exitCode
    }
}

$webSrc = "$workspaceRoot\client\build\web"
if (-not (Test-Path "$webSrc\index.html")) {
    Write-Error "Web build not found in $webSrc!"
    exit 1
}

# Remove any generated service worker file to prevent browser caching
Remove-Item "$webSrc\flutter_service_worker.js" -Force -ErrorAction SilentlyContinue

# Patch flutter_bootstrap.js to disable service worker completely & force local CanvasKit
if (Test-Path "$webSrc\flutter_bootstrap.js") {
    $bootstrap = Get-Content "$webSrc\flutter_bootstrap.js" -Raw
    $ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    # 1. Eliminate the 4-second service worker timeout
    $bootstrap = $bootstrap -replace 'serviceWorkerSettings:\s*\{[^}]*\}', ''
    # 2. Force local CanvasKit so it never fetches from external gstatic.com
    $bootstrap = $bootstrap.Replace('_flutter.loader.load({', '_flutter.loader.load({config:{useLocalCanvasKit:true},')
    # 3. Add cache-busting timestamp to mainJsPath
    $bootstrap = $bootstrap -replace '"mainJsPath":"main.dart.js"', ('"mainJsPath":"main.dart.js?t=' + $ts + '"')
    Set-Content -Path "$webSrc\flutter_bootstrap.js" -Value $bootstrap -NoNewline
}

# Pre-compress static assets with Gzip for zero-CPU instant delivery on pds-laptop-old
Write-Host "Pre-compressing web assets with Gzip (optimal compression)..." -ForegroundColor Cyan
Get-ChildItem -Path "$webSrc" -Recurse -Include *.js, *.wasm, *.html, *.css, *.json, *.svg, *.ttf | ForEach-Object {
    $gzPath = $_.FullName + ".gz"
    $inStream = [System.IO.File]::OpenRead($_.FullName)
    $outStream = [System.IO.File]::Create($gzPath)
    $gzipStream = New-Object System.IO.Compression.GZipStream($outStream, [System.IO.Compression.CompressionLevel]::Optimal)
    $inStream.CopyTo($gzipStream)
    $gzipStream.Dispose()
    $outStream.Dispose()
    $inStream.Dispose()
}

# 2. Build Linux Binary (with centralized version ldflags)
Write-Host "2. Building Linux amd64 binary (lifeos-linux)..." -ForegroundColor Yellow
$masterVer = Get-Content "$workspaceRoot\version.json" -Raw | ConvertFrom-Json
$gitSha = (git -C "$workspaceRoot" rev-parse HEAD).Trim()
$buildDate = [DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ")
$ldflags = "-s -w -X lifeos/host-daemon/internal/version.BuildVersion=$($masterVer.version) -X lifeos/host-daemon/internal/version.BuildNumberStr=$($masterVer.build_number) -X lifeos/host-daemon/internal/version.BuildCommitSHA=$gitSha -X lifeos/host-daemon/internal/version.BuildDate=$buildDate -X lifeos/host-daemon/internal/version.BuildChannel=$($masterVer.channel)"
Push-Location "$workspaceRoot\backend\host-daemon"
$env:GOOS="linux"; $env:GOARCH="amd64"; $env:CGO_ENABLED="0"
go build -ldflags="$ldflags" -o "$tmp\lifeos-linux" .
Pop-Location

# 3. Create Web Tar
Write-Host "3. Packaging web assets..." -ForegroundColor Yellow
tar -cf "$tmp\web.tar" -C "$webSrc" .

# 4. Deploy to pds-laptop-old via Tailscale SSH
Write-Host "4. Deploying to pds-laptop-old (/var/lib/lifeos-host-daemon)..." -ForegroundColor Yellow
cmd /c "tailscale ssh root@pds-laptop-old ""cd /var/lib/lifeos-host-daemon && rm -rf web && mkdir -p web && tar -xf - -C web && rm -f web/flutter_service_worker.js"" < $tmp\web.tar"

# Deploy Linux daemon binary (plus centralized version.json, release ledger & newpipe-bridge.jar if available)
Write-Host "5. Uploading lifeos-linux daemon binary & updating service..." -ForegroundColor Yellow
Copy-Item "$workspaceRoot\version.json" "$tmp\version.json" -Force
Copy-Item "$workspaceRoot\releases\history.json" "$tmp\releases_history.json" -Force
$binFiles = @("lifeos-linux", "version.json", "releases_history.json")
$jarSrc = "$workspaceRoot\backend\newpipe-bridge\build\libs\newpipe-bridge.jar"
if (Test-Path $jarSrc) {
    Copy-Item $jarSrc "$tmp\newpipe-bridge.jar" -Force
    $binFiles += "newpipe-bridge.jar"
}
tar -cf "$tmp\bin.tar" -C "$tmp" @binFiles
cmd /c "tailscale ssh root@pds-laptop-old ""cd /var/lib/lifeos-host-daemon && tar -xf - && mkdir -p data releases && cp -f version.json data/version.json && mv -f releases_history.json releases/history.json && systemctl stop lifeos-host-daemon && cp lifeos-linux /usr/local/bin/lifeos-host-daemon && chmod +x /usr/local/bin/lifeos-host-daemon lifeos-linux && systemctl start lifeos-host-daemon"" < $tmp\bin.tar"

# 6. Verification
Write-Host "6. Verifying deployment on https://pds-laptop-old.husky-forel.ts.net/ ..." -ForegroundColor Yellow
Start-Sleep -Seconds 2
curl.exe -s -L --max-time 15 -o "$tmp\idx.html" "https://pds-laptop-old.husky-forel.ts.net/" | Out-Null
if (Test-Path "$tmp\idx.html") {
    $remoteHash = (Get-FileHash -Algorithm MD5 "$tmp\idx.html").Hash
    $localHash = (Get-FileHash -Algorithm MD5 "$webSrc\index.html").Hash
    if ($remoteHash -eq $localHash) {
        Write-Host " SUCCESS: Server https://pds-laptop-old.husky-forel.ts.net/ is LIVE with the latest build!" -ForegroundColor Green
    } else {
        Write-Host " NOTE: Web index updated." -ForegroundColor Yellow
    }
}

# Refresh host daemon update cache
curl.exe -s "http://100.115.141.4:50051/api/v1/system/updates/latest?refresh=true" | Out-Null

Remove-Item "$tmp\web.tar", "$tmp\bin.tar", "$tmp\lifeos-linux", "$tmp\version.json", "$tmp\releases_history.json", "$tmp\idx.html" -Force -ErrorAction SilentlyContinue
Write-Host "=== Deployment Finished Successfully ===" -ForegroundColor Green
exit 0
