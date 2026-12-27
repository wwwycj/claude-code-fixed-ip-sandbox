# Read-only diagnostic collector that writes an automatically redacted ASCII report.
# Never changes settings, never starts/stops containers, never prints proxy credentials.
# Pure ASCII; compatible with Windows PowerShell 5.1 and PowerShell 7.
param(
    [string]$Root,
    [string]$ReportPath
)
$ErrorActionPreference = 'Continue'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }

$lines = New-Object System.Collections.Generic.List[string]
function Add-Line([string]$s) { $lines.Add($s) }

# Read .env loosely (Doctor must still run when config is broken or Docker is down)
$envMap = @{}
$envPath = Join-Path $Root '.env'
if (Test-Path -LiteralPath $envPath) {
    foreach ($line in [System.IO.File]::ReadAllLines($envPath, [System.Text.Encoding]::UTF8)) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.TrimStart().StartsWith('#')) { continue }
        $idx = $line.IndexOf('=')
        if ($idx -gt 0) { $envMap[$line.Substring(0, $idx).Trim()] = $line.Substring($idx + 1).Trim() }
    }
}

# Read credential pieces ONLY for redaction verification (never added to report)
$authFull = ''
$authPass = ''
$authFile = Join-Path $Root 'secrets\nm_auth.txt'
if (Test-Path -LiteralPath $authFile) {
    $rawAuth = ([System.IO.File]::ReadAllText($authFile)).Trim()
    $parts = $rawAuth -split ':', 2
    if ($parts.Count -eq 2) { $authFull = $rawAuth; $authPass = $parts[1] }
}

$script:UpstreamIP = [string]$envMap['UPSTREAM_PROXY_IP']
$script:ExpectedIP = [string]$envMap['EXPECTED_EXIT_IP']

function Protect-Text([string]$s, [switch]$ScrubNonAscii) {
    if ([string]::IsNullOrEmpty($s)) { return '' }
    $out = $s
    if ($authFull.Length -ge 5) { $out = $out.Replace($authFull, '<REDACTED_AUTH>') }
    if ($authPass.Length -ge 4) { $out = $out.Replace($authPass, '<REDACTED_PASSWORD>') }
    if ($script:UpstreamIP -and $script:UpstreamIP.Length -ge 7) { $out = $out.Replace($script:UpstreamIP, '<UPSTREAM_IP>') }
    if ($script:ExpectedIP -and $script:ExpectedIP.Length -ge 7 -and $script:ExpectedIP -ne $script:UpstreamIP) {
        $out = $out.Replace($script:ExpectedIP, '<EXPECTED_IP>')
    }
    if ($env:USERNAME) { $out = $out.Replace($env:USERNAME, '<USER>') }
    if ($env:COMPUTERNAME) { $out = $out.Replace($env:COMPUTERNAME, '<PC>') }
    $out = [regex]::Replace($out, '(?i)\bBaji\b', '<TUNNEL>')
    $out = [regex]::Replace($out, '(?i)\bNodeMaven\b', '<PROXY_PROVIDER>')
    $out = [regex]::Replace($out, '\b(\d{1,3}\.\d{1,3})\.\d{1,3}\.\d{1,3}\b', '$1.*.*')
    if ($ScrubNonAscii) { $out = [regex]::Replace($out, '[^\x0D\x0A\x09\x20-\x7E]+', '<non-ascii>') }
    return $out
}

