param(
    [ValidateSet("patch", "minor", "major", "none")]
    [string]$Bump = "none",
    [string]$Version = "",
    [string]$Message = "automated release and deploy"
)

$ErrorActionPreference = "Stop"
$workspaceRoot = $PSScriptRoot

Write-Host "========================================================" -ForegroundColor Cyan
Write-Host "         LifeOS Professional CI/CD Release Pipeline     " -ForegroundColor Cyan
Write-Host "========================================================" -ForegroundColor Cyan

# 1. Authoritative Version Management (root version.json)
$masterFile = "$workspaceRoot\version.json"
$validator = "$workspaceRoot\scripts\validate_version.ps1"

if (-not (Test-Path $masterFile)) {
    Write-Error "Authoritative version source not found: $masterFile"
    exit 1
}

$master = Get-Content $masterFile -Raw | ConvertFrom-Json
$currentVer = $master.version
$currentBuild = [int]$master.build_number

if ($Version -ne "") {
    $newVer = $Version.Trim() -replace '^v', ''
    $newBuild = $currentBuild + 1
} else {
    $parts = $currentVer.Split('.')
    $major = [bigint]::Parse($parts[0])
    $minor = [bigint]::Parse($parts[1])
    $patch = [bigint]::Parse($parts[2])

    if ($Bump -eq "patch") {
        $patch = [bigint]::Add($patch, 1)
        $newBuild = $currentBuild + 1
    } elseif ($Bump -eq "minor") {
        $minor = [bigint]::Add($minor, 1)
        $patch = [bigint]0
        $newBuild = $currentBuild + 1
    } elseif ($Bump -eq "major") {
        $major = [bigint]::Add($major, 1)
        $minor = [bigint]0
        $patch = [bigint]0
        $newBuild = $currentBuild + 1
    } else {
        $newBuild = $currentBuild + 1
    }
    $newVer = "$major.$minor.$patch"
}

$tagName = "v$newVer"

# Release immutability check: NEVER overwrite an existing published tag
$existingTag = git tag -l $tagName
if ($existingTag) {
    Write-Error "IMMUTABILITY VIOLATION: Git tag '$tagName' already exists! Published releases are immutable. Bump to a new version instead."
    exit 1
}

Write-Host "Current Version: v$currentVer (Build #$currentBuild)" -ForegroundColor Gray
Write-Host "Target Version : v$newVer (Build #$newBuild)" -ForegroundColor Green

# Update authoritative version.json and sync all derived files (UTF-8 without BOM)
$master.version = $newVer
$master.build_number = $newBuild
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($masterFile, (($master | ConvertTo-Json -Depth 10) + "`n"), $utf8NoBom)

& $validator -Sync
if ($LASTEXITCODE -ne 0) {
    Write-Error "Version sync/validation failed!"
    exit 1
}

# 1.5 Validate that .agent/RELEASE_NOTES.md has been updated for this version
$notesPath = "$workspaceRoot\.agent\RELEASE_NOTES.md"
if (-not (Test-Path $notesPath)) {
    Write-Error "Release notes file missing: $notesPath! Update .agent/RELEASE_NOTES.md before releasing."
    exit 1
}
$notesContent = Get-Content $notesPath -Raw
if (-not ($notesContent -match [regex]::Escape("v$newVer"))) {
    Write-Error "Release notes in $notesPath do not contain target version 'v$newVer'! Update .agent/RELEASE_NOTES.md with relevant release notes before proceeding."
    exit 1
}

# 2. Deploy to Server (pds-laptop-old)
Write-Host "`n>>> [STEP 1/3] Building and Deploying to Server (pds-laptop-old)..." -ForegroundColor Yellow
& "$workspaceRoot\deploy_server.ps1"
if ($LASTEXITCODE -ne 0) {
    Write-Error "Server deployment failed!"
    exit 1
}

# 3. Git Commit, Immutable Tag and Push
Write-Host "`n>>> [STEP 2/3] Committing and Tagging Git Release..." -ForegroundColor Yellow
Push-Location $workspaceRoot
git add version.json releases/history.json scripts/validate_version.ps1 docs/VERSIONING_AND_RELEASE_MANAGEMENT.md .agent/version.json .agent/RELEASE_NOTES.md .agent/AGENTS.md client/pubspec.yaml client/assets/version.json backend/host-daemon/web/version.json deploy_server.ps1 release_and_deploy.ps1 client/lib client/test client/android backend/host-daemon/main.go backend/host-daemon/main_test.go backend/host-daemon/internal/version backend/host-daemon/internal/system backend/host-daemon/internal/music AGENTS.md .github/workflows/release.yml
$commitMsg = 'release: v{0} (Build #{1}) - {2}' -f $newVer, $newBuild, $Message
git commit -m $commitMsg --allow-empty

git tag -a $tagName -m "LifeOS $tagName (Build #$newBuild)"
Write-Host "Created immutable annotated Git tag $tagName" -ForegroundColor Green

# 4. Push to GitHub
Write-Host "`n>>> [STEP 3/3] Pushing to GitHub (Triggers Cloud CI/CD for APK and Windows)..." -ForegroundColor Yellow
git push origin main
git push origin $tagName

Pop-Location

Write-Host "`n========================================================" -ForegroundColor Green
Write-Host " SUCCESS! Everything is automated and shipped:           " -ForegroundColor Green
Write-Host " 1. Web Portal LIVE:  https://pds-laptop-old.husky-forel.ts.net/" -ForegroundColor Cyan
Write-Host " 2. Linux Daemon:     Updated and running on pds-laptop-old" -ForegroundColor Cyan
Write-Host (' 3. GitHub Release:   https://github.com/Siaftoulis/LifeOS/releases/tag/' + $tagName) -ForegroundColor Cyan
Write-Host " 4. Actions Pipeline: https://github.com/Siaftoulis/LifeOS/actions" -ForegroundColor Cyan
Write-Host "========================================================" -ForegroundColor Green
