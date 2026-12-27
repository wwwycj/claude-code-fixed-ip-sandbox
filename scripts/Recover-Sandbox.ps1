param([string]$Root)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Get-SandboxConfig -Root $Root

$Lock = Join-Path $Root 'QUARANTINE.lock'
$ExpectedIP = $cfg.ExpectedExitIP
$DockerExe = $cfg.DockerExe

# 1. Encrypted underlay must be present and routing to upstream IP must use tunnel adapter.
$tun = Get-NetAdapter -Name $cfg.UnderlayAdapterName -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' }
$route = Find-NetRoute -RemoteIPAddress $cfg.UpstreamIP -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties['NextHop'] } | Select-Object -First 1
if (-not $tun -or -not $route -or $route.InterfaceAlias -ne $cfg.UnderlayAdapterName) {
    throw "ABORT: Underlay TUN adapter '$($cfg.UnderlayAdapterName)' is not Up or route to $($cfg.UpstreamIP) is not via it. Reconnect your tunnel client first."
}
Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -Name ProxyEnable -Value 0 -ErrorAction SilentlyContinue

# 2. Ensure gateway is up and verify its local proxy exit IP strictly matches expected IP.
& $DockerExe compose -f (Join-Path $Root 'compose.yaml') up -d --no-deps netgw | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'ABORT: Failed to start gateway. Quarantine state preserved.' }

$clean = $false
for ($i=0; $i -lt 15; $i++) {
    Start-Sleep -Seconds 2
    $ip = ((& $DockerExe exec cc-netgw sh -c "curl -sS --max-time 10 -x $($cfg.InternalProxyUrl) https://api.ipify.org 2>/dev/null" | Out-String).Trim())
    if ($ip -eq $ExpectedIP) { $clean = $true; break }
}
if (-not $clean) { throw 'ABORT: Gateway proxy exit IP did not match expected fixed IP. Quarantine lock preserved.' }

# 3. Only now clear lock and run full anonymous acceptance.
if (Test-Path -LiteralPath $Lock) { Remove-Item -LiteralPath $Lock -Force }
& (Join-Path $Root 'scripts\Start-Sandbox.ps1') -Root $Root
