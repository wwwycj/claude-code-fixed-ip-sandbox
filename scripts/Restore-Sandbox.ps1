# Restore an encrypted backup produced by Backup-Sandbox.ps1 onto this PC.
# Pure ASCII; compatible with Windows PowerShell 5.1 and PowerShell 7.
param(
    [string]$ArchivePath,
    [string]$Root,
    [string]$VolumeName = 'cc-claude-config',
    [switch]$SkipStart,
    [switch]$SkipStop,
    [Security.SecureString]$Password,
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
. (Join-Path $PSScriptRoot 'Common.ps1')
if ($VolumeName -notmatch '^[a-zA-Z0-9][a-zA-Z0-9_.-]*$') { throw "Invalid -VolumeName format: $VolumeName" }

Write-Host '============================================================'
Write-Host ' Claude Code Sandbox - Restore from Encrypted Backup'
Write-Host '============================================================'

if (-not $ArchivePath) {
    $backupsDir = Join-Path $Root 'backups'
    $candidates = @()
    if (Test-Path -LiteralPath $backupsDir) {
        $candidates = @(Get-ChildItem -LiteralPath $backupsDir -Filter '*.7z' | Sort-Object LastWriteTime -Descending)
    }
    if ($candidates.Count -eq 0) {
        throw 'No backup archive specified. Drag a .7z backup onto Restore-Sandbox.cmd, or put .7z files in the backups folder.'
    }
    Write-Host 'Available backup archives in backups folder (newest first):'
    for ($i = 0; $i -lt $candidates.Count; $i++) {
        Write-Host ("  [{0}] {1}  ({2})" -f ($i + 1), $candidates[$i].Name, $candidates[$i].LastWriteTime)
    }
    $pick = (Read-Host 'Enter number to restore [default 1]').Trim()
    if (-not $pick) { $pick = '1' }
    $idx = 0
    if (-not [int]::TryParse($pick, [ref]$idx) -or $idx -lt 1 -or $idx -gt $candidates.Count) {
        throw "Invalid selection: $pick"
    }
    $ArchivePath = $candidates[$idx - 1].FullName
}

$ArchivePath = (Resolve-Path -LiteralPath $ArchivePath).Path
Write-Host ''
Write-Host "Archive to restore: $ArchivePath" -ForegroundColor Cyan
Write-Host 'WARNING: This will overwrite on THIS PC:' -ForegroundColor Yellow
Write-Host '  - .env and secrets/nm_auth.txt'
Write-Host '  - Docker volume cc-claude-config (Claude login state)'
Write-Host '  (Existing local versions are first saved to a git-ignored private-backup-before-restore folder.)'
Write-Host '  Stop any Claude sessions on your OLD PC before using the account here.' -ForegroundColor Yellow
if (-not $Force) {
    $confirm = Read-Host 'Type YES in capital letters to continue'
    if ($confirm -ne 'YES') { Write-Host 'Cancelled. Nothing was changed.'; exit 0 }
}

$sevenZip = Get-SevenZipExe -AllowInstall
$pass = $null
if ($Password) {
    $pass = ConvertFrom-SecureStringPlain -Secure $Password
} else {
    $s1 = Read-Host 'Archive password (input hidden)' -AsSecureString
    $pass = ConvertFrom-SecureStringPlain -Secure $s1
}

$tmp = Join-Path $Root ('private-restore-staging-' + [guid]::NewGuid().ToString('N'))
$safetyDir = $null
try {
    Write-Host '[INFO] Decrypting and extracting to a temporary folder...'
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    & $sevenZip x "-p$pass" -y "-o$tmp" $ArchivePath | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Could not decrypt archive (exit code $LASTEXITCODE). Wrong password or corrupted file."
    }
    $pass = $null

    $srcEnv = Join-Path $tmp 'config\.env'
    $srcAuth = Join-Path $tmp 'config\secrets\nm_auth.txt'
    $srcTar = Join-Path $tmp 'volume\claude-config.tar'
    if (-not (Test-Path -LiteralPath $srcEnv) -or -not (Test-Path -LiteralPath $srcAuth) -or -not (Test-Path -LiteralPath $srcTar)) {
        throw 'Archive structure is not a valid sandbox backup (expected config/.env, secrets and volume/claude-config.tar).'
    }

    # Sanity check .env before touching local files
    $envText = [System.IO.File]::ReadAllText($srcEnv)
    if ($envText -notmatch '(?m)^UPSTREAM_PROXY_IP=\S+' -or $envText -notmatch '(?m)^UNDERLAY_ADAPTER_NAME=\S+') {
        throw 'Restored .env looks incomplete (missing UPSTREAM_PROXY_IP or UNDERLAY_ADAPTER_NAME).'
    }

    $DockerExe = ''
    foreach ($line in ($envText -split "`n")) {
        if ($line -match '^DOCKER_EXE=(.+)$') { $DockerExe = $matches[1].Trim() }
    }
    if (-not $DockerExe -or (-not (Test-Path -LiteralPath $DockerExe) -and $DockerExe -ne 'docker')) {
        $c = Get-Command docker.exe -ErrorAction SilentlyContinue
        if ($c) { $DockerExe = $c.Source } else { $DockerExe = 'docker' }
    }
    Ensure-DockerRunning -DockerExe $DockerExe

    # Check helper image exists for tar import
    $helperImg = $null
    foreach ($img in @('cc-claude:1.0', 'debian:bookworm-slim')) {
        & $DockerExe image inspect $img 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { $helperImg = $img; break }
    }
    if (-not $helperImg) {
        throw "Neither cc-claude:1.0 nor debian:bookworm-slim image is available. Build images with OneClick-Setup.cmd or pull debian:bookworm-slim first."
    }

    # Stop running sandbox containers (non-destructive to volumes)
    if (-not $SkipStop) { & $DockerExe stop --time 10 cc-claude cc-netgw 2>$null | Out-Null }

    # Preserve previous local files in a git-ignored safety folder
    $safetyDir = Join-Path $Root ('private-backup-before-restore-' + (Get-Date -Format 'yyyyMMdd_HHmmss'))
    New-Item -ItemType Directory -Path (Join-Path $safetyDir 'secrets') -Force | Out-Null
    if (Test-Path -LiteralPath (Join-Path $Root '.env')) { Copy-Item -LiteralPath (Join-Path $Root '.env') -Destination $safetyDir -Force }
    if (Test-Path -LiteralPath (Join-Path $Root 'secrets\nm_auth.txt')) { Copy-Item -LiteralPath (Join-Path $Root 'secrets\nm_auth.txt') -Destination (Join-Path $safetyDir 'secrets') -Force }
    Write-Host "[INFO] Previous local files saved to $safetyDir"

    # Copy restored files
    $dstAuth = Join-Path $Root 'secrets\nm_auth.txt'
    New-Item -ItemType Directory -Path (Split-Path -Parent $dstAuth) -Force | Out-Null
    Copy-Item -LiteralPath $srcEnv -Destination (Join-Path $Root '.env') -Force
    Copy-Item -LiteralPath $srcAuth -Destination $dstAuth -Force
    icacls "$dstAuth" /inheritance:r | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls inheritance step failed on restored nm_auth.txt." }
    icacls "$dstAuth" /grant:r "${env:USERNAME}:F" "SYSTEM:F" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls grant step failed on restored nm_auth.txt." }
    $null = [System.IO.File]::ReadAllText($dstAuth)  # verify current user can still read it

    # Restore volume
    Write-Host "[INFO] Restoring Docker volume $VolumeName..."
    & $DockerExe volume create $VolumeName | Out-Null
    $volInDir = Split-Path -Parent $srcTar
    $importArgs = @(
        'run', '--rm', '-u', '0', '--network', 'none',
        '-v', "${VolumeName}:/dst",
        '-v', "${volInDir}:/in:ro",
        '--entrypoint', 'sh',
        $helperImg,
        '-c', 'set -e; find /dst -mindepth 1 -delete; tar -xf /in/claude-config.tar -C /dst; ls -A /dst | grep -q .'
    )
    & $DockerExe @importArgs | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Volume restore failed inside Docker (exit code $LASTEXITCODE)." }
} finally {
    $pass = $null
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host '[OK] Files and volume restored.' -ForegroundColor Green

# Warn if old PC DOCKER_EXE path or adapter name differs on this machine (never fail a successful restore)
try {
    $cfgNew = Get-SandboxConfig -Root $Root
    if ($cfgNew.DockerExe -eq 'docker') {
        Write-Host '[INFO] Restored .env uses docker from PATH for DOCKER_EXE.'
    } elseif (-not (Test-Path -LiteralPath $cfgNew.DockerExe)) {
        Write-Host "[WARN] DOCKER_EXE in restored .env ($($cfgNew.DockerExe)) was not found as a file on this PC. Edit .env if needed." -ForegroundColor Yellow
    }
    $tunHere = Get-NetAdapter -Name $cfgNew.UnderlayAdapterName -ErrorAction SilentlyContinue
    if (-not $tunHere) {
        Write-Host "[WARN] Network adapter '$($cfgNew.UnderlayAdapterName)' not found on this PC. Edit UNDERLAY_ADAPTER_NAME in .env to match this PC." -ForegroundColor Yellow
    }
} catch {
    Write-Host "[WARN] Please review .env on this PC ($($_.Exception.Message))" -ForegroundColor Yellow
}

if ($SkipStart) {
    Write-Host 'SkipStart specified. Review .env, connect your tunnel (TUN), then double-click Start-Claude.cmd.'
} else {
    $lockPath = Join-Path $Root 'QUARANTINE.lock'
    if (Test-Path -LiteralPath $lockPath) {
        Remove-Item -LiteralPath $lockPath -Force
        Write-Host '[INFO] Cleared old QUARANTINE.lock so fresh anonymous acceptance can run now.'
    }
    Write-Host '[INFO] Running full anonymous acceptance on restored backup...'
    & (Join-Path $PSScriptRoot 'Start-Sandbox.ps1') -Root $Root
    Write-Host 'Restore complete and verified. Reminder: do not run the same account on two PCs at once.' -ForegroundColor Green
}
