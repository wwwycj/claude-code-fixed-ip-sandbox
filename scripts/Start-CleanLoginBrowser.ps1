# Open a dedicated Chrome profile forced through the upstream fixed IP proxy for OAuth login only.
# Does NOT touch or reuse your normal Chrome profile, history or cookies.
# Pure ASCII; compatible with Windows PowerShell 5.1 and PowerShell 7.
param(
    [string]$Root,
    [string]$ProfileDir,
    [string]$Url = 'https://api.ipify.org',
    [switch]$UseLocalRelay,
    [int]$LocalRelayPort = 18081
)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Get-SandboxConfig -Root $Root

$chromeCandidates = @(
    (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'),
    (Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe')
)
if (${env:ProgramFiles(x86)}) { $chromeCandidates += (Join-Path ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe') }
$chromeExe = $chromeCandidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
if (-not $chromeExe) {
    $c = Get-Command chrome.exe -ErrorAction SilentlyContinue
    if ($c) { $chromeExe = $c.Source } else { throw 'Google Chrome not found. Install Chrome first or edit this script for Edge.' }
}

# Keep profile OUTSIDE the repository so cookies/history can never be committed to Git.
if (-not $ProfileDir) { $ProfileDir = Join-Path $env:LOCALAPPDATA 'ClaudeSandboxLoginProfile' }
New-Item -ItemType Directory -Path $ProfileDir -Force | Out-Null

$proxyEndpoint = "http://$($cfg.UpstreamIP):$($cfg.UpstreamPort)"
if ($UseLocalRelay) {
    $proxyEndpoint = "http://127.0.0.1:$LocalRelayPort"
    $listening = $false
    try {
        $testClient = New-Object System.Net.Sockets.TcpClient
        $async = $testClient.BeginConnect('127.0.0.1', $LocalRelayPort, $null, $null)
        $listening = $async.AsyncWaitHandle.WaitOne(800)
        if ($listening) { $testClient.EndConnect($async) }
        $testClient.Close()
    } catch { $listening = $false }
    if (-not $listening) {
        $relayScript = Join-Path $PSScriptRoot 'Start-LocalProxyRelay.ps1'
        Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$relayScript`"", '-Root', "`"$Root`"", '-Port', "$LocalRelayPort") -WindowStyle Hidden | Out-Null
        Start-Sleep -Seconds 2
    }
}
$argLine = '--user-data-dir="' + $ProfileDir + '" ' +
           '--lang=en-US ' +
           '--accept-lang="en-US,en;q=0.9" ' +
           '--proxy-server="' + $proxyEndpoint + '" ' +
           '--proxy-bypass-list="localhost;127.0.0.1" ' +
           '--force-webrtc-ip-handling-policy=disable_non_proxied_udp ' +
           '--no-first-run --no-default-browser-check ' +
           $Url

Write-Host '============================================================'
Write-Host ' Clean OAuth Login Browser (dedicated profile, fixed IP proxy)'
Write-Host '============================================================'
Write-Host "Profile folder : $ProfileDir (outside repo, isolated)"
Write-Host "Forced proxy   : $proxyEndpoint"
Write-Host "Opening URL    : $Url"
Write-Host ''
Write-Host 'Next steps:'
if ($UseLocalRelay) {
    Write-Host '  1. Local auth relay is used (127.0.0.1) - NO proxy pop-up, NO proxy extension needed.'
} else {
    Write-Host '  1. If a proxy sign-in pop-up appears in Chrome, enter your PROXY username and password there.'
}
Write-Host '  2. Check that the page shows EXACTLY this fixed exit IP:'
Write-Host "       $($cfg.ExpectedExitIP)"
Write-Host '  3. Open chrome://settings/languages and make sure English (United States) is at the top.'
Write-Host '  4. Note: Chrome on Windows uses the Windows clock timezone. If Windows is still UTC+8,'
Write-Host '     timezone shown on websites stays China time unless you change Windows timezone to'
Write-Host '     Central Time (UTC-6) temporarily during login, then switch back afterwards.'
Write-Host '  5. Only open your Claude OAuth URL in this browser window. After login, close this window.'
Write-Host '     Do not browse personal sites with it.'

Start-Process -FilePath $chromeExe -ArgumentList $argLine | Out-Null
Write-Host '[OK] Browser launched with isolated profile and forced proxy.' -ForegroundColor Green
