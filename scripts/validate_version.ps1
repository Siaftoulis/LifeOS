param(
    [switch]$Sync,
    [string]$ExpectTag = ""
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$masterPath = Join-Path $repoRoot "version.json"
$ledgerPath = Join-Path $repoRoot "releases\history.json"
$agentVerPath = Join-Path $repoRoot ".agent\version.json"
$pubspecPath = Join-Path $repoRoot "client\pubspec.yaml"
$assetsVerPath = Join-Path $repoRoot "client\assets\version.json"
$webVerPath = Join-Path $repoRoot "backend\host-daemon\web\version.json"

function Assert-SemVer {
    param([string]$Value, [string]$Label)
    $clean = $Value.Trim() -replace '^v', ''
    $pattern = '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-((?:0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*)(?:\.(?:0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*))*))?(\+([0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*))?$'
    if (-not ($clean -match $pattern)) {
        throw "Invalid SemVer 2.0.0 in ${Label}: '$Value'"
    }
    return $clean
}

if (-not (Test-Path $masterPath)) {
    throw "Authoritative version source missing: $masterPath"
}

$master = Get-Content $masterPath -Raw | ConvertFrom-Json
$ver = Assert-SemVer -Value $master.version -Label "version.json"
$build = [int]$master.build_number
if ($build -lt 0) {
    throw "build_number must be non-negative, got $build"
}

if ($ExpectTag -ne "") {
    $expectedClean = Assert-SemVer -Value $ExpectTag -Label "expected tag"
    if ($expectedClean -ne $ver) {
        throw "Tag mismatch: tag '$ExpectTag' does not match version.json '$ver'"
    }
}

if ($Sync) {
    Write-Host "Syncing derived version files from root version.json ($ver+$build)..." -ForegroundColor Cyan
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)

    # 1. .agent/version.json
    $agentObj = [ordered]@{
        version      = $ver
        build_number = $build
    }
    [System.IO.File]::WriteAllText($agentVerPath, (($agentObj | ConvertTo-Json) + "`n"), $utf8NoBom)

    # 2. client/pubspec.yaml
    $pubspec = Get-Content $pubspecPath -Raw
    $pubspecUpdated = [regex]::Replace($pubspec, '(?m)^version:\s*\S+', "version: $ver+$build", 1)
    [System.IO.File]::WriteAllText($pubspecPath, $pubspecUpdated, $utf8NoBom)

    # 3. client/assets/version.json
    $assetsObj = [ordered]@{
        version      = $ver
        build_number = $build
        channel      = $master.channel
        api_version  = $master.api_version
        components   = $master.components
    }
    [System.IO.File]::WriteAllText($assetsVerPath, (($assetsObj | ConvertTo-Json -Depth 5) + "`n"), $utf8NoBom)

    # 4. backend/host-daemon/web/version.json
    if (Test-Path (Split-Path -Parent $webVerPath)) {
        $webObj = [ordered]@{
            app_name     = "lifeos_client"
            version      = $ver
            build_number = "$build"
            package_name = "lifeos_client"
        }
        [System.IO.File]::WriteAllText($webVerPath, ($webObj | ConvertTo-Json -Compress), $utf8NoBom)
    }
}

$errors = @()

# Validate .agent/version.json
if (Test-Path $agentVerPath) {
    $av = Get-Content $agentVerPath -Raw | ConvertFrom-Json
    if ($av.version -ne $ver -or [int]$av.build_number -ne $build) {
        $errors += ".agent/version.json drift: $($av.version)+$($av.build_number) != $ver+$build"
    }
} else {
    $errors += "Missing .agent/version.json"
}

# Validate client/pubspec.yaml
$pubMatch = [regex]::Match((Get-Content $pubspecPath -Raw), '(?m)^version:\s*(\S+)')
if (-not $pubMatch.Success) {
    $errors += "client/pubspec.yaml missing version declaration"
} elseif ($pubMatch.Groups[1].Value -ne "$ver+$build") {
    $errors += "client/pubspec.yaml drift: $($pubMatch.Groups[1].Value) != $ver+$build"
}

# Validate client/assets/version.json
if (Test-Path $assetsVerPath) {
    $asv = Get-Content $assetsVerPath -Raw | ConvertFrom-Json
    if ($asv.version -ne $ver -or [int]$asv.build_number -ne $build) {
        $errors += "client/assets/version.json drift: $($asv.version)+$($asv.build_number) != $ver+$build"
    }
} else {
    $errors += "Missing client/assets/version.json"
}

# Validate backend/host-daemon/web/version.json
if (Test-Path $webVerPath) {
    $wv = Get-Content $webVerPath -Raw | ConvertFrom-Json
    if ($wv.version -ne $ver -or [string]$wv.build_number -ne "$build") {
        $errors += "backend/host-daemon/web/version.json drift: $($wv.version)+$($wv.build_number) != $ver+$build"
    }
}

# Validate no stale hardcoded product version in backend/host-daemon/main.go /api/v1/ping
$mainGo = Get-Content (Join-Path $repoRoot "backend\host-daemon\main.go") -Raw
if ($mainGo -match '"version"\s*:\s*"[0-9]+\.[0-9]+\.[0-9]+"') {
    $errors += "Hardcoded version literal detected in backend/host-daemon/main.go"
}

# Validate immutable release ledger
if (Test-Path $ledgerPath) {
    $ledger = Get-Content $ledgerPath -Raw | ConvertFrom-Json
    $seenVer = @{}
    $seenTag = @{}
    foreach ($rel in $ledger.releases) {
        $rv = Assert-SemVer -Value $rel.version -Label "releases/history.json"
        if ($seenVer.ContainsKey($rv)) {
            $errors += "Duplicate version in releases/history.json: $rv"
        }
        $seenVer[$rv] = $rel.commit_sha
        if ($rel.tag) {
            if ($seenTag.ContainsKey($rel.tag)) {
                $errors += "Duplicate tag in releases/history.json: $($rel.tag)"
            }
            $seenTag[$rel.tag] = $true
        }
        if ([string]::IsNullOrWhiteSpace($rel.commit_sha)) {
            $errors += "Release $rv missing commit_sha in releases/history.json"
        }
    }
} else {
    $errors += "Missing releases/history.json"
}

if ($errors.Count -gt 0) {
    Write-Host "Version consistency validation FAILED:" -ForegroundColor Red
    foreach ($e in $errors) {
        Write-Host "  - $e" -ForegroundColor Red
    }
    exit 1
}

Write-Host "Version consistency validation PASSED: LifeOS v$ver (Build #$build)" -ForegroundColor Green
exit 0
