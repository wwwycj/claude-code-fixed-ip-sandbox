# Double-click friendly launcher: verify Docker, underlay link, exit IP and watchdog, then open Claude.
# Never falls back to direct connection: if any hard check fails, no Claude session is launched.
param(
    [string]$Root,
    [switch]$SkipEnter,
    [switch]$InCurrentWindow
)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }

. (Join-Path $PSScriptRoot 'Common.ps1')

Write-Host '============================================================'
Write-Host ' Claude Code Fixed-IP Sandbox - One-Click Start'
Write-Host ' Policy: fail-closed (NO Claude session on unverified network)'
Write-Host '============================================================'

try {
    $cfg = Get-SandboxConfig -Root $Root
} catch {
    Write-Host "[ERROR] Local configuration missing or incomplete: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host 'Run OneClick-Setup.cmd first to create .env and proxy credentials.' -ForegroundColor Yellow
    exit 1
}

try {
    Ensure-DockerRunning -DockerExe $cfg.DockerExe

    $tun = Get-NetAdapter -Name $cfg.UnderlayAdapterName -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' }
    if (-not $tun) {
        throw "Underlay tunnel adapter '$($cfg.UnderlayAdapterName)' is not Up. Connect your tunnel client (TUN mode) first."
    }

    $lock = Join-Path $Root 'QUARANTINE.lock'
    if (Test-Path -LiteralPath $lock) {
        Write-Host '[INFO] QUARANTINE.lock present. Running link verification and recovery gate...' -ForegroundColor Cyan
        & (Join-Path $PSScriptRoot 'Recover-Sandbox.ps1') -Root $Root
    } else {
        & (Join-Path $PSScriptRoot 'Start-Sandbox.ps1') -Root $Root
    }
} catch {
    Write-Host ''
    Write-Host '============================================================' -ForegroundColor Red
    Write-Host ' BLOCKED - Claude was NOT started (this protects your IP identity).' -ForegroundColor Red
    Write-Host " Reason: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ' What to check:' -ForegroundColor Yellow
    Write-Host '  1. Is your encrypted tunnel client connected with TUN mode ON?'
    Write-Host '  2. Does UNDERLAY_ADAPTER_NAME in .env match Get-NetAdapter Name?'
    Write-Host "  3. Is the fixed exit IP still $($cfg.ExpectedExitIP)?"
    Write-Host ' Fix the cause and run Start-Claude.cmd again. Never bypass the gate.' -ForegroundColor Yellow
    Write-Host '============================================================' -ForegroundColor Red
    exit 1
}

if ($SkipEnter) {
    Write-Host '[OK] Sandbox running and verified. (SkipEnter set: interactive Claude window not opened.)'
    exit 0
}

$enterScript = Join-Path $PSScriptRoot 'Enter-Claude.ps1'
Write-Host '[OK] Sandbox verified. Opening Claude Code interactive session...'
if ($InCurrentWindow) {
    & $enterScript -Root $Root
} else {
    Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList @(
        '-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$enterScript`"", '-Root', "`"$Root`""
    ) | Out-Null
    Write-Host '[OK] Claude window opened. This launcher window will close in 3 seconds.'
    Start-Sleep -Seconds 3
}
