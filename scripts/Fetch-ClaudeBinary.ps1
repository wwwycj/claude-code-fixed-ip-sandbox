param(
    [string]$Root,
    [string]$Version = 'latest',
    [string]$ProxyUrl = '',
    [pscredential]$ProxyCredential,
    [switch]$VerifyOnly
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }

$Build = Join-Path $Root 'build'
New-Item -ItemType Directory -Path $Build -Force | Out-Null
$base = 'https://downloads.claude.ai/claude-code-releases'

$reqArgs = @{ UseBasicParsing = $true; TimeoutSec = 600 }
if ($ProxyUrl) {
    $reqArgs.Proxy = $ProxyUrl
    if ($ProxyCredential) { $reqArgs.ProxyCredential = $ProxyCredential }
}

if ($VerifyOnly) {
    if (-not (Test-Path -LiteralPath (Join-Path $Build 'claude-linux-x64'))) { throw 'Binary not present for -VerifyOnly.' }
    $manifest = Get-Content -LiteralPath (Join-Path $Build 'manifest.json') -Raw | ConvertFrom-Json
    $ver = [string]$manifest.version
} else {
    if ($Version -eq 'latest') {
        $latestResp = Invoke-WebRequest -Uri "$base/latest" @reqArgs
        $ver = if ($latestResp.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($latestResp.Content).Trim() } else { [string]$latestResp.Content.Trim() }
    } else {
        $ver = $Version.Trim()
    }
    Write-Host "Fetching official manifest for Claude Code version $ver ..."
    $manResp = Invoke-WebRequest -Uri "$base/$ver/manifest.json" @reqArgs
    $manText = if ($manResp.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($manResp.Content) } else { [string]$manResp.Content }
    $manifest = $manText | ConvertFrom-Json

    $part = Join-Path $Build 'claude-linux-x64.part'
    if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part -Force }
    $binUrl = "$base/$ver/linux-x64/claude"
    Write-Host "Downloading official native linux-x64 binary from $binUrl ..."
    Invoke-WebRequest -Uri $binUrl -OutFile $part @reqArgs
    Move-Item -LiteralPath $part -Destination (Join-Path $Build 'claude-linux-x64') -Force

    [System.IO.File]::WriteAllText((Join-Path $Build 'VERSION'), $ver, (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText((Join-Path $Build 'manifest.json'), $manText, (New-Object System.Text.UTF8Encoding($false)))
}

$plat = $manifest.platforms.'linux-x64'
$expectedSha = ([string]$plat.checksum).ToLowerInvariant()
$expectedSize = [int64]$plat.size
$binPath = Join-Path $Build 'claude-linux-x64'
$actualSize = (Get-Item -LiteralPath $binPath).Length
$shaObj = [System.Security.Cryptography.SHA256]::Create()
try {
    $fs = [System.IO.File]::OpenRead($binPath)
    try {
        $hashBytes = $shaObj.ComputeHash($fs)
    } finally {
        $fs.Dispose()
    }
} finally {
    $shaObj.Dispose()
}
$actualSha = ([System.BitConverter]::ToString($hashBytes)).Replace('-', '').ToLowerInvariant()

if ($actualSize -ne $expectedSize -or $actualSha -ne $expectedSha) {
    throw "SHA256/size verification FAILED (expected $expectedSha size $expectedSize, got $actualSha size $actualSize). Do not build."
}
Write-Host "Official binary verified: version=$ver size=$actualSize sha256=$actualSha"
