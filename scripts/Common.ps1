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
