# Create an AES-256 encrypted backup of sandbox config, credentials and Claude config volume.
# Pure ASCII; compatible with Windows PowerShell 5.1 and PowerShell 7.
param(
    [string]$Root,
    [string]$OutputDir,
    [string]$VolumeName = 'cc-claude-config',
    [switch]$IncludeBinary,
    [Security.SecureString]$Password
)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
. (Join-Path $PSScriptRoot 'Common.ps1')
if ($VolumeName -notmatch '^[a-zA-Z0-9][a-zA-Z0-9_.-]*$') { throw "Invalid -VolumeName format: $VolumeName" }

Write-Host '============================================================'
Write-Host ' Claude Code Sandbox - Encrypted Backup (AES-256)'
Write-Host '============================================================'

$envFile = Join-Path $Root '.env'
$authFile = Join-Path $Root 'secrets\nm_auth.txt'
if (-not (Test-Path -LiteralPath $envFile)) { throw ".env not found at $envFile. Nothing to back up." }
if (-not (Test-Path -LiteralPath $authFile)) { throw "secrets\nm_auth.txt not found. Nothing to back up." }

$cfg = Get-SandboxConfig -Root $Root
$sevenZip = Get-SevenZipExe -AllowInstall

Ensure-DockerRunning -DockerExe $cfg.DockerExe
& $cfg.DockerExe image inspect cc-claude:1.0 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw "Docker image cc-claude:1.0 not found. Run OneClick-Setup.cmd first so the volume layout exists."
}

Write-Host ''
Write-Host '[IMPORTANT] This archive contains your proxy credentials and Claude login tokens,' -ForegroundColor Yellow
Write-Host '            protected by AES-256 encryption (password + file names encrypted).' -ForegroundColor Yellow
Write-Host '            Keep the archive and its password private.' -ForegroundColor Yellow
Write-Host '[IMPORTANT] Do NOT run Claude with the same account on two PCs at the same time.' -ForegroundColor Yellow
Write-Host '            Concurrent logins from two IPs can trigger risk control or invalidate tokens.' -ForegroundColor Yellow
Write-Host ''

$pass = $null
if ($Password) {
    $pass = ConvertFrom-SecureStringPlain -Secure $Password
    if ($pass.Length -lt 8) { throw 'Provided SecureString password must be at least 8 characters.' }
} else {
    while ($true) {
        $s1 = Read-Host 'Choose encryption password (minimum 8 characters, input hidden)' -AsSecureString
        $p1 = ConvertFrom-SecureStringPlain -Secure $s1
        if ($p1.Length -lt 8) {
            Write-Host 'Password must be at least 8 characters. Try again.' -ForegroundColor Yellow
            continue
        }
        $s2 = Read-Host 'Confirm encryption password' -AsSecureString
        $p2 = ConvertFrom-SecureStringPlain -Secure $s2
        if ($p1 -cne $p2) {
            Write-Host 'Passwords did not match. Try again.' -ForegroundColor Yellow
            continue
        }
        $pass = $p1
        break
    }
}

if (-not $OutputDir) { $OutputDir = Join-Path $Root 'backups' }
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$outFile = Join-Path $OutputDir ("sandbox-backup-$stamp.7z")

$stage = Join-Path $Root ('private-backup-staging-' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path (Join-Path $stage 'config\secrets') -Force | Out-Null
    $volOut = Join-Path $stage 'volume'
    New-Item -ItemType Directory -Path $volOut -Force | Out-Null

    Copy-Item -LiteralPath $envFile -Destination (Join-Path $stage 'config\.env') -Force
    Copy-Item -LiteralPath $authFile -Destination (Join-Path $stage 'config\secrets\nm_auth.txt') -Force

    Write-Host "[INFO] Exporting Docker volume $VolumeName (offline read-only snapshot)..."
    $runArgs = @(
        'run', '--rm', '-u', '0', '--network', 'none',
        '-v', "${VolumeName}:/src:ro",
        '-v', "${volOut}:/out",
        '--entrypoint', 'sh',
        'cc-claude:1.0',
        '-c', 'cd /src && tar -cf /out/claude-config.tar .'
    )
    & $cfg.DockerExe @runArgs | Out-Null
    $tarFile = Join-Path $volOut 'claude-config.tar'
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tarFile)) {
        throw 'Failed to export Docker volume cc-claude-config.'
    }

    if ($IncludeBinary) {
        $binDir = Join-Path $stage 'optional-bin'
        New-Item -ItemType Directory -Path $binDir -Force | Out-Null
        foreach ($f in @('claude-linux-x64', 'manifest.json', 'VERSION')) {
            $src = Join-Path $Root ("build\$f")
            if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src -Destination $binDir -Force }
        }
        Write-Host '[INFO] Included verified Claude binary in backup (-IncludeBinary).'
    }

    $manifest = [ordered]@{
        format        = 'claude-sandbox-backup-v1'
        created       = (Get-Date -Format 'o')
        configEnv     = 'config/.env'
        configAuth    = 'config/secrets/nm_auth.txt'
        volumeArchive = 'volume/claude-config.tar'
    }
    [System.IO.File]::WriteAllText((Join-Path $stage 'MANIFEST.json'), ($manifest | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))

    Write-Host '[INFO] Compressing with AES-256 and encrypted file names...'
    Push-Location -LiteralPath $stage
    try {
        & $sevenZip a -t7z -m0=lzma2 -mx=5 -mhe=on "-p$pass" -y $outFile '.\*' | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "7-Zip compression failed with exit code $LASTEXITCODE" }
    } finally {
        Pop-Location
    }

    if (-not (Test-Path -LiteralPath $outFile)) { throw 'Archive file was not created.' }
    $sizeMB = [math]::Round((Get-Item -LiteralPath $outFile).Length / 1MB, 2)
    Write-Host ''
    Write-Host "Backup created successfully: $outFile ($sizeMB MB)" -ForegroundColor Green
    Write-Host 'The backups/ folder is excluded by .gitignore. Copy this .7z file to your second PC safely.'
    Write-Host 'To restore on another PC: double-click Restore-Sandbox.cmd and pick the archive (or drag the .7z onto it).'
} finally {
    $pass = $null
    if (Test-Path -LiteralPath $stage) {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
    }
}
