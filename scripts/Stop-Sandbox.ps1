param([string]$Root)
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Get-SandboxConfig -Root $Root
$docker = $cfg.DockerExe

& $docker stop --time 8 cc-claude 2>&1 | Out-Null
& $docker stop --time 8 cc-netgw 2>&1 | Out-Null
Write-Host 'Sandbox business and gateway containers stopped. Workspace and Claude config volume preserved.'