function Invoke-Probe {
    param([string]$Exe, [string[]]$ArgsList, [int]$TimeoutMs = 20000)
    if (-not (Test-Path -LiteralPath $Exe)) {
        $cmd = Get-Command $Exe -ErrorAction SilentlyContinue
        if ($cmd) { $Exe = $cmd.Source } else {
            return [pscustomobject]@{ ExitCode = -1; Output = ''; Combined = "NOT_FOUND: $Exe" }
        }
    }
    # Build a single quoted command-line string (PS 5.1 Start-Process does NOT quote array items with spaces)
    $argParts = foreach ($a in $ArgsList) {
        if ($a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a }
    }
    $argString = $argParts -join ' '

    $tmpOut = Join-Path $env:TEMP ('doc_' + [guid]::NewGuid().ToString('N') + '.out')
    $tmpErr = Join-Path $env:TEMP ('doc_' + [guid]::NewGuid().ToString('N') + '.err')
    try {
        $p = Start-Process -FilePath $Exe -ArgumentList $argString -PassThru -RedirectStandardOutput $tmpOut -RedirectStandardError $tmpErr -ErrorAction Stop
        $h = $p.Handle  # touch Handle so .ExitCode is populated in PS 5.1
        if (-not $p.WaitForExit($TimeoutMs)) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch {}
            return [pscustomobject]@{ ExitCode = -2; Output = ''; Combined = "TIMEOUT after $TimeoutMs ms" }
        }
        $text = ''
        if (Test-Path -LiteralPath $tmpOut) {
            $bytes = [System.IO.File]::ReadAllBytes($tmpOut)
            $hasNull = ($bytes.Length -gt 0 -and ($bytes[0..([Math]::Min(99, $bytes.Length - 1))] -contains 0))
            if ($hasNull -or ($bytes.Length -gt 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE)) {
                $text = ([System.Text.Encoding]::Unicode.GetString($bytes)).Replace([string][char]0, '')
            } else {
                $text = ([System.Text.Encoding]::UTF8.GetString($bytes)).Replace([string][char]0, '')
            }
        }
        $errText = ''
        if (Test-Path -LiteralPath $tmpErr) { $errText = [System.IO.File]::ReadAllText($tmpErr).Replace([string][char]0, '') }
        $outT = $text.Trim()
        $comb = ("RC={0} | {1}" -f $p.ExitCode, $outT).Trim()
        if ($errText.Trim()) { $comb += (' ' + $errText.Trim()) }
        return [pscustomobject]@{ ExitCode = [int]$p.ExitCode; Output = $outT; Combined = $comb }
    } catch {
        return [pscustomobject]@{ ExitCode = -3; Output = ''; Combined = "PROBE_ERROR: $($_.Exception.Message)" }
    } finally {
        Remove-Item -LiteralPath $tmpOut -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $tmpErr -Force -ErrorAction SilentlyContinue
    }
}

