# Shared helper for reading local .env configuration.
# Pure ASCII on purpose so Windows PowerShell 5.1 and PowerShell 7 both parse it identically.

function Get-SandboxConfig {
    param([string]$Root)

    $envPath = Join-Path $Root '.env'
    if (-not (Test-Path -LiteralPath $envPath)) {
        throw ".env not found at $envPath. Copy .env.example to .env and fill in your values first."
    }

    $cfg = @{
        Root                 = $Root
        UpstreamIP           = ''
        UpstreamPort         = '48112'
        ExpectedExitIP       = ''
        UnderlayAdapterName  = ''
        DockerExe            = 'docker'
        HealthCheckUrl       = 'https://api.anthropic.com/v1/models'
        InternalProxyUrl     = 'http://172.31.240.2:18080'
    }

    $lines = [System.IO.File]::ReadAllLines($envPath, [System.Text.Encoding]::UTF8)
    foreach ($line in $lines) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.TrimStart().StartsWith('#')) { continue }
        $idx = $line.IndexOf('=')
        if ($idx -lt 1) { continue }
        $k = $line.Substring(0, $idx).Trim()
        $v = $line.Substring($idx + 1).Trim()
        switch ($k) {
            'UPSTREAM_PROXY_IP'      { $cfg.UpstreamIP = $v }
            'UPSTREAM_PROXY_PORT'    { $cfg.UpstreamPort = $v }
            'EXPECTED_EXIT_IP'       { $cfg.ExpectedExitIP = $v }
            'UNDERLAY_ADAPTER_NAME'  { $cfg.UnderlayAdapterName = $v }
            'DOCKER_EXE'             { if ($v) { $cfg.DockerExe = $v } }
            'HEALTH_CHECK_URL'       { if ($v) { $cfg.HealthCheckUrl = $v } }
        }
    }

    if (-not $cfg.ExpectedExitIP) { $cfg.ExpectedExitIP = $cfg.UpstreamIP }
    foreach ($key in @('UpstreamIP', 'UpstreamPort', 'UnderlayAdapterName', 'ExpectedExitIP')) {
        if ([string]::IsNullOrWhiteSpace($cfg[$key])) {
            throw ".env is missing a required value for $key"
        }
    }

    if (-not (Test-Path -LiteralPath $cfg.DockerExe)) {
        $cmd = Get-Command $cfg.DockerExe -ErrorAction SilentlyContinue
        if ($cmd) {
            $cfg.DockerExe = $cmd.Source
        } else {
            throw "Docker CLI not found ($($cfg.DockerExe)). Set DOCKER_EXE in .env to the full path of docker.exe."
        }
    }

    return $cfg
}
# Ensure Docker Desktop daemon is reachable; launch Docker Desktop if needed and wait.
# Uses Start-Process with file redirection to avoid PS 5.1 NativeCommandError on native stderr.
function Ensure-DockerRunning {
    param([string]$DockerExe, [int]$TimeoutSeconds = 150)

    function Test-DockerDaemon([string]$exe) {
        $tmpOut = Join-Path $env:TEMP ('cc_docker_info_' + [guid]::NewGuid().ToString('N') + '.out')
        $tmpErr = Join-Path $env:TEMP ('cc_docker_info_' + [guid]::NewGuid().ToString('N') + '.err')
        try {
            $p = Start-Process -FilePath $exe -ArgumentList @('info', '--format', '{{.ServerVersion}}') -PassThru -Wait -RedirectStandardOutput $tmpOut -RedirectStandardError $tmpErr -ErrorAction SilentlyContinue
            return ($p -and $p.ExitCode -eq 0)
        } catch {
            return $false
        } finally {
            Remove-Item -LiteralPath $tmpOut -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $tmpErr -Force -ErrorAction SilentlyContinue
        }
    }

    if (Test-DockerDaemon $DockerExe) { return }

    Write-Host '[INFO] Docker daemon not ready. Launching Docker Desktop and waiting (up to 150s)...'
    $candidates = @()
    if ($DockerExe -and (Test-Path -LiteralPath $DockerExe)) {
        $resBin = Split-Path -Parent $DockerExe
        $resDir = Split-Path -Parent $resBin
        $dockerRoot = Split-Path -Parent $resDir
        $candidates += (Join-Path $dockerRoot 'Docker Desktop.exe')
    }
    $candidates += (Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe')
    if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Docker\Docker\Docker Desktop.exe') }

    $ddExe = $candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    if (-not $ddExe) {
        throw 'Docker daemon is not running and Docker Desktop.exe could not be located. Start Docker Desktop manually first.'
    }

    Start-Process -FilePath $ddExe | Out-Null
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 3
        if (Test-DockerDaemon $DockerExe) {
            Start-Sleep -Seconds 3
            Write-Host '[INFO] Docker daemon is ready.'
            return
        }
    }
    throw "Docker daemon did not become ready within $TimeoutSeconds seconds. Open Docker Desktop and check WSL status."
}
