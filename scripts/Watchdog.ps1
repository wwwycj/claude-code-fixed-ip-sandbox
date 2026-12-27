# External watchdog. Runs on Windows outside Docker. Business container cannot stop it.
# Pure ASCII; safe to run under Windows PowerShell 5.1 (powershell.exe) or PowerShell 7.

$ErrorActionPreference = 'Continue'
if (-not $PSScriptRoot) { $Root = 'D:\ClaudeSandbox' } else { $Root = Split-Path -Parent $PSScriptRoot }
. (Join-Path $PSScriptRoot 'Common.ps1')
try {
    $cfg = Get-SandboxConfig -Root $Root
} catch {
    exit 1
}

$Docker = $cfg.DockerExe
$Lock = Join-Path $Root 'QUARANTINE.lock'
$LogDir = Join-Path $Root 'logs'
$ExpectedIP = $cfg.ExpectedExitIP
$AdapterName = $cfg.UnderlayAdapterName
$UpstreamIP = $cfg.UpstreamIP
$Proxy = $cfg.InternalProxyUrl
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null

function Get-WatchdogLogFile {
    return Join-Path $LogDir ('watchdog-' + (Get-Date -Format 'yyyyMMdd') + '.log')
}

function Write-Log([string]$msg) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $msg"
    try { Add-Content -LiteralPath (Get-WatchdogLogFile) -Value $line -Encoding UTF8 } catch {}
}

function Invoke-Quarantine([string]$reason) {
    Write-Log "QUARANTINE: $reason"
    $body = "time=$(Get-Date -Format 'o')`nreason=$reason`n"
    try { [System.IO.File]::WriteAllText($Lock, $body, (New-Object System.Text.UTF8Encoding($false))) } catch {}
    & $Docker stop --time 5 cc-claude 2>&1 | Out-Null
}

function Test-UnderlayOK {
    try {
        $tun = Get-NetAdapter -Name $AdapterName -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' }
        if (-not $tun) { return $false }
        $route = Find-NetRoute -RemoteIPAddress $UpstreamIP -ErrorAction Stop | Where-Object { $_.PSObject.Properties['NextHop'] } | Select-Object -First 1
        return ($route -and $route.InterfaceAlias -eq $AdapterName)
    } catch {
        return $false
    }
}

function Test-GatewayRunning {
    $out = & $Docker inspect -f '{{.State.Running}}' cc-netgw 2>$null
    return ($LASTEXITCODE -eq 0 -and ($out | Out-String).Trim() -eq 'true')
}

function Probe-Api {
    if (-not (Test-GatewayRunning)) { return $false }
    $code = (& $Docker exec cc-netgw sh -c "curl -sS --max-time 8 -x $Proxy -o /dev/null -w %{http_code} https://api.anthropic.com/v1/models 2>/dev/null" 2>$null | Out-String).Trim()
    return ($code -in @('200', '401', '429'))
}

function Probe-ExitIP {
    if (-not (Test-GatewayRunning)) { return '' }
    return ((& $Docker exec cc-netgw sh -c "curl -sS --max-time 10 -x $Proxy https://api.ipify.org 2>/dev/null" 2>$null | Out-String).Trim())
}

Write-Log 'Watchdog started (config-driven).'
$tick = 0
while ($true) {
    if (Test-Path -LiteralPath $Lock) {
        $running = ((& $Docker inspect -f '{{.State.Running}}' cc-claude 2>$null) | Out-String).Trim()
        if ($running -eq 'true') {
            & $Docker stop --time 5 cc-claude 2>&1 | Out-Null
            Write-Log 'Quarantine lock present: ensured cc-claude stopped.'
        }
        Start-Sleep -Seconds 5
        continue
    }

    $running = ((& $Docker inspect -f '{{.State.Running}}' cc-claude 2>$null) | Out-String).Trim()
    if ($running -ne 'true') {
        Start-Sleep -Seconds 5
        continue
    }

    if (-not (Test-UnderlayOK)) {
        Invoke-Quarantine 'Underlay lost: tunnel adapter not Up or route to upstream proxy IP does not use tunnel adapter'
        continue
    }

    $tick++
    if ($tick % 2 -eq 1) {
        $ip = Probe-ExitIP
        if ($ip -ne $ExpectedIP) {
            Invoke-Quarantine "Exit IP mismatch or probe failure: got '$ip', expected '$ExpectedIP'"
            continue
        }
    }

    $ok = Probe-Api
    if (-not $ok) {
        Start-Sleep -Seconds 4
        $ok2 = Probe-Api
        if (-not $ok2) {
            Invoke-Quarantine 'Upstream/proxy unreachable on two consecutive checks'
            continue
        }
    }
    Start-Sleep -Seconds 10
}
