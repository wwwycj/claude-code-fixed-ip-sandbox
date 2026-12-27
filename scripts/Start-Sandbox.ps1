param(
    [string]$Root,
    [switch]$SkipWatchdog
)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Get-SandboxConfig -Root $Root

$Compose = Join-Path $Root 'compose.yaml'
$Lock = Join-Path $Root 'QUARANTINE.lock'
$ExpectedIP = $cfg.ExpectedExitIP
$LocalProxy = $cfg.InternalProxyUrl
$DockerExe = $cfg.DockerExe
$AdapterName = $cfg.UnderlayAdapterName

if (Test-Path -LiteralPath $Lock) {
    throw "QUARANTINE.lock exists. Refusing to start. Investigate first; use Recover-Sandbox.ps1 only after the link is verified clean."
}

Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -Name ProxyEnable -Value 0 -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Path (Join-Path $Root 'workspace') -Force | Out-Null

& $DockerExe info --format '{{.ServerVersion}}' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Docker daemon unavailable. Start Docker Desktop first.' }

$tun = Get-NetAdapter -Name $AdapterName -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' }
$route = Find-NetRoute -RemoteIPAddress $cfg.UpstreamIP -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties['NextHop'] } | Select-Object -First 1
if (-not $tun -or -not $route -or $route.InterfaceAlias -ne $AdapterName) {
    throw "ABORT: Underlay TUN adapter '$AdapterName' is not active or route to $($cfg.UpstreamIP) is not via that adapter. Refusing to start on an unprotected link."
}

& $DockerExe compose -f $Compose up -d --no-deps netgw
if ($LASTEXITCODE -ne 0) { throw 'Failed to start gateway container.' }

$gwOk = $false
for ($i = 0; $i -lt 15; $i++) {
    Start-Sleep -Seconds 2
    $ip = ((& $DockerExe exec cc-netgw sh -c "curl -sS --max-time 10 -x $LocalProxy https://api.ipify.org 2>/dev/null" | Out-String).Trim())
    if ($ip -eq $ExpectedIP) { $gwOk = $true; break }
}
if (-not $gwOk) {
    & $DockerExe stop cc-netgw 2>&1 | Out-Null
    throw "Gateway local proxy did not confirm exact expected exit IP ($ExpectedIP). Business container NOT started."
}

& $DockerExe compose -f $Compose up -d --no-deps claude
if ($LASTEXITCODE -ne 0) { throw 'Failed to start business container.' }

try {
    Start-Sleep -Seconds 2
    # 1. Direct egress without proxy MUST fail (internal-only Docker network).
    & $DockerExe exec cc-claude sh -c 'env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy curl -sS --max-time 5 http://1.1.1.1 >/dev/null 2>/dev/null'
    $directCode = $LASTEXITCODE
    if ($directCode -eq 0) { throw 'FAIL: business container reached external internet WITHOUT proxy.' }

    # 2. Proxy egress works and exit IP is exact.
    $bizIP = ((& $DockerExe exec cc-claude sh -c 'curl -sS --max-time 20 https://api.ipify.org 2>/dev/null' | Out-String).Trim())
    if ($bizIP -ne $ExpectedIP) { throw "FAIL: business proxy exit IP '$bizIP' != '$ExpectedIP'" }

    # 3. Health-check endpoint reachability (anonymous 401 expected; 200/429 also prove connectivity).
    $apiCode = ((& $DockerExe exec cc-claude sh -c "curl -sS --max-time 20 -o /dev/null -w %{http_code} $($cfg.HealthCheckUrl) 2>/dev/null" | Out-String).Trim())
    if ($apiCode -notin @('200', '401', '429')) { throw "FAIL: Health-check endpoint via proxy returned unexpected status '$apiCode'" }

    # 4. Structural checks.
    $insp = (& $DockerExe inspect cc-claude | ConvertFrom-Json)
    $c = $insp[0]
    if ($c.HostConfig.Privileged) { throw 'FAIL: privileged container' }
    if ($c.HostConfig.NetworkMode -eq 'host') { throw 'FAIL: host network mode' }
    $netCount = ($c.NetworkSettings.Networks.PSObject.Properties.Name).Count
    if ($netCount -ne 1) { throw "FAIL: expected 1 network on business, got $netCount" }
    foreach ($m in $c.Mounts) {
        if ($m.Source -match 'docker\.sock') { throw 'FAIL: docker socket mounted' }
    }
    $envStr = ($c.Config.Env | Out-String)
    if ($envStr -match ([regex]::Escape(':' + $cfg.UpstreamPort)) -or $envStr -match 'Proxy-Authorization') {
        throw 'FAIL: upstream endpoint or credential exposed in business env'
    }

    # 5. Pure US locale and timezone check.
    & $DockerExe exec cc-claude sh -c 'test $LANG = en_US.UTF-8 && test $LC_ALL = en_US.UTF-8 && test $(cat /etc/timezone) = America/Chicago >/dev/null 2>&1'
    if ($LASTEXITCODE -ne 0) { throw 'FAIL: US locale or timezone verification failed.' }

    $logDir = Join-Path $Root 'logs'
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    $report = [ordered]@{
        time = (Get-Date -Format 'o')
        passed = $true
        businessExitIP = $bizIP
        directNoProxyEgressBlocked = ($directCode -ne 0)
        healthHttpStatus = $apiCode
        businessNetworks = ($c.NetworkSettings.Networks.PSObject.Properties.Name -join ',')
        privileged = $c.HostConfig.Privileged
        readOnlyRoot = $c.HostConfig.ReadonlyRootfs
        capDrop = ($c.HostConfig.CapDrop -join ',')
        usLocaleAndTimezone = $true
        identityInjected = $false
    }
    $report | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $logDir 'acceptance-latest.json') -Encoding UTF8

    if (-not $SkipWatchdog) {
        $task = Get-ScheduledTask -TaskName 'ClaudeSandboxWatchdog' -ErrorAction SilentlyContinue
        if ($task -and $task.State -ne 'Running') { Start-ScheduledTask -TaskName 'ClaudeSandboxWatchdog' }
    }
    Write-Host "ANONYMOUS SANDBOX ACCEPTANCE PASSED. ExitIP=$bizIP, API=$apiCode, direct egress blocked. NO identity injected."
}
catch {
    & $DockerExe stop --time 5 cc-claude 2>&1 | Out-Null
    [System.IO.File]::WriteAllText($Lock, "time=$(Get-Date -Format 'o')`nreason=acceptance failed: $($_.Exception.Message)`n", (New-Object System.Text.UTF8Encoding($false)))
    throw
}
