param([string]$Root)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Get-SandboxConfig -Root $Root
$docker = $cfg.DockerExe

if (Test-Path -LiteralPath (Join-Path $Root 'QUARANTINE.lock')) {
    throw 'Sandbox is in QUARANTINE. Do not start. Inspect logs and use Recover-Sandbox.ps1 after verifying the link.'
}
$running = ((& $docker inspect -f '{{.State.Running}}' cc-claude 2>$null) | Out-String).Trim()
if ($running -ne 'true') {
    Write-Host 'Claude container is not running. Start it cleanly with Start-Sandbox.ps1'
    exit 1
}
& $docker exec -it -u 10002:10002 -w /workspace cc-claude /usr/local/bin/claude
