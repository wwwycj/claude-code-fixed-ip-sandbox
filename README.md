# Claude Code Fixed-IP Fail-Closed Sandbox

[简体中文详细说明](README.zh-CN.md) | **English**

A Docker-based sandbox on Windows (Docker Desktop + WSL2) for running **Claude Code** with:

- **One fixed exit IP**: all business traffic exits exclusively through a single upstream HTTP proxy (`UPSTREAM_PROXY_IP:UPSTREAM_PROXY_PORT`) with Basic authentication. The exit IP is verified to match an expected IP; any drift or probe failure stops the business container.
- **Hard fail-closed network isolation**: the business container sits only on an `internal: true` Docker bridge with **no default gateway route** and cannot reach the internet directly. The gateway container locks its own egress with `iptables` so its only allowed outbound non-loopback destination is the upstream proxy IP and port. It never falls back to the host's home broadband or direct WAN.
- **Optional encrypted underlay transport**: a host-level TUN tunnel client adapter can carry the connection to the upstream proxy IP. Websites still see only your upstream static proxy IP (never the tunnel client's exit IP); the underlay only encrypts the transport leg between your PC and the upstream proxy endpoint.
- **Pure US environment inside the container**: `en_US.UTF-8` locale, `America/Chicago` timezone (Dallas time, matching a US central exit IP; change if your proxy is elsewhere), `hostname = desktop-us01`, US 12-hour `AM/PM` date formatting, and an ASCII-only runtime environment. All scripts and code files are pure ASCII and run under **Windows PowerShell 5.1 (`powershell.exe`)** and PowerShell 7.
- **Anonymous by default**: built and verified without an Anthropic account, OAuth token, or API key. Identity injection is a deliberate, separate step you perform after testing.
- **External Windows watchdog**: runs as a Windows Scheduled Task outside Docker (`SYSTEM` account, system `powershell.exe`) so the sandboxed process cannot stop or tamper with it. On link loss or IP mismatch it writes `QUARANTINE.lock` and stops the business container; manual restarts stay blocked until an explicit verified recovery.

---

## 1. Architecture

```text
+--------------------- Windows Host (WSL2 / Docker Desktop) ---------------------+
|  External Watchdog (Windows Scheduled Task, powershell.exe, outside Docker)     |
|     - checks underlay TUN adapter + route to UPSTREAM_PROXY_IP                  |
|     - checks exit IP via gateway proxy == EXPECTED_EXIT_IP                      |
|     - checks Anthropic API reachability via gateway proxy                       |
|     - on failure: writes QUARANTINE.lock + docker stop cc-claude                |
|                                                                                |
|  +---------------- cc-claude (business, uid 10002) ----------------+            |
|  |  Claude Code native binary (linux-x64, official SHA-256 verified) |            |
|  |  locale: en_US.UTF-8   TZ: America/Chicago   host: desktop-us01   |            |
|  |  HTTP_PROXY=http://172.31.240.2:18080 (NO_PROXY empty)            |            |
|  |  Network: ONLY cc_internal (internal: true, 172.31.240.0/24)      |            |
|  |  /proc/net/route has NO default gateway -> direct internet = fail|            |
|  |  read_only rootfs, cap_drop ALL, no-new-privileges, no docker.sock|            |
|  +-------------------------+----------------------------------------+            |
|                            | HTTP CONNECT / plain HTTP to 172.31.240.2:18080     |
|                            v (no upstream credentials inside this container)     |
|  +---------------- cc-netgw (gateway, proxy drops to uid 10001) ----+            |
|  |  Local proxy listener on 172.31.240.2:18080 (3600s idle timeout) |            |
|  |  Auth file mounted ONLY here as Docker secret /run/secrets/nm_auth|            |
|  |  iptables OUTPUT policy = DROP                                   |            |
|  |    ALLOW tcp -> $UPSTREAM_PROXY_IP : $UPSTREAM_PROXY_PORT ONLY     |            |
|  |  IPv6 INPUT/FORWARD/OUTPUT = DROP; ip_forward = 0                 |            |
|  +-------------------------+----------------------------------------+            |
|                            |                                                      |
|             cc_egress (172.31.241.0/24, only gateway attached)                   |
|                            |                                                      |
+----------------------------|----------------------------------------------------+
                             v
        [ Optional Underlay TUN Adapter on Host: UNDERLAY_ADAPTER_NAME ]
                             |  (encrypted transport leg to upstream IP)
                             v
                  UPSTREAM_PROXY_IP:UPSTREAM_PROXY_PORT
                  (HTTP proxy with CONNECT + Basic auth)
                             |
                             v
                 Internet / api.anthropic.com
                 (sees ONLY the upstream fixed IP)
```

### Key components and why they are separated

- **Business container (`cc-claude`)**: runs as non-root `uid=10002`. It only has the internal proxy URL (`http://172.31.240.2:18080`) and never knows the upstream proxy password or upstream endpoint. It is attached to one network (`cc_internal`) with `internal: true`, so even if someone unsets proxy variables, packets cannot be routed off the host.
- **Gateway container (`cc-netgw`)**: holds the upstream credentials (read from a Docker secret file `/run/secrets/nm_auth`), adds `Proxy-Authorization: Basic ...` when talking to the upstream proxy, and enforces egress restrictions with `iptables`. Its entrypoint starts as root only to program `iptables` (capabilities: `NET_ADMIN`, `SETUID`, `SETGID`), then the Python proxy process drops permanently to `uid=10001` before binding port `18080`.
- **Host external watchdog**: Windows Scheduled Task running outside the container boundary. A process inside `cc-claude` cannot stop a `SYSTEM` Scheduled Task or clear a host-side `QUARANTINE.lock`.

---

## 2. Why an optional encrypted underlay helps (and what it does NOT do)

Many static ISP proxy providers expose HTTP / SOCKS5 on a **plaintext** TCP port (no TLS wrapper around the proxy hop itself).

- Small requests (like an HTTP `401` from an API health probe) may pass over a direct cross-border connection, creating a false impression that the link is healthy.
- Larger or sustained response bodies on a plaintext cross-border proxy port can be reset mid-stream by network interference.

Putting a host-level encrypted TUN tunnel underneath solves the transport problem:

- Traffic from the gateway container to `UPSTREAM_PROXY_IP:PORT` is routed by Windows into the TUN adapter (`UNDERLAY_ADAPTER_NAME`), where it is encrypted inside the tunnel client's transport.
- `gateway_proxy.py` still connects to `UPSTREAM_PROXY_IP:PORT` and authenticates to the upstream proxy itself.
- Target websites see the **upstream proxy exit IP**, not the tunnel client's exit node IP. (Verify with `api.ipify.org`—the scripts assert exact string equality with `EXPECTED_EXIT_IP`.)

If your upstream proxy is already reached cleanly without an underlay, you can adapt the checks in `.env` (set `UNDERLAY_ADAPTER_NAME` to the egress interface name used to reach the proxy, e.g. `Ethernet` or `Wi-Fi`), though running on an unencrypted cross-border proxy port is generally less reliable. **Do not use this in a way that violates local network regulations.**

---

## 3. Repository layout

```text
.
├── .env.example                 # Non-secret template of local configuration (copy to .env)
├── .gitattributes               # Enforces LF on *.sh / *.py so Windows clones run cleanly
├── .gitignore                   # Excludes .env, real credentials, binaries, locks, logs, workspace
├── compose.yaml                 # Two-container topology, internal network, resource/cap limits, US env
├── build/
│   ├── Dockerfile.claude        # Business image: Debian slim + en_US.UTF-8 + America/Chicago + binary
│   ├── Dockerfile.gateway       # Gateway image: Python 3 + iptables + curl + CA certs
│   ├── gateway_entry.sh         # Configures iptables from env, then execs gateway proxy
│   ├── gateway_proxy.py         # Non-root HTTP CONNECT/plain-HTTP relay to upstream with Basic auth
│   └── settings.json            # Seed Claude settings (disables auto-updater for reproducibility)
├── scripts/
│   ├── Common.ps1               # Reads .env as UTF-8 (works with non-ASCII adapter names)
│   ├── Fetch-ClaudeBinary.ps1   # Downloads official linux-x64 binary + manifest, verifies SHA-256/size
│   ├── Build-Sandbox.ps1        # Builds images via BuildKit secret mount, verifies zero password leak
│   ├── Start-Sandbox.ps1        # Hard-gates underlay, starts gateway, verifies IP, starts & tests business
│   ├── Stop-Sandbox.ps1         # Cleanly stops both containers (preserves volumes & workspace)
│   ├── Enter-Claude.ps1         # Runs interactive claude session inside running container
│   ├── Watchdog.ps1             # External loop: TUN check, exit-IP check, API check, quarantine lock
│   ├── Install-Watchdog.ps1     # Registers/updates the SYSTEM Scheduled Task using powershell.exe
│   └── Recover-Sandbox.ps1      # Verifies link + gateway exit IP, clears lock, runs full acceptance
└── secrets/
    └── nm_auth.example.txt      # Template showing single-line user:password format
```

**Files never committed to Git** (enforced by `.gitignore`): `.env`, `secrets/nm_auth.txt`, `build/claude-linux-x64`, `build/proxy.env`, `QUARANTINE.lock`, `logs/`, `workspace/`.

---

## 4. Prerequisites

1. **Windows 10/11 64-bit** with hardware virtualization enabled in BIOS (`Intel Virtualization Technology` / VT-x = `Enabled`, not just VT-d). Verify hypervisor presence with `systeminfo` or `Get-Service hvhost,vmcompute`.
2. **Modern WSL 2** (Store/web release supporting `wsl --version`). On older Windows inbox WSL, update directly via:
   ```powershell
   wsl --update --web-download
   wsl --set-default-version 2
   ```
3. **Docker Desktop** with WSL2 backend installed and running. You can place Docker itself and its WSL data disk on a non-system drive (for example `D:\Docker\Docker` and `D:\Docker\wsl`) via Docker Desktop installer flags or settings. Set resources suitable for your machine (tested with 4 CPU / 6 GB RAM / 4 GB swap).
4. An **upstream HTTP proxy endpoint** supporting `CONNECT` and **Basic username:password authentication**, ideally a static dedicated IP (so exit IP and timezone stay consistent). Default port in `.env.example` is `48112`, configurable.
5. Optional but recommended if direct cross-border link to the proxy is unstable: a **TUN-mode tunnel client** running on Windows that routes traffic to `UPSTREAM_PROXY_IP` through its TUN network adapter. Find its adapter name via `Get-NetAdapter`.

> PowerShell notes: all `.ps1` scripts in this repository are **pure ASCII**, so Windows PowerShell 5.1 (`powershell.exe`) parses them without BOM/encoding issues. Non-ASCII values such as localized adapter names are kept only inside `.env` and read explicitly as UTF-8 by `Common.ps1`. Never paste non-ASCII characters directly into `.ps1` files.

---

## 5. Step-by-step operation process

Open a normal PowerShell window (run PowerShell **as Administrator** for `Install-Watchdog.ps1` and for setting ACLs on the credential file). All commands below use built-in Windows PowerShell 5.1 (`powershell.exe`); substituting `pwsh` is also fine.

### Step 1 — Clone the repository

```powershell
git clone https://github.com/<your-github-user>/claude-code-fixed-ip-sandbox.git
cd claude-code-fixed-ip-sandbox
$Root = (Get-Location).Path
```

If `git` is not installed, download the repository ZIP and extract it to a folder without special characters.

### Step 2 — Configure local parameters in `.env`

Copy `.env.example` to `.env` and edit `.env` with your actual values:

```powershell
Copy-Item .env.example .env
notepad .env
```

Example contents (documentation placeholder IP `203.0.113.10` — replace with your real upstream proxy IP):

```ini
UPSTREAM_PROXY_IP=203.0.113.10
UPSTREAM_PROXY_PORT=48112
EXPECTED_EXIT_IP=203.0.113.10
UNDERLAY_ADAPTER_NAME=YourTunnelAdapter
DOCKER_EXE=D:/Docker/Docker/resources/bin/docker.exe
```

Field meanings:

- `UPSTREAM_PROXY_IP`: fixed upstream HTTP proxy IPv4 address. Injected into the gateway container environment; `gateway_entry.sh` builds its `iptables` allow rule from this value and `gateway_proxy.py` connects only to it.
- `UPSTREAM_PROXY_PORT`: upstream proxy port (default `48112`).
- `EXPECTED_EXIT_IP`: exact exit IP string the watchdog and startup checks expect from `https://api.ipify.org`. For a static ISP proxy this equals `UPSTREAM_PROXY_IP`; set explicitly if your provider maps one entry IP to another exit IP.
- `UNDERLAY_ADAPTER_NAME`: Windows network adapter name that must be `Up` and hold the route to `UPSTREAM_PROXY_IP` (e.g., a TUN adapter name from `Get-NetAdapter`). If not using an underlay and you want to rely on a normal uplink adapter, put that interface's exact name (e.g. `Ethernet`). Note: this checks interface routing, not content filtering, for non-tunnel uplinks.
- `DOCKER_EXE`: path to `docker.exe` if it is not on your `PATH` (Docker Desktop installed to a custom drive is usually at `<InstallDir>\resources\bin\docker.exe`).

### Step 3 — Store upstream credentials outside Git

Create `secrets/nm_auth.txt` containing **one single line** `username:password` (no quotes, no trailing spaces), then lock down its NTFS permissions to your user and SYSTEM:

```powershell
# Replace with your actual upstream proxy username and password
[System.IO.File]::WriteAllText("$Root\secrets\nm_auth.txt", "YOUR_USERNAME:YOUR_PASSWORD", (New-Object System.Text.UTF8Encoding($false)))

icacls "$Root\secrets\nm_auth.txt" /inheritance:r
icacls "$Root\secrets\nm_auth.txt" /grant:r "$env:USERNAME:F" "SYSTEM:F"
```

- The credential file is mounted **only** into `cc-netgw` via Docker secrets (`/run/secrets/nm_auth`). It is never placed in image layers, never in container environment variables, and never mounted into `cc-claude`.
- If you accidentally share the machine or commit folder, run `git status --ignored` and confirm `.env` and `secrets/nm_auth.txt` appear under ignored files, not staged files.

### Step 4 — Bring up the underlay link and keep Windows system proxy off

1. Start and connect your tunnel client to its US node, with TUN mode enabled and a US direct/global routing mode that covers `UPSTREAM_PROXY_IP`.
2. Keep the Windows user HTTP system proxy (`ProxyEnable`) set to `0` so host applications don't bypass or divert through another local HTTP proxy. All scripts below set `ProxyEnable=0` automatically (note: some tunnel clients turn system proxy back on when connecting—re-check after reconnecting).
3. Verify adapter status and routing from PowerShell:

```powershell
# Load values from .env for manual verification
Get-Content .env | ForEach-Object { if ($_ -match '^([^=]+)=(.*)$') { Set-Item -Path "Env:$($matches[1])" -Value $matches[2] } }

Get-NetAdapter -Name $env:UNDERLAY_ADAPTER_NAME
Find-NetRoute -RemoteIPAddress $env:UPSTREAM_PROXY_IP | Where-Object { $_.PSObject.Properties['NextHop'] } | Select-Object -First 1 InterfaceAlias, NextHop
```

The route's `InterfaceAlias` must equal `UNDERLAY_ADAPTER_NAME`.

> **Known TUN client quirk (observed in testing):** disabling and re-enabling a tunnel adapter via `Disable-NetAdapter` / `Enable-NetAdapter` may leave the GUI showing "connected" while its default route to `198.18.0.x` is never restored. If routing fails, disconnect and reconnect inside the tunnel client's own UI (power button toggle) instead of toggling the NIC, and verify with `Find-NetRoute`.

### Step 5 — Download the official Claude Code binary and verify SHA-256

Do not bake a third-party or unverified binary into the image. `Fetch-ClaudeBinary.ps1` reads the official release index (`https://downloads.claude.ai/claude-code-releases`), fetches `manifest.json`, downloads the official `linux-x64/claude` native binary, and verifies exact SHA-256 and byte size before moving it into `build/`.

```powershell
# Direct download (if host can reach downloads.claude.ai directly or via underlay):
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Fetch-ClaudeBinary.ps1"

# If you must download through your upstream HTTP proxy:
powershell -NoProfile -ExecutionPolicy Bypass -Command "& '$Root\scripts\Fetch-ClaudeBinary.ps1' -ProxyUrl 'http://$($env:UPSTREAM_PROXY_IP):$($env:UPSTREAM_PROXY_PORT)' -ProxyCredential (Get-Credential)"
```

This writes `build/claude-linux-x64` (~326 MB), `build/VERSION`, and `build/manifest.json` — all excluded from Git. To re-verify an already-downloaded file without re-downloading:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Fetch-ClaudeBinary.ps1" -VerifyOnly
```

### Step 6 — Build both Docker images

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Build-Sandbox.ps1"
```

What `Build-Sandbox.ps1` does:

1. Normalizes `gateway_entry.sh` to LF line endings so CRLF cannot break its shebang on Linux.
2. Generates a temporary `build/proxy.env` (UTF-8, LF) with `http_proxy`/`https_proxy` pointing to your upstream proxy with Basic credentials, and mounts it via BuildKit `--secret id=proxy_env` during `apt-get` only.
3. Deletes `build/proxy.env` in a `finally` block.
4. Inspects `docker history --no-trunc` and `Config.Env` of both images to prove the proxy password is absent.
5. Runs `claude --version` and `id` in throwaway `--network none` containers and saves `logs/build-verification.json` (expected: version string like `2.1.xxx (Claude Code)` and `uid=10002(claude)`).

If `docker build` times out during `apt-get`: the Dockerfiles already set `Acquire::Retries=5`, `Pipeline-Depth=0`, `Dl-Limit=1500` and `Timeout=20` to avoid connection bursts against the upstream proxy. Simply re-run the script.

### Step 7 — Install the external watchdog Scheduled Task

Run this once in an **Administrator** PowerShell window:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Install-Watchdog.ps1"
```

This registers `ClaudeSandboxWatchdog` running as `SYSTEM` at Windows startup via `C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe` (built-in, independent of any third-party runtime). The task's working root is passed implicitly by script path (`scripts/Watchdog.ps1` resolves its parent folder).

### Step 8 — Start the sandbox and run full anonymous acceptance

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Start-Sandbox.ps1"
```

Startup refuses to proceed unless:

- `QUARANTINE.lock` does not exist.
- The underlay adapter is `Up` and the best route to `UPSTREAM_PROXY_IP` uses that adapter.
- Gateway local proxy returns an exit IP **exactly** equal to `EXPECTED_EXIT_IP` (polled up to 15 × 2s). If not, the gateway is stopped and the business container is never started.

Once `cc-claude` starts, acceptance verifies and records to `logs/acceptance-latest.json`:

- Direct egress without proxy fails (`curl http://1.1.1.1` fails — expected and required).
- Proxied exit IP from inside `cc-claude` equals `EXPECTED_EXIT_IP`.
- `https://api.anthropic.com/v1/models` returns HTTP `200`, `401`, or `429` (`401` is normal with no API key).
- Not privileged, non-host network, attached to exactly 1 network (`cc_internal`), read-only rootfs, no `docker.sock` mount, no upstream port or `Proxy-Authorization` leaked into business environment variables.
- `LANG=en_US.UTF-8`, `LC_ALL=en_US.UTF-8`, `/etc/timezone=America/Chicago`.

If any check fails, `Start-Sandbox.ps1` stops `cc-claude` and writes `QUARANTINE.lock`.

### Step 9 — Enter the sandbox and run Claude Code (anonymous first)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Enter-Claude.ps1"
```

Run from a real interactive terminal (this uses `docker exec -it`). Inside `/workspace`, any files you create are stored in `<RepoRoot>\workspace\` on Windows. Claude's own config directory (`/home/claude/.claude`) is a named Docker volume (`cc-claude-config`) that survives container recreation. Auto-updates are disabled (`DISABLE_AUTOUPDATER=1`) so your verified binary hash stays fixed.

At this point you can test anonymous CLI behavior (`claude --version`, `/help`, network behavior). **Claude API calls will not run until you choose and inject an authentication method** (see Section 8).

### Daily stop / start

```powershell
# Stop both containers (keeps workspace and config volume):
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Stop-Sandbox.ps1"

# Start again after confirming tunnel client is connected:
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Start-Sandbox.ps1"
```

---

## 6. Manual verification commands (trust, but verify)

```powershell
$docker = "D:\Docker\Docker\resources\bin\docker.exe"  # adjust if docker.exe is on PATH -> use "docker"

# 1. Exit IP from business container (expect your exact upstream IP):
& $docker exec cc-claude curl -sS https://api.ipify.org

# 2. Routing table inside business container (expect NO default gateway 0.0.0.0):
& $docker exec cc-claude cat /proc/net/route

# 3. Direct egress without proxy MUST fail:
& $docker exec cc-claude sh -c 'env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy curl -v --max-time 5 http://1.1.1.1'

# 4. Gateway outbound firewall rules (only upstream IP:port allowed to non-loopback):
& $docker exec cc-netgw iptables -S OUTPUT

# 5. Gateway iptables user (proxy process runs as 10001, not root):
& $docker top cc-netgw

# 6. US locale, timezone and hostname inside business:
& $docker exec cc-claude sh -c 'hostname; locale; date; ls -l /etc/localtime'

# 7. Confirm no upstream proxy variables inside business:
& $docker exec cc-claude env
```

---

## 7. Watchdog, quarantine and recovery behavior

### When the watchdog quarantines the sandbox

While `cc-claude` is running, the watchdog checks roughly every 10 seconds (exit IP every other tick):

1. Underlay adapter (`UNDERLAY_ADAPTER_NAME`) is `Up` and route to `UPSTREAM_PROXY_IP` goes through it.
2. Exit IP seen through the gateway proxy equals `EXPECTED_EXIT_IP` (probed via `api.ipify.org`).
3. Anthropic API endpoint returns `200`/`401`/`429` via the gateway proxy (two consecutive failures 4 seconds apart trigger isolation).

On failure the watchdog:

- Writes `QUARANTINE.lock` with timestamp and reason in the repository root.
- Runs `docker stop --time 5 cc-claude`.
- Keeps enforcing the lock: if someone runs `docker start cc-claude` manually or starts via any external script, the watchdog stops it again within ~5 seconds.
- Does **not** auto-clear the lock when the network comes back. This prevents flapping links from silently re-exposing an authenticated session.

### After a Windows reboot

- Docker containers have `restart: "no"`. After reboot they stay stopped until you start them.
- The watchdog Scheduled Task (`AtStartup`) also starts. With no `QUARANTINE.lock` and no running business container, it idles quietly; if a lock exists it makes sure `cc-claude` remains stopped.
- After reboot: start Docker Desktop, connect your tunnel client, confirm route via `Get-NetRoute` / `Find-NetRoute`, then run `Start-Sandbox.ps1`.

### Recovering from quarantine

First investigate the cause (`logs\watchdog-YYYYMMDD.log`, tunnel client connection state). If it was an expected tunnel reconnect or brief proxy outage and your link is healthy again:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Recover-Sandbox.ps1"
```

`Recover-Sandbox.ps1` refuses to clear `QUARANTINE.lock` until it confirms: (a) the underlay adapter is `Up` and routes to the upstream IP, and (b) the gateway local proxy returns the exact expected exit IP. Only then does it delete the lock and call `Start-Sandbox.ps1` for full acceptance.

### Running controlled fault drills yourself

You can safely reproduce the drills in an **anonymous (pre-auth)** state to verify your installation:

1. **Manual start under lock**: run `docker stop cc-claude`, create an empty `QUARANTINE.lock` file in the root, then run `docker start cc-claude`. Within ~5 seconds the watchdog stops it again. Use `Recover-Sandbox.ps1` afterwards to clear and re-accept.
2. **Gateway restart transient**: while business is running, run `docker restart cc-netgw`. The exit-IP probe fails during gateway restart; the watchdog should write `QUARANTINE.lock` and stop `cc-claude`. This is intentional fail-closed behavior (do not restart the gateway casually while an authenticated session is active).
3. **TUN link loss simulation**: disconnect your tunnel client from its UI. The watchdog detects adapter/route loss and quarantines `cc-claude` (typically within ~10–20 seconds). Reconnect the tunnel client, then run `Recover-Sandbox.ps1`.

---

## 8. Injecting Claude authentication (do this last, after all network tests pass)

By design, this repository ships **without** any Anthropic credential and defaults to `identityInjected = false` acceptance. Choose **one** authentication method at a time — Anthropic's official IAM precedence is `ANTHROPIC_AUTH_TOKEN` > `ANTHROPIC_API_KEY` > `apiKeyHelper` > subscription OAuth, and mixing them can cause unexpected billing or account selection.

### Option A — Console API key (`ANTHROPIC_API_KEY`, pay-as-you-go)

Best if you want token billing via Anthropic Console. To avoid writing the key into Git-tracked scripts, compose files, or image layers, create a **local untracked helper script** or pass the key interactively at exec time:

```powershell
# Example: pass key for one interactive session without saving it in any repo file
$k = Read-Host "Paste ANTHROPIC_API_KEY (input hidden)" -AsSecureString
$plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($k))
& D:\Docker\Docker\resources\bin\docker.exe exec -it -e ANTHROPIC_API_KEY=$plain -e ANTHROPIC_AUTH_TOKEN= -u 10002:10002 -w /workspace cc-claude /usr/local/bin/claude
$plain = $null
```

Note: `docker exec -e ...` passes the variable only to that process tree (it does not modify container `Config.Env` or image layers, and it disappears when the process exits). You can save a personalized launcher **outside** the repository folder if you prefer not to paste keys.

### Option B — Claude Pro / Max / Ultra subscription OAuth (`claude auth login`)

Credentials obtained via OAuth are stored inside `/home/claude/.claude/.credentials.json` on the persistent named volume `cc-claude-config` (mode `0600`).

**Important browser hygiene warning:** during OAuth login, Claude prints a login URL that you open in a browser on the Windows host. Your default Windows browser may send your local `Accept-Language` (e.g., non-US locale), local timezone offset (`Intl.DateTimeFormat`), and connect directly from your **home broadband IP** (if system proxy is off, which our scripts enforce!).

To keep the auth step consistent with your sandbox's US fixed-IP profile:

1. Do **not** open the OAuth URL on a direct home connection. Use an isolated, clean browser profile configured with:
   - US English language (`en-US`) and US Accept-Language.
   - Timezone matching your upstream exit IP's region (`America/Chicago` for Dallas; override via launch environment/flags or profile settings).
   - WebRTC disabled or restricted so it cannot leak a host/public IP outside the proxy.
   - Traffic forced through the **same upstream proxy** (or an extension/proxy PAC pointing to `http://<UPSTREAM_PROXY_IP>:<UPSTREAM_PROXY_PORT>` with proxy auth prompt — avoid putting passwords on command lines, as process command lines are visible locally).
2. Open the OAuth URL in that isolated profile, approve, paste the code back into `claude` in the sandbox.
3. Verify inside the container that `~/.claude/.credentials.json` exists and `claude auth status` reports the expected account type. Ensure `ANTHROPIC_API_KEY` is not set in the container environment when using OAuth.

Compliance note: per Anthropic's official terms, subscription OAuth tokens are intended for official Claude Code / Claude.ai usage. Check current official documentation and pricing before purchasing a plan.

---

## 9. How this compares to common off-the-shelf approaches

We reviewed existing public approaches before building this:

- **Official `claude-code` devcontainer `init-firewall.sh`** ([anthropics/claude-code](https://github.com/anthropics/claude-code)): runs `iptables`+`ipset` inside a **single container** granted `NET_ADMIN`/`NET_RAW`, whitelists resolved GitHub/API IPs, and egresses **directly** to those IPs (with UDP 53 allowed and access to host subnet). It does not force traffic through an upstream Basic-auth HTTP proxy or a fixed static proxy IP, and the sandboxed container holds its own firewall capability. Here, the business container has **zero** capabilities and no default gateway, while a separate gateway holds all firewall authority and upstream credentials.
- **Official `sandbox-runtime` (`srt-proxy`)** ([anthropics/sandbox-runtime](https://github.com/anthropics/sandbox-runtime)): a strong local sandbox runtime, but its proxy model focuses on TLS interception/MITM (`--ca-fd`) and parent proxy token files using `Bearer` tokens (`--parent-proxy`), not an upstream ISP HTTP proxy requiring `Basic` proxy authentication. This project forwards HTTPS transparently via HTTP `CONNECT` without decrypting TLS, and injects `Basic` auth at the gateway.
- **Community Squid two-container setups** (e.g. [MyKEms/claude-code-sandbox](https://github.com/MyKEms/claude-code-sandbox)): similar two-container philosophy (a Squid proxy sidecar and a client container), which validates the architecture. However, Squid by default dials destination IPs directly unless configured with a `cache_peer` parent, has no `iptables` egress lock limiting the gateway container itself to a single upstream IP, and some setups bind-mount host SSH keys or `~/.claude` and pass `ANTHROPIC_API_KEY` into the container. This project keeps business identity empty by default, locks gateway iptables to one upstream `IP:port`, and adds an out-of-container Windows watchdog with persistent quarantine locks.

Inspiration borrowed from Squid's `read_timeout` practice: `gateway_proxy.py` uses a **3600-second** socket idle timeout so long model thinking pauses or long-running tool executions don't drop the tunnel after two minutes.

---

## 10. Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `Docker daemon is not reachable` | Docker Desktop not started or WSL engine still booting | Start Docker Desktop, wait until whale icon is steady, run `wsl --update --web-download` if WSL reports update required |
| `ABORT: Underlay TUN adapter ... is not active or route ... is not via that adapter` | Tunnel client disconnected, TUN off, or Windows picked physical NIC route | Connect tunnel client in US mode with TUN enabled; verify with `Find-NetRoute -RemoteIPAddress <UPSTREAM_PROXY_IP>` |
| `Start-Sandbox.ps1` throws `QUARANTINE.lock exists` | Previous probe failure or drill triggered lock | Check `logs\watchdog-*.log`; once link is healthy run `Recover-Sandbox.ps1` (do not simply delete the lock blindly) |
| `Gateway local proxy did not confirm exact expected exit IP` | Upstream proxy down, bad auth file, or tunnel not carrying route to proxy IP | Verify `secrets/nm_auth.txt` is exactly `user:password`, test `curl -x http://user:pass@IP:PORT https://api.ipify.org` from host while tunnel is connected |
| `curl: (7) Failed to connect to 1.1.1.1` printed during test | Expected result of negative network test | Not an error — confirms business container cannot bypass proxy |
| Non-ASCII error in `.ps1` | Edited `.ps1` with non-ASCII characters or wrong encoding in PS 5.1 | Keep `.ps1` ASCII-only; put localized strings/adapter names in `.env` (read via UTF-8 by `Common.ps1`) |
| `Gateway image build failed` during `apt-get` | Cross-border upstream reset / congestion | Re-run `Build-Sandbox.ps1`; ensure tunnel client stays connected during build (build-time apt traffic goes via upstream proxy, which itself rides over the underlay) |
| OAuth browser opens with wrong locale/IP | Host default browser bypasses proxy | Use the isolated clean browser profile described in Section 8, Option B |

---

## 11. Security boundaries (honest limits)

- **Protects**: outbound IP path of Claude Code inside the sandbox (no direct fallback to home broadband), upstream credential confidentiality from the business container and image layers, container filesystem scope (read-only rootfs, only `workspace/` and `claude` config volume writable), and automatic fail-closed stopping on link/IP failure.
- **Does not automatically protect**: the host browser's locale/IP fingerprint during OAuth login unless you configure a clean browser profile as described above; DNS or telemetry from other host applications outside the sandbox; behavior if you deliberately mount extra host directories or run with `--privileged`.
- **Operational hygiene**: never commit `.env` or `secrets/nm_auth.txt`; review `git status` before pushing your own fork; keep your tunnel client's subscription credentials and upstream proxy password off screenshots and logs.