Add-Line '================ SANDBOX DOCTOR REPORT (AUTO-REDACTED) ================'
Add-Line ('Generated at : ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
Add-Line 'Notice       : Read-only checks. IPs masked as x.x.*.*. Passwords removed. Container env vars NOT collected.'
Add-Line ''

# 1. OS and virtualization (ASCII only to avoid localized caption garbling)
$osVer = [System.Environment]::OSVersion.Version
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$cs = Get-CimInstance Win32_ComputerSystem
$virtOk = ($cpu.VirtualizationFirmwareEnabled -eq $true) -or ($cs.HypervisorPresent -eq $true)
Add-Line ('OS build     : {0} (kernel build {1})' -f $osVer.ToString(), $osVer.Build)
Add-Line ('PowerShell   : ' + $PSVersionTable.PSVersion.ToString())
Add-Line ('CPU model    : ' + (Protect-Text $cpu.Name -ScrubNonAscii).Trim())
Add-Line ('VirtualizationFirmwareEnabled(WMI): ' + $cpu.VirtualizationFirmwareEnabled + ' | HypervisorPresent: ' + $cs.HypervisorPresent)
Add-Line ('Virtualization available for WSL2 : ' + $virtOk + ' (note: WMI firmware flag can read False once Hyper-V is running)')
Add-Line ''

# 2. WSL (WSL_UTF8=1 helps WSL emit UTF-8 cleanly)
Add-Line '--- WSL ---'
$prevWslUtf8 = $env:WSL_UTF8
try {
    $env:WSL_UTF8 = '1'
    Add-Line (Invoke-Probe -Exe 'wsl.exe' -ArgsList @('--status') -TimeoutMs 15000).Combined
    Add-Line (Invoke-Probe -Exe 'wsl.exe' -ArgsList @('-l', '-v') -TimeoutMs 15000).Combined
} finally {
    $env:WSL_UTF8 = $prevWslUtf8
}
Add-Line ''

# 3. Docker resolution
$dockerExe = [string]$envMap['DOCKER_EXE']
if (-not $dockerExe) { $dockerExe = 'docker' }
$dockerResolved = $dockerExe
if (-not (Test-Path -LiteralPath $dockerExe)) {
    $c = Get-Command $dockerExe -ErrorAction SilentlyContinue
    if ($c) { $dockerResolved = $c.Source } else { $dockerResolved = 'NOT_FOUND' }
}
Add-Line '--- Docker ---'
if ($dockerResolved -eq 'NOT_FOUND') {
    Add-Line 'Docker CLI   : NOT FOUND (check DOCKER_EXE in .env or Docker Desktop installation)'
} else {
    Add-Line ('Docker CLI found: True (DOCKER_EXE key set in .env: ' + [bool]$envMap['DOCKER_EXE'] + ')')
    Add-Line ('Docker version  : ' + (Invoke-Probe -Exe $dockerResolved -ArgsList @('version', '--format', 'client={{.Client.Version}} server={{.Server.Version}}')).Combined)
    Add-Line ('Docker compose  : ' + (Invoke-Probe -Exe $dockerResolved -ArgsList @('compose', 'version', '--short')).Combined)
}
Add-Line ''

# 4. Config checks (presence only, no secret values)
Add-Line '--- Config and secret file checks ---'
Add-Line ('.env exists             : ' + (Test-Path -LiteralPath $envPath))
foreach ($k in @('UPSTREAM_PROXY_IP', 'UPSTREAM_PROXY_PORT', 'EXPECTED_EXIT_IP', 'UNDERLAY_ADAPTER_NAME', 'DOCKER_EXE', 'HEALTH_CHECK_URL')) {
    $state = 'missing'
    if ($envMap.ContainsKey($k) -and $envMap[$k]) { $state = 'set' }
    Add-Line ("  {0,-22}: {1}" -f $k, $state)
}
$adapterName = [string]$envMap['UNDERLAY_ADAPTER_NAME']
if ($adapterName) {
    $tun = Get-NetAdapter -Name $adapterName -ErrorAction SilentlyContinue
    if ($tun) {
        Add-Line ('Underlay adapter status : ' + ($tun.Status -join ','))
        if ($script:UpstreamIP) {
            $route = Find-NetRoute -RemoteIPAddress $script:UpstreamIP -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties['NextHop'] } | Select-Object -First 1
            if ($route) {
                $matchRoute = ($route.InterfaceAlias -eq $adapterName)
                Add-Line ('Route to upstream uses configured adapter: ' + $matchRoute)
            } else { Add-Line 'Route to upstream uses configured adapter: NO_ROUTE_FOUND' }
        }
    } else {
        Add-Line 'Underlay adapter status : ADAPTER_NOT_FOUND (check UNDERLAY_ADAPTER_NAME in .env)'
    }
}
$proxyEnabled = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -Name ProxyEnable -ErrorAction SilentlyContinue).ProxyEnable
Add-Line ('Windows system ProxyEnable: ' + $proxyEnabled + ' (scripts set to 0 on start)')

if (Test-Path -LiteralPath $authFile) {
    $authTrim = ([System.IO.File]::ReadAllText($authFile)).Trim()
    $p = $authTrim -split ':'
    $authOk = ($p.Count -eq 2 -and $p[0].Length -gt 0 -and $p[1].Length -gt 0 -and -not $authTrim.Contains("`n"))
    Add-Line ('nm_auth.txt valid user:pass single-line format: ' + $authOk)
    $aclIds = (Get-Acl -LiteralPath $authFile).Access | ForEach-Object { Protect-Text $_.IdentityReference.Value -ScrubNonAscii }
    Add-Line ('nm_auth.txt ACL entries (user masked): ' + ($aclIds -join '; '))
} else {
    Add-Line 'nm_auth.txt exists      : False'
}
Add-Line ''

# 5. Lock and watchdog
Add-Line '--- Quarantine lock and watchdog ---'
$lockFile = Join-Path $Root 'QUARANTINE.lock'
Add-Line ('QUARANTINE.lock present : ' + (Test-Path -LiteralPath $lockFile))
if (Test-Path -LiteralPath $lockFile) {
    $lockText = [System.IO.File]::ReadAllText($lockFile)
    Add-Line ('Lock content (masked)   : ' + (Protect-Text $lockText.Trim() -ScrubNonAscii))
}
$task = Get-ScheduledTask -TaskName 'ClaudeSandboxWatchdog' -ErrorAction SilentlyContinue
if ($task) {
    Add-Line ('Watchdog scheduled task : Registered, State=' + $task.State)
} else {
    Add-Line 'Watchdog scheduled task : NOT REGISTERED'
}
$logDir = Join-Path $Root 'logs'
$todayLog = Join-Path $logDir ('watchdog-' + (Get-Date -Format 'yyyyMMdd') + '.log')
if (Test-Path -LiteralPath $todayLog) {
    Add-Line 'Last 15 watchdog log lines today (IPs, vendor names and credentials masked):'
    $tail = Get-Content -LiteralPath $todayLog -Tail 15 -ErrorAction SilentlyContinue
    foreach ($l in $tail) { Add-Line ('  | ' + (Protect-Text $l -ScrubNonAscii)) }
}
Add-Line ''

