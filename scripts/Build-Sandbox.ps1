param(
    [string]$Root
)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
. (Join-Path $PSScriptRoot 'Common.ps1')
$cfg = Get-SandboxConfig -Root $Root

$Build = Join-Path $Root 'build'
$AuthFile = Join-Path $cfg.Root 'secrets\nm_auth.txt'
$SecretEnv = Join-Path $Build 'proxy.env'
$DockerExe = $cfg.DockerExe

if (-not (Test-Path -LiteralPath $AuthFile)) { throw "Missing upstream auth file: $AuthFile. Create it as user:password (see secrets/nm_auth.example.txt)." }
if (-not (Test-Path -LiteralPath (Join-Path $Build 'claude-linux-x64'))) { throw "Missing build/claude-linux-x64. Run scripts/Fetch-ClaudeBinary.ps1 first." }

# Normalize Linux script line endings to LF so CRLF on Windows never breaks container shebang.
$shPath = Join-Path $Build 'gateway_entry.sh'
$shText = [System.IO.File]::ReadAllText($shPath) -replace "`r`n", "`n"
[System.IO.File]::WriteAllText($shPath, $shText, (New-Object System.Text.UTF8Encoding($false)))

& $DockerExe info --format '{{.ServerVersion}}' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Docker daemon is not reachable.' }

# Pull public base image (contains no identity).
& $DockerExe pull debian:bookworm-slim
if ($LASTEXITCODE -ne 0) { throw 'Failed to pull debian:bookworm-slim. No identity has been used.' }

$pair = ([System.IO.File]::ReadAllText($AuthFile)).Trim()
if ($pair -notmatch ':') { throw "Invalid $AuthFile format. Expected single line user:password" }

try {
    $upstream = "$($cfg.UpstreamIP):$($cfg.UpstreamPort)"
    $lines = @(
        "http_proxy=http://$pair@$upstream",
        "https_proxy=http://$pair@$upstream",
        "HTTP_PROXY=http://$pair@$upstream",
        "HTTPS_PROXY=http://$pair@$upstream"
    )
    [System.IO.File]::WriteAllText($SecretEnv, (($lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
    $env:DOCKER_BUILDKIT = '1'

    & $DockerExe build --secret "id=proxy_env,src=$SecretEnv" -f "$Build\Dockerfile.gateway" -t 'cc-netgw:1.0' $Build
    if ($LASTEXITCODE -ne 0) { throw "Gateway image build failed ($LASTEXITCODE)" }

    & $DockerExe build --secret "id=proxy_env,src=$SecretEnv" -f "$Build\Dockerfile.claude" -t 'cc-claude:1.0' $Build
    if ($LASTEXITCODE -ne 0) { throw "Claude image build failed ($LASTEXITCODE)" }
}
finally {
    if (Test-Path -LiteralPath $SecretEnv) { Remove-Item -LiteralPath $SecretEnv -Force -ErrorAction SilentlyContinue }
    Remove-Item Env:DOCKER_BUILDKIT -ErrorAction SilentlyContinue
}

$hist1 = (& $DockerExe history --no-trunc cc-netgw:1.0 | Out-String)
$hist2 = (& $DockerExe history --no-trunc cc-claude:1.0 | Out-String)
$pass = $pair.Split(':')[1]
foreach ($txt in @($hist1, $hist2)) {
    if ($txt.Contains($pass)) { throw 'Credential leak detected in image history.' }
}
foreach ($img in @('cc-netgw:1.0', 'cc-claude:1.0')) {
    $envText = (& $DockerExe inspect -f '{{json .Config.Env}}' $img | Out-String)
    if ($envText.Contains($pass)) { throw "Credential found in image env: $img" }
}

# Non-root and binary sanity checks (no identity, --version only, no network).
$verOut = (& $DockerExe run --rm --network none --entrypoint /usr/local/bin/claude cc-claude:1.0 --version 2>&1 | Out-String).Trim()
$idOut = (& $DockerExe run --rm --network none --entrypoint id cc-claude:1.0 2>&1 | Out-String).Trim()

$logDir = Join-Path $Root 'logs'
New-Item -ItemType Directory -Path $logDir -Force | Out-Null

[ordered]@{
    time = (Get-Date -Format 'o')
    claudeVersionOutput = $verOut
    claudeUserId = $idOut
    historySecretLeakCheck = 'passed'
    passwordFreeEnvCheck = 'passed'
} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $logDir 'build-verification.json') -Encoding UTF8

Write-Host "Build verification passed. Claude binary: $verOut | User: $idOut"