# 6. Containers and network topology (no Env vars)
Add-Line '--- Containers and network isolation (metadata only) ---'
if ($dockerResolved -ne 'NOT_FOUND') {
    foreach ($cname in @('cc-netgw', 'cc-claude')) {
        $meta = (Invoke-Probe -Exe $dockerResolved -ArgsList @('inspect', '--format', 'status={{.State.Status}} running={{.State.Running}} user={{.Config.User}} netmode={{.HostConfig.NetworkMode}} readonly={{.HostConfig.ReadonlyRootfs}} privileged={{.HostConfig.Privileged}}', $cname) -TimeoutMs 15000).Combined
        Add-Line ("{0,-10}: {1}" -f $cname, $meta)
    }
    $rawNets = (Invoke-Probe -Exe $dockerResolved -ArgsList @('inspect', '--format', '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}', 'cc-claude') -TimeoutMs 15000).Output
    $namesClean = @($rawNets.Trim() -split '\s+' | Where-Object { $_ })
    Add-Line ('cc-claude attached networks count: ' + $namesClean.Count + ' (expected 1)')
    foreach ($n in $namesClean) {
        $isInt = (Invoke-Probe -Exe $dockerResolved -ArgsList @('network', 'inspect', $n, '--format', '{{.Internal}}') -TimeoutMs 15000).Output
        Add-Line ('  network Internal flag: ' + $isInt.Trim() + ' (expected true)')
    }
    $runningBiz = (Invoke-Probe -Exe $dockerResolved -ArgsList @('inspect', '-f', '{{.State.Running}}', 'cc-claude') -TimeoutMs 15000).Output
    if ($runningBiz.Trim() -eq 'true') {
        $defRoutes = (Invoke-Probe -Exe $dockerResolved -ArgsList @('exec', 'cc-claude', 'awk', '$2=="00000000" {n++} END {print n+0}', '/proc/net/route') -TimeoutMs 15000).Output
        Add-Line ('Default routes (Destination=0) inside cc-claude: ' + $defRoutes + ' (expected 0)')
        $tzLangRaw = (Invoke-Probe -Exe $dockerResolved -ArgsList @('exec', 'cc-claude', 'printenv', 'TZ', 'LANG', 'LC_ALL') -TimeoutMs 15000).Output
        $tzLang = ($tzLangRaw -replace '\r?\n', '; ')
        Add-Line ('Container locale check (TZ / LANG / LC_ALL): ' + $tzLang)
    } else {
        Add-Line 'cc-claude not running: runtime route and locale checks skipped.'
    }
}
Add-Line '================ END OF REPORT ================'

$reportText = Protect-Text (($lines -join "`r`n") + "`r`n") -ScrubNonAscii

# Hard redaction gate before writing to disk
if ($authPass.Length -ge 4 -and $reportText.Contains($authPass)) {
    throw 'SAFETY ABORT: report contains proxy password. File NOT written.'
}
if ($script:UpstreamIP -and $script:UpstreamIP.Length -ge 7 -and $reportText.Contains($script:UpstreamIP)) {
    throw 'SAFETY ABORT: report contains unmasked upstream IP. File NOT written.'
}

if (-not $ReportPath) {
    $logOutDir = Join-Path $Root 'logs'
    New-Item -ItemType Directory -Path $logOutDir -Force | Out-Null
    $ReportPath = Join-Path $logOutDir ('doctor-report-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
} else {
    $parent = Split-Path -Parent $ReportPath
    if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
}
[System.IO.File]::WriteAllText($ReportPath, $reportText, (New-Object System.Text.UTF8Encoding($false)))
Write-Host ''
Write-Host $reportText
Write-Host ('REDACTION CHECK PASSED. Report saved to: ' + $ReportPath) -ForegroundColor Green
Write-Host 'You can send this .txt file to a helper. As always, glance over it once before sharing.'
