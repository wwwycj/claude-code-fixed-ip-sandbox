# Claude Code Fixed-IP Fail-Closed Sandbox (US environment, China-friendly setup)

[English](README.md) | [简体中文详细说明](README.zh-CN.md)

**The short version:** this project runs the official, unmodified **Claude Code** CLI on Windows (Docker Desktop + WSL2) with a **single fixed dedicated proxy IP** and a **strict "if the link looks wrong, stop the container and never touch your home broadband" rule**. It also gives your Claude sessions a clean US English runtime (`en_US.UTF-8`, US Central timezone `America/Chicago`, neutral hostname, auto-updates off).

We built it specifically for people running Claude from **mainland China** who are tired of losing accounts to platform risk control ("getting your account banned/flagged/locked out" — often called *"getting banned / lifted"* in Chinese user communities).

Although it was built around Claude Code, **the sandbox itself is model-agnostic**: Codex CLI, Gemini CLI, Aider, and other CLI-based AI tools can run inside the same fixed-IP, no-direct-egress environment (see Section 5).

> Let's be honest up front: **no tool can guarantee 100% protection against a ban.** Anthropic doesn't publish its risk-scoring rules. Your account history, payment card, billing region, and usage behavior all matter, and are outside any network sandbox's control. What this repo controls is **network and runtime consistency**: a fixed exit IP, zero fallback to your real home IP, no messy cross-border dropouts, and a clean US locale inside the container — so you stop giving the automated risk systems easy red flags for free.

---

## 1. Why this exists: how people get their Claude accounts flagged from China

Most bans we see people complain about aren't triggered by what they typed in a prompt. They're triggered by sloppy network and login hygiene:

1. **Your IP jumps all over the map.**
   Cheap VPNs and shared proxy pools love rotating or load-balancing nodes. One minute you hit Anthropic from Los Angeles, ten minutes later from Singapore, then another state. To a risk engine, that looks like a stolen account or shared credentials.

2. **Shared exit IPs mean guilt by association.**
   On a crowded public proxy node, hundreds of accounts share one exit IP. If a few of them run bulk signups, card fraud, or abusive automation, that IP gets marked as dirty and everyone behind it gets dragged along. A **dedicated static IP** (one you alone use and that never rotates) avoids this.

3. **The tunnel hiccups and your real home broadband IP leaks (the big one).**
   When a proxy client freezes, disconnects, or fails to cover a route, Claude Code's retry logic may fall back to your direct connection. Anthropic's servers suddenly see a mainland China residential IP hitting the API. Once that mismatch happens, earlier precautions don't help much.

4. **Plaintext upstream proxy ports get reset mid-stream across borders.**
   Many dedicated static ISP proxies give you a **plaintext HTTP / SOCKS5 port** (no TLS wrapper on the proxy socket itself). In real testing from mainland home broadband, small requests often work — so tests look fine — but sustained cross-border streams (large downloads or long streaming LLM responses) get hit by TCP resets. Constant disconnects and retries look abnormal and make Claude Code painful to use.

5. **US exit IP, but Chinese locale, Chinese timezone, and mismatched host fingerprint.**
   A Dallas IP paired with `zh-CN` locale and `Asia/Shanghai` container timezone is an unnecessary inconsistency. Cleaning up the container's locale and timezone costs nothing and makes the runtime look like a normal US desktop.

This sandbox is built around neutralizing those five specific risks.

---

## 2. How it protects you (plain-language overview)

There are **four layers of protection**, plus an optional encrypted underlay tunnel for transport:

- **Layer 1: The Claude container has no physical path to the internet.**
  `cc-claude` sits only on a Docker `internal: true` network. It has **no default gateway** in its routing table. Even if a process inside runs `unset HTTP_PROXY` and tries to dial out directly, packets simply have nowhere to go. Every startup explicitly tests that direct egress **fails**.
- **Layer 2: The gateway only talks to your one fixed upstream IP.**
  Outbound traffic goes through `cc-netgw` to the local proxy at `172.31.240.2:18080`. The gateway itself runs an `iptables` `OUTPUT` policy that drops everything to non-loopback destinations **except your `UPSTREAM_PROXY_IP:UPSTREAM_PROXY_PORT`**. Proxy credentials live only in the gateway (mounted as a Docker secret file), not in the business container's environment or image layers.
- **Layer 3: A watchdog on Windows outside Docker acts as a bouncer that never sleeps.**
  A Windows Scheduled Task (`ClaudeSandboxWatchdog`, running as `SYSTEM`) checks the link roughly every 10 seconds: Is the tunnel adapter up and carrying the route to the upstream IP? Does the exit-IP check return **exactly** `EXPECTED_EXIT_IP`? Does the health-check URL (`HEALTH_CHECK_URL`, default `https://api.anthropic.com/v1/models`) return `200`/`401`/`429`? To avoid false shutdowns when a third-party IP lookup site hiccups, a **different valid IP** triggers immediate quarantine, while **timeouts or non-IP responses** (e.g., an HTML rate-limit page) are retried every 3 seconds and only quarantine after 3 failed attempts in a row.
  If anything fails, the watchdog writes a persistent **`QUARANTINE.lock`** file and stops `cc-claude` within seconds. While the lock exists, even a manual `docker start cc-claude` gets stopped again within ~5 seconds. It **never auto-clears the lock** when the network comes back — you have to verify the link and run recovery. No flapping-link silent reconnects.
- **Layer 4: A clean US runtime profile inside the container — and nowhere else.**
  Inside `cc-claude` you get `LANG=en_US.UTF-8`, `LC_ALL=en_US.UTF-8`, timezone `America/Chicago` (12-hour AM/PM clock), hostname `desktop-us01`, non-root user `uid=10002`, read-only root filesystem, and `DISABLE_AUTOUPDATER=1` so the SHA-256-verified binary never silently replaces itself. **Your Windows host stays in Chinese with your normal clock if you want it that way.** Docs are written for humans and never mounted into the container.

### Why add an encrypted underlay tunnel?

If your ISP connection to the plaintext upstream proxy port gets reset mid-stream, route the connection to `UPSTREAM_PROXY_IP:PORT` through a **TUN-mode encrypted tunnel client** on Windows (set its adapter name as `UNDERLAY_ADAPTER_NAME` in `.env`):

```text
Windows host
  -> encrypted TUN tunnel (only transports the TCP stream to UPSTREAM_PROXY_IP:PORT)
  -> your upstream static dedicated proxy (HTTP CONNECT + Basic auth)
  -> api.anthropic.com (sees ONLY your fixed upstream IP, never the tunnel node's IP)
```

The tunnel is just a private transport pipe. Anthropic never sees the tunnel exit IP; it sees your fixed static IP every time. Both `Start-Sandbox.ps1` and the watchdog verify that the observed exit IP matches `EXPECTED_EXIT_IP` character-for-character.

---

## 3. Lazy-mode quick start: three double-click scripts

In the repository root you'll find three plain Windows batch files. You never have to touch a command line if you don't want to:

| Double-click this | When to use it | What it does for you |
| --- | --- | --- |
| **`OneClick-Setup.cmd`** | **Once, for initial installation** | Walks you through prompts for proxy IP, port, adapter and credentials → downloads the official Claude binary and verifies SHA-256 + byte size → builds both images and checks zero password leakage → installs the SYSTEM watchdog (one UAC prompt) → runs the first full network acceptance test |
| **`Start-Claude.cmd`** | **Every time you want to use Claude** | Starts Docker Desktop if it isn't running and waits for it → checks tunnel adapter → runs the full hard-gate acceptance tests (**never opens Claude if any check fails**) → opens a new console window directly into Claude Code |
| **`Stop-Claude.cmd`** | **When you're done for the day** | Stops both containers cleanly. Your `workspace/` files and Claude config volume stay intact |

### 3.1 What you need before running setup

1. **Windows 10 / 11 64-bit** with hardware virtualization enabled in BIOS (`Intel Virtualization Technology` / VT-x = `Enabled`, or AMD SVM — not VT-d). Save with F10 and do a normal warm reboot.
2. **Modern WSL 2** (supports `wsl --version`). In an **Administrator PowerShell** window:
   ```powershell
   wsl --update --web-download
   wsl --set-default-version 2
   ```
   Reboot once afterward if you upgraded the inbox WSL version.
3. **Docker Desktop** with the WSL2 backend installed. Start it once manually and wait until the whale icon is steady before running setup (after that, our scripts will start it automatically). You can install it on another drive, e.g.:
   ```powershell
   # Example with custom install/data paths (adjust as needed):
   # "Docker Desktop Installer.exe" install --quiet --installation-dir="D:\Apps\Docker" --wsl-default-data-root="D:\Apps\Docker\wsl" --backend=wsl-2
   ```
   Give Docker roughly 4 CPUs and 6 GB RAM.
4. A **dedicated static HTTP proxy** that supports `CONNECT` and `username:password` (Basic) auth. Have its **IP, port, username, and password** ready.
5. A **TUN-mode capable tunnel client** on Windows connected to a **US node** with **TUN mode ON** (if your direct link to the proxy port needs cross-border encryption; see section 1 and FAQ).

Download or clone this repository into a **short, plain ASCII path** (for example `D:\claude-sandbox`):

```powershell
git clone https://github.com/wwwycj/claude-code-fixed-ip-sandbox.git D:\claude-sandbox
```

### 3.2 First-time setup with `OneClick-Setup.cmd`

Double-click `OneClick-Setup.cmd`. Accept the single **UAC prompt** ("Yes") if it appears when registering the SYSTEM watchdog.

It prints your current network adapters (`Name`, `Status`, `InterfaceDescription`) and asks these questions:

| Prompt on screen | What it wants | Example answer |
| --- | --- | --- |
| `1. Upstream static proxy IPv4 address` | The dedicated proxy IP you bought | Your real proxy IPv4 (docs use `203.0.113.10` as a reserved example only) |
| `2. Upstream proxy port [default 48112]` | Proxy port | Your provider's port, or press Enter for `48112` |
| `3. Expected exit IP seen by websites [default ...]` | The exact exit IP sites should see | Press Enter to use the same IP (normal for dedicated static IPs) |
| `4. Underlay TUN adapter Name...` | Exact `Name` of your tunnel adapter from the printed table | Copy the `Name` column verbatim (non-ASCII adapter names work — saved to `.env` and read as UTF-8) |
| `5. docker.exe path [default ...]` | Full path to `docker.exe` | Usually guessed correctly — press Enter |
| `Proxy username` / `Proxy password (hidden while typing)` | Upstream proxy credentials | Password typing shows **no characters at all** — that is normal, type or paste and press Enter |

After that it runs unattended:
- Writes `.env` and `secrets\nm_auth.txt` locally and locks the credential file's NTFS permissions to **current user + SYSTEM** only. Both files are in `.gitignore` (along with `.env.bak*` backups).
- Starts Docker Desktop if needed.
- Downloads the official Linux binary from `https://downloads.claude.ai/claude-code-releases` and verifies its **SHA-256 and exact byte size** (computed with pure .NET `SHA256`, avoiding PowerShell 5.1 vs 7 module-path issues).
- Builds `cc-netgw:1.0` and `cc-claude:1.0` using BuildKit secret mounts, deletes temporary secret files in `finally`, and scans `docker history` and image env vars to confirm no password leaked.
- Installs/starts the SYSTEM watchdog and runs `Start-Sandbox.ps1` for full anonymous acceptance.

If `.env` and `secrets/nm_auth.txt` already exist, setup validates them and **skips the prompts without overwriting them**. Pass `-Reconfigure` to the underlying `.ps1` if you want to overwrite `.env` (it backs up the old one to `.env.bak_<timestamp>` first).

### 3.3 Daily use with `Start-Claude.cmd`

1. Connect your tunnel client (US node, TUN mode ON). You don't need to open Docker Desktop manually — the script does that for you.
2. Double-click `Start-Claude.cmd`.

What happens next:
- Waits for Docker (`[INFO] Docker daemon not ready. Launching Docker Desktop...` if it had to start it).
- Checks the tunnel adapter and runs `Start-Sandbox.ps1` (or `Recover-Sandbox.ps1` automatically if `QUARANTINE.lock` exists — recovery still verifies the link before clearing the lock).
- **On success:** prints `ANONYMOUS SANDBOX ACCEPTANCE PASSED`, opens a **new PowerShell window** with an interactive Claude Code session, and closes its own launcher window after 3 seconds.
- **On failure:** prints `BLOCKED - Claude was NOT started` with the reason and 3 things to check, then waits for a key press and exits with code `1`. **Claude is never launched on an unverified link.** Treat a block as the safety net doing its job, fix the network item it complains about, and double-click again.

Tip: right-click `Start-Claude.cmd` → Send to → Desktop (create shortcut) for a desktop icon.

If you only want the containers started without opening an interactive Claude window (useful for scripts or for passing an API key manually in section 4), run in PowerShell:

```powershell
.\Start-Claude.cmd -SkipEnter
```

### 3.4 Console messages cheat sheet

All scripts are written in **pure ASCII** so Windows' built-in PowerShell 5.1 never mis-parses file encodings. Here's what the common English lines mean:

| Console message | Plain meaning / what to do |
| --- | --- |
| `ANONYMOUS SANDBOX ACCEPTANCE PASSED` | All checks passed: fixed exit IP confirmed, direct egress blocked, API reachable. Safe to use. |
| `Setup script finished with exit code 0` | First-time setup completed successfully. |
| `Docker daemon did not become ready within 150 seconds` | Docker Desktop took too long to boot or WSL is unhealthy. Open Docker Desktop manually, check WSL (`wsl --update --web-download`), then retry. |
| `Underlay tunnel adapter '...' is not Up` | Tunnel is disconnected or the name in `.env` doesn't match `Get-NetAdapter`. Connect your tunnel with TUN on, or fix `UNDERLAY_ADAPTER_NAME`. |
| `ABORT: Underlay TUN adapter ... route ... is not via that adapter` | Route to upstream proxy IP goes over physical NIC instead of tunnel. Toggle tunnel disconnect/connect inside the client UI. |
| `QUARANTINE.lock present` | A previous link failure left a lock. `Start-Claude.cmd` will run recovery checks and only clear the lock if the link proves clean. |
| `Gateway local proxy did not confirm exact expected exit IP` | Gateway couldn't reach upstream proxy, credentials are wrong, or provider changed your exit IP. Check `secrets\nm_auth.txt` (`user:password`, one line). |
| `BLOCKED - Claude was NOT started` | Safety gate stopped startup. Read `Reason:`, fix it, and run again. |
| `curl: (7) Failed to connect to 1.1.1.1` followed by `PASSED` | Expected result of our negative test — direct non-proxy traffic **is supposed to fail**. |

---

## 4. Logging into Claude (do this only after network tests pass)

The sandbox ships with **no credentials** (`identityInjected = false`). You can open `claude` and look at the UI anonymously, but model calls need your own paid account.

**Rule #1: pass all network checks before logging in.** Never let your account make an authenticated call over a direct home IP first and only then turn on protection.

Choose **one** auth method at a time — Anthropic's precedence order is `ANTHROPIC_AUTH_TOKEN` > `ANTHROPIC_API_KEY` > `apiKeyHelper` > subscription OAuth, so leftover variables can route you to the wrong billing channel or account.

### Option A — Console API key (`ANTHROPIC_API_KEY`, pay-as-you-go)

Injects the key into **one process only**, without writing it into any file, container env config, or image layer:

```powershell
# Set docker to your full docker.exe path or "docker" if on PATH
$docker = "C:\Program Files\Docker\Docker\resources\bin\docker.exe"
$k = Read-Host "Paste ANTHROPIC_API_KEY (input hidden)" -AsSecureString
$plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($k))
& $docker exec -it -e ANTHROPIC_API_KEY=$plain -e ANTHROPIC_AUTH_TOKEN= -u 10002:10002 -w /workspace cc-claude /usr/local/bin/claude
$plain = $null
```

When the process exits, the key is gone from that session. If you want to save this snippet as a launcher `.ps1`, keep it **outside** the repository folder.

### Option B — Subscription OAuth (`claude auth login` / `/login`)

Run `claude` inside the sandbox (via `Start-Claude.cmd` or `Enter-Claude.ps1`) and run `/login` (or `claude auth login` directly). Credentials are stored on the persistent named volume `cc-claude-config` (`/home/claude/.claude/.credentials.json`, mode `0600`) and survive container recreation.

**Watch out for the browser leak during OAuth — this is where people break their own setup:**
Claude prints a login URL for you to open on Windows. Your normal Chinese browser will likely:
- connect **directly from your home broadband IP** (because our scripts keep Windows system proxy `ProxyEnable = 0`), and
- send `Accept-Language: zh-CN` and report your local China timezone (`UTC+8`).

That contradicts the US fixed-IP story inside the container. Use a **dedicated, clean browser profile** just for Claude OAuth:

1. **Language**: `en-US` for UI and `Accept-Language`.
2. **Timezone**: matching your upstream IP's location (default container timezone is `America/Chicago`, US Central).
3. **WebRTC**: disabled or restricted so it can't leak your host/public IP outside the proxy.
4. **Proxy**: forced through **the same upstream fixed IP**. Recommended: the extension-free local auth relay via `-UseLocalRelay` (see below and Section 12.2 — no password prompt, no proxy extension, password never on the command line). Without it, Chrome connects directly to `http://<UPSTREAM_PROXY_IP>:<UPSTREAM_PROXY_PORT>` and prompts for proxy credentials (avoid putting passwords on command-line arguments where local process listings can read them).

> **Shortcut:** instead of setting all this up by hand, double-click `Open-Login-Browser.cmd` in the repo root. It opens Chrome with a separate clean profile folder (outside the repo), forces your upstream fixed proxy IP (no password on the command line — Chrome asks for it in a prompt), passes `--lang=en-US`, and blocks non-proxied WebRTC UDP. See **Section 12.2** for details and how to handle the browser timezone.

Before opening the OAuth URL in that profile, visit `https://api.ipify.org` in it and confirm it shows **exactly** `EXPECTED_EXIT_IP`. Complete the OAuth approval there, paste the code back into `claude`, and check `claude auth status` inside the container.

Compliance note: per Anthropic's official terms, subscription OAuth tokens are meant for official Claude Code / Claude.ai usage. Verify current plan details and pricing on Anthropic's official pages.

### Full walkthrough: clean sign-up → iOS Pro IAP → sandbox OAuth → phone Remote Control

If you are starting from zero (no Claude account yet) or need the exact tested sequence for iOS in-app purchase and mobile control:

- **Walkthrough guide**: [docs/Registration-Pro-Remote.md](docs/Registration-Pro-Remote.md) · [简体中文](docs/Registration-Pro-Remote.zh-CN.md)
- Covers 5 stages:
  1. Clean Chrome via `-UseLocalRelay` loopback auth relay (zero extensions, no password popup), verified on Claude's official `https://claude.ai/cdn-cgi/trace` (`ip` and `loc=US`);
  2. Registering a new Claude account from scratch inside that clean Chrome (magic link ~10-min expiry, `g.co/sc` security code, Free plan, turning off `Help improve our AI models`, disabling Chrome sync to block extension pollution);
  3. Buying **Pro Monthly** via US Apple ID in-app purchase in the official iPhone Claude App (bypasses web Stripe card declines; includes phone `loc=US` check and Annual-billing warning);
  4. Sandbox subscription OAuth via `claude auth login --claudeai` and verifying `auth status` (`subscriptionType: "pro"`);
  5. Running `claude remote-control` in the container and controlling it from the iPhone Claude App's `Code` tab (including boundaries, Chinese prompts, and a do/don't cheat sheet).

---

## 5. Running other AI CLIs: Codex, Gemini CLI, Aider, etc.

Although the image name and scripts mention Claude, **the enclosure itself does not care which model provider you use**. The isolation lives at the Docker network and gateway level: no default gateway in the business network, gateway `iptables` locked to a single upstream IP:port, and a Windows watchdog monitoring the link. Any tool that respects standard HTTP proxy settings can live inside it.

Four ground rules before running another tool:

1. **Use the HTTP proxy variables, not SOCKS5.** Inside `cc-claude`, `HTTP_PROXY` and `HTTPS_PROXY` already point to `http://172.31.240.2:18080`. Most AI CLIs (Node, Python, Rust) honor these. **Do not add `ALL_PROXY=socks5://...`** — the gateway serves HTTP proxying, not a SOCKS5 server.
2. **Pass network checks before entering API keys.** Never paste OpenAI, Gemini, or other API keys into a container whose link has not passed the startup acceptance tests.
3. **Customizing `HEALTH_CHECK_URL` is optional.** By default the startup script and watchdog probe `https://api.anthropic.com/v1/models` and treat `200`, `401`, or `429` as healthy (an unauthenticated `401` simply proves your fixed-IP route reaches the server). If you never use Claude and only run Codex or Gemini, the default probe works fine as a link-health canary. To probe your own provider instead, add `HEALTH_CHECK_URL=<url>` to `.env` — just pick a URL that returns `200`, `401`, or `429` without credentials, since those are the accepted codes in the scripts.
4. **Run inside `cc-claude` to stay covered by the watchdog.** When quarantining, the watchdog stops the container named `cc-claude`. Option 1 below keeps that automatic process-stop protection; Option 2 relies on network-level isolation only.

### Option 1 (recommended): run the other CLI inside the existing `cc-claude` container

The image comes with `bash`, `git`, `curl`, and `python3`. It does **not** include Node.js/npm by default, and its root filesystem is **read-only** — you cannot `apt install` into system directories at runtime (only `/workspace`, the Claude config volume, and `/tmp` are writable).

- **Single-file Linux binaries (easiest):** download the **Linux x86_64** build of your tool on Windows (not a `.exe`) and drop it into `workspace/` (verified executable). With the sandbox running via `Start-Claude.cmd`, run:

```powershell
$docker = "docker"  # full docker.exe path if not on PATH
& $docker exec -it -u 10002:10002 -w /workspace cc-claude ./my-ai-cli
```

  It inherits the US locale, timezone, and proxy variables, and stops together with `cc-claude` if the watchdog pulls the plug.

- **Tools needing Node.js / npm:** download the official **Linux x64** Node.js tarball on Windows, extract it, and place its `bin/`, `lib/`, `include/`, `share/` contents into `workspace/node/`. Then inside `cc-claude` point `PATH` and npm's global prefix to writable workspace paths (no system write needed):

```powershell
$docker = "docker"
& $docker exec -it -u 10002:10002 -w /workspace cc-claude /workspace/node/bin/node --version
# Inside the interactive container shell:
# export PATH=/workspace/node/bin:/workspace/.npm-global/bin:$PATH
# npm config set prefix /workspace/.npm-global
# npm install -g <your-ai-package>
```

### Option 2: run a separate sibling container attached to the same internal network

We verified that the business internal network's full Docker name is `claude-sandbox_cc_internal` (it exists as soon as the sandbox has been brought up once, e.g. via `Start-Claude.cmd -SkipEnter`):

```powershell
$docker = "docker"
& $docker run -it --rm --name other-ai-box --network claude-sandbox_cc_internal `
  -e HTTP_PROXY=http://172.31.240.2:18080 -e HTTPS_PROXY=http://172.31.240.2:18080 `
  -e http_proxy=http://172.31.240.2:18080 -e https_proxy=http://172.31.240.2:18080 `
  -e NO_PROXY="" -e no_proxy="" `
  -e LANG=en_US.UTF-8 -e LC_ALL=en_US.UTF-8 -e TZ=America/Chicago `
  --read-only --tmpfs /tmp:rw,size=256m --cap-drop ALL `
  <your-image> bash
```

Three honest caveats with Option 2:

- Because `claude-sandbox_cc_internal` is an `internal: true` network (no default gateway) and traffic goes through the gateway proxy whose own firewall only allows the upstream IP:port, **direct internet egress stays blocked** as long as you keep the proxy env intact and do not alter container networking.
- **The Windows watchdog only manages `cc-claude` by name.** On quarantine it stops `cc-claude` and writes `QUARANTINE.lock`, but it will **not automatically `docker stop` `other-ai-box`**. Network-level blocking still applies, yet you lose the automatic process-stop layer. Use Option 1 if you want that too.
- `--rm` deletes the container and its internal filesystem on exit. Mount a folder under `workspace/` with `-v` if you need persistent files, and avoid leaving credentials inside ephemeral containers.

---

## 6. Quarantine, recovery, reboots, and self-tests

### 6.1 `QUARANTINE.lock` exists — don't panic, don't blindly delete it

1. Open the newest `logs\watchdog-YYYYMMDD.log` and read the last few lines to see the reason:
   - `Underlay lost` → tunnel adapter down or route bypassed tunnel.
   - `Exit IP mismatch` → exit IP changed (note: non-IP/timeout responses only quarantine after 3 retries).
   - `Upstream/proxy unreachable` → two consecutive health-URL checks failed.
2. Fix the link: in your tunnel client UI, click **Disconnect**, wait a few seconds, click **Connect** (US node, TUN on).
3. **Double-click `Start-Claude.cmd` again** (or run `Recover-Sandbox.ps1`). It will:
   - verify tunnel adapter is `Up` and route to `UPSTREAM_PROXY_IP` goes through it;
   - bring up the gateway and confirm its proxy exit IP equals `EXPECTED_EXIT_IP`;
   - only then delete `QUARANTINE.lock` and run full `Start-Sandbox.ps1` acceptance.
   If the link is still dirty, it refuses to delete the lock.

### 6.2 After a Windows reboot

- Containers have `restart: "no"` — they stay stopped after reboot.
- The watchdog Scheduled Task starts at boot (`AtStartup`). It idles quietly if no lock and no running `cc-claude`; if a lock exists, it keeps `cc-claude` stopped.
- After reboot: connect your tunnel client → **double-click `Start-Claude.cmd`** (it launches Docker Desktop if needed and runs full acceptance).

### 6.3 Optional self-tests (best done before injecting any account credentials)

1. **Lock enforcement**: create an empty `QUARANTINE.lock` in the repo root and run `docker start cc-claude`. Watchdog stops it within ~5 seconds. Recover by double-clicking `Start-Claude.cmd`.
2. **Tunnel drop**: click Disconnect in your tunnel client. Within roughly 10–20 seconds `cc-claude` is stopped and locked. Reconnect and run `Start-Claude.cmd`.
3. **Gateway restart transient** (never do this while an authenticated session is doing important work): run `docker restart cc-netgw`. If probes keep failing past the watchdog retry window during the restart, it quarantines `cc-claude`. Do not casually restart the gateway mid-task.

---

## 7. Manual step-by-step (if you prefer running commands yourself)

The `.cmd` wrappers simply call the `.ps1` scripts below — the hard gates are identical. Run these from an interactive PowerShell window in the repository root (`powershell` = built-in Windows PowerShell 5.1 at `C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe`).

### Step 1 — Configure `.env`

```powershell
$Root = (Get-Location).Path
Copy-Item .env.example .env
notepad .env
```

Example (replace `203.0.113.10`, which is a reserved RFC 5737 documentation IP, with your real values):

```ini
UPSTREAM_PROXY_IP=203.0.113.10
UPSTREAM_PROXY_PORT=48112
EXPECTED_EXIT_IP=203.0.113.10
UNDERLAY_ADAPTER_NAME=YourTunnelName
DOCKER_EXE=C:/Program Files/Docker/Docker/resources/bin/docker.exe
```

- `UPSTREAM_PROXY_IP`: fixed upstream proxy IPv4 (used by gateway iptables and the Python proxy relay).
- `UPSTREAM_PROXY_PORT`: upstream port (default `48112`).
- `EXPECTED_EXIT_IP`: exit IP websites should see; normally equals `UPSTREAM_PROXY_IP`, unless your provider explicitly uses separate ingress/egress IPs.
- `UNDERLAY_ADAPTER_NAME`: exact Windows adapter `Name` from `Get-NetAdapter` (non-ASCII names work in `.env` because `Common.ps1` reads UTF-8 explicitly). For a direct physical link without tunnel, use your NIC name (`以太网` or `Ethernet` — route ownership is checked, link encryption is not).
- `HEALTH_CHECK_URL` (optional, defaults to `https://api.anthropic.com/v1/models`): endpoint used by startup checks and watchdog to verify the proxy link (expects `200`/`401`/`429`). Non-Claude users can leave the default as a link canary.
- `DOCKER_EXE`: full path to `docker.exe`, or `docker` if on PATH.

### Step 2 — Store proxy credentials with restricted NTFS ACLs

```powershell
[System.IO.File]::WriteAllText("$Root\secrets\nm_auth.txt", "your_username:your_password", (New-Object System.Text.UTF8Encoding($false)))
icacls "$Root\secrets\nm_auth.txt" /inheritance:r
icacls "$Root\secrets\nm_auth.txt" /grant:r "${env:USERNAME}:F" "SYSTEM:F"
```

> Small but important: keep the braces in `${env:USERNAME}`. Without them, PowerShell treats `:F` as part of the variable name, looks up a non-existent variable, expands to an empty string, and locks you out of your own credential file.

Verify with `git status --ignored` that `.env` and `secrets/nm_auth.txt` appear under ignored files.

### Step 3 — Connect the tunnel and verify routing

1. Connect tunnel client to a US node with **TUN mode ON**.
2. Keep Windows user HTTP system proxy **OFF** (`ProxyEnable = 0`). Our startup scripts set this automatically every run because some tunnel clients flip it on.

```powershell
Get-Content .env | ForEach-Object { if ($_ -match '^([^=]+)=(.*)$') { Set-Item -Path "Env:$($matches[1])" -Value $matches[2] } }
Get-NetAdapter -Name $env:UNDERLAY_ADAPTER_NAME
Find-NetRoute -RemoteIPAddress $env:UPSTREAM_PROXY_IP | Where-Object { $_.PSObject.Properties['NextHop'] } | Select-Object -First 1 InterfaceAlias, NextHop
```

Require `Status = Up` and `InterfaceAlias` equal to `UNDERLAY_ADAPTER_NAME`.

> **Known TUN gotcha:** if you restart a tunnel adapter using `Disable-NetAdapter` / `Enable-NetAdapter`, some clients keep showing "Connected" in their GUI while losing the underlying default route (e.g., `198.18.0.x`). Don't keep toggling the NIC — use **Disconnect / Connect inside the tunnel client's own UI** to restore routes.

### Step 4 — Download the official Claude Code binary and verify SHA-256

We don't pull third-party prepackaged Claude images. We fetch the native `linux-x64` binary directly from `https://downloads.claude.ai/claude-code-releases` and verify SHA-256 and exact size against the official `manifest.json` (using pure .NET hashing):

```powershell
# Method A: host can reach downloads.claude.ai (via underlay TUN)
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Fetch-ClaudeBinary.ps1"

# Method B: download through your upstream HTTP proxy (credential prompt, no password on command line)
$cred = Get-Credential
$ip = ((Get-Content .env | Where-Object { $_ -like 'UPSTREAM_PROXY_IP=*' }) -replace 'UPSTREAM_PROXY_IP=','')
$port = ((Get-Content .env | Where-Object { $_ -like 'UPSTREAM_PROXY_PORT=*' }) -replace 'UPSTREAM_PROXY_PORT=','')
& ".\scripts\Fetch-ClaudeBinary.ps1" -ProxyUrl "http://$ip`:$port" -ProxyCredential $cred
```

Creates `build\claude-linux-x64` (~326 MB, git-ignored), `VERSION`, and `manifest.json`. Run with `-VerifyOnly` to re-check an existing binary without downloading.

### Step 5 — Build the two Docker images

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Build-Sandbox.ps1"
```

The script:
- Normalizes `gateway_entry.sh` to LF line endings.
- Writes a temporary `build\proxy.env` mounted only via BuildKit `--secret id=proxy_env` for `apt-get`, deletes it in `finally`, and scans `docker history --no-trunc` and image `Config.Env` to prove the password is absent.
- Runs `claude --version` and `id` in an `--network none` container to confirm `uid=10002(claude)` works, saving `logs\build-verification.json`.

> If `apt-get` times out during build, keep the tunnel connected and re-run `Build-Sandbox.ps1`. Layers already built are cached, and the Dockerfile sets 5 retries and conservative network limits.

### Step 6 — Install the external watchdog (Administrator PowerShell, once)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Install-Watchdog.ps1"
```

Registers `ClaudeSandboxWatchdog` as `SYSTEM` (`AtStartup`) using built-in `C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe` so it doesn't depend on third-party runtimes.

### Step 7 — Start the sandbox and run full anonymous acceptance

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Start-Sandbox.ps1"
```

Checks:
1. Refuses if `QUARANTINE.lock` exists, or if tunnel adapter isn't `Up` / route to upstream IP bypasses it.
2. Starts only `cc-netgw`, polls `api.ipify.org` through the gateway proxy (up to 15 × 2s) and requires exact `EXPECTED_EXIT_IP`. Otherwise stops gateway and throws without touching `cc-claude`.
3. Starts `cc-claude` and verifies: direct egress without proxy **fails** (`1.1.1.1`); proxy exit IP matches; the configured `HEALTH_CHECK_URL` (default `https://api.anthropic.com/v1/models`) returns `200`/`401`/`429` (`401` simply means network reached the endpoint before auth); not privileged, non-host network, exactly 1 network (`cc_internal`), read-only rootfs, no `docker.sock` mount, no upstream port or `Proxy-Authorization` in business env; `LANG`/`LC_ALL` = `en_US.UTF-8` and `/etc/timezone` = `America/Chicago`.

Results are written to `logs\acceptance-latest.json`. Any failure stops `cc-claude` and writes `QUARANTINE.lock`.

### Step 8 — Enter Claude Code and daily stop/start

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Enter-Claude.ps1"

# Stop both containers (keeps workspace and config volume):
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Stop-Sandbox.ps1"
```

Run `Enter-Claude.ps1` from a real terminal (`docker exec -it`). Inside:
- Working directory `/workspace` maps to `<RepoRoot>\workspace\` on Windows. Put your project code there.
- `/home/claude/.claude` lives on named volume `cc-claude-config` and survives container recreation.
- Auto-updates are disabled (`DISABLE_AUTOUPDATER=1`) so your hash-verified binary stays fixed. To upgrade, re-run `Fetch-ClaudeBinary.ps1` and `Build-Sandbox.ps1` manually.

---

## 8. Manual verification commands (trust, but check)

```powershell
# Set to your docker.exe path, or "docker" if on PATH
$docker = "C:\Program Files\Docker\Docker\resources\bin\docker.exe"

# 1. Business exit IP (must equal your fixed dedicated IP):
& $docker exec cc-claude curl -sS https://api.ipify.org

# 2. Business routing table (no default gateway 00000000):
& $docker exec cc-claude cat /proc/net/route

# 3. Direct egress without proxy must fail:
& $docker exec cc-claude sh -c 'env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy curl -v --max-time 5 http://1.1.1.1'

# 4. Gateway outbound firewall rules (only upstream IP:port allowed off-box):
& $docker exec cc-netgw iptables -S OUTPUT

# 5. Gateway proxy process runs as uid 10001 (not root):
& $docker top cc-netgw

# 6. US locale, timezone and hostname:
& $docker exec cc-claude sh -c 'hostname; locale; date; ls -l /etc/localtime'

# 7. Business env has no upstream credentials or real upstream port:
& $docker exec cc-claude env
```

---

## 9. FAQ and comparison with off-the-shelf sandboxes

### Quick FAQ

- **Can I skip the encrypted TUN tunnel and use my physical NIC?** Yes, if your direct cross-border link to the upstream proxy port is stable and doesn't suffer resets. Set `UNDERLAY_ADAPTER_NAME` to your physical adapter name (`以太网` or `Ethernet`). The scripts check route ownership — with a physical NIC they cannot verify transport encryption.
- **Why does `ProxyEnable` get set to 0?** So host system proxy settings don't reroute host traffic in ways that change route ownership for `UPSTREAM_PROXY_IP`. Container traffic already uses `HTTP_PROXY=http://172.31.240.2:18080` internally.
- **Why not put Chinese messages inside the `.ps1` files?** Windows PowerShell 5.1 mis-decodes BOM-less UTF-8 scripts containing non-ASCII characters, causing garbled output or syntax errors. Keep `.ps1` pure ASCII; localized values like Chinese adapter names belong in `.env` (read explicitly as UTF-8).
- **Why set proxy idle timeout to 3600s?** Borrowed from Squid's long `read_timeout` practice: 1-hour idle timeout prevents the socket from dying during long model thinking pauses or quiet tool runs.

### Why not just use existing sandbox solutions?

We reviewed three mainstream options before building this, and none met all three needs (single fixed static upstream IP + fail-closed isolation + zero pre-injected host identity):

- **Official `claude-code` devcontainer `init-firewall.sh`** ([anthropics/claude-code](https://github.com/anthropics/claude-code)): runs `iptables` + `ipset` inside the **same container** with `NET_ADMIN`/`NET_RAW`, whitelists resolved destination IPs, allows UDP 53 DNS and host subnet, and connects **directly to those IPs**. It does not force an upstream Basic-auth HTTP proxy and would exit via your WSL/NAT or tunnel node IP rather than a dedicated fixed proxy IP. Also, the workload container itself holds firewall capabilities. Here, `cc-claude` has zero capabilities and no default gateway, while a separate gateway holds all firewall authority.
- **Official `sandbox-runtime` (`srt-proxy`)** ([anthropics/sandbox-runtime](https://github.com/anthropics/sandbox-runtime)): strong local sandbox, but its parent-proxy token file model supports `Bearer` tokens, not `Basic` username:password ISP proxy auth, and its proxy model leans on TLS interception (`--ca-fd`) plus Node >= 22.12 / Bun >= 1.4.4. We forward HTTPS via plain `CONNECT` without decrypting TLS and inject Basic auth at the gateway.
- **Community Squid two-container setups** (e.g. [MyKEms/claude-code-sandbox](https://github.com/MyKEms/claude-code-sandbox)): similar sidecar idea (validates the two-container architecture), but Squid dials destination IPs directly unless `cache_peer` is configured, the gateway container itself has no `iptables` lock to one upstream `IP:port`, and some setups bind-mount host SSH keys or `~/.claude` and pass `ANTHROPIC_API_KEY` into the container. Here we add a gateway-wide iptables lock to one upstream endpoint, a Windows external watchdog with persistent quarantine locks, and empty default identity.

### Troubleshooting table

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `Docker daemon is not reachable` | Docker Desktop stopped, WSL booting, or wrong `DOCKER_EXE` | Let `Start-Claude.cmd` auto-start it, or start Docker Desktop manually; run `wsl --update --web-download` if WSL asks for update; check `.env` `DOCKER_EXE` |
| `Underlay TUN adapter ... route ... not via that adapter` | Tunnel disconnected, TUN off, or Windows route picked physical NIC | Connect US node with TUN on; check `Find-NetRoute -RemoteIPAddress <UPSTREAM_IP>` and align `UNDERLAY_ADAPTER_NAME` |
| Adapter shows connected in GUI, route missing | NIC disabled/re-enabled externally | Disconnect/reconnect from inside tunnel client UI, then run `Recover-Sandbox.ps1` or `Start-Claude.cmd` |
| `Gateway local proxy did not confirm exact expected exit IP` | Bad auth file, proxy down, or wrong exit IP | Verify `secrets\nm_auth.txt` is one line `user:password`; test `curl.exe -x http://user:pass@IP:PORT https://api.ipify.org` on host while tunnel is connected |
| `apt-get` timeout in `Build-Sandbox.ps1` | Cross-border congestion on large downloads | Keep tunnel connected and re-run `Build-Sandbox.ps1` (cached layers are reused) |
| OAuth page opens in Chinese / from home IP | Used default host browser directly | Use the dedicated clean `en-US` browser profile routed through your upstream fixed IP (Section 4, Option B) |

---

## 10. Repository layout

```text
.
├── OneClick-Setup.cmd           # Double-click 1: initial setup wizard entry (scripts/OneClick-Setup.ps1)
├── Start-Claude.cmd             # Double-click 2: verified one-click start & enter Claude (scripts/OneClick-Start.ps1)
├── Stop-Claude.cmd              # Double-click 3: stop both containers
├── Backup-Sandbox.cmd           # Bonus: create AES-256 encrypted config + login-state backup (Section 12.1)
├── Restore-Sandbox.cmd          # Bonus: restore encrypted backup (supports dragging a .7z onto it) (Section 12.1)
├── Open-Login-Browser.cmd       # Bonus: open clean Chrome window for OAuth login only (Section 12.2)
├── Doctor.cmd                   # Bonus: generate auto-redacted diagnostic report (Section 12.3)
├── LICENSE                      # MIT open-source license
├── .env.example                 # Config template (copy to .env; never commit real .env)
├── .gitattributes               # LF for *.sh/*.py, CRLF for *.ps1/*.cmd
├── .gitignore                   # Ignores .env, .env.bak*, credentials, backups/, private-backup*, locks, logs, workspace
├── compose.yaml                 # Two-container topology, internal network, cap drops, US locale/TZ env
├── backups/                     # Created at runtime for encrypted backups (git-ignored, not in repo)
├── docs/
│   ├── Registration-Pro-Remote.md       # End-to-end guide: clean sign-up → iOS Pro IAP → OAuth → Remote Control
│   └── Registration-Pro-Remote.zh-CN.md # 全流程中文手册
├── build/
│   ├── Dockerfile.claude        # Business image: Debian slim + en_US.UTF-8 + America/Chicago + binary
│   ├── Dockerfile.gateway       # Gateway image: Python 3 + iptables + curl + CA certs
│   ├── gateway_entry.sh         # Configures iptables allow rule to upstream IP:port from env
│   ├── gateway_proxy.py         # Non-root (uid 10001) HTTP CONNECT relay with Basic upstream auth
│   └── settings.json            # Seed settings disabling auto-updater
├── scripts/
│   ├── Common.ps1               # UTF-8 .env reader + Ensure-DockerRunning + 7-Zip locator
│   ├── OneClick-Setup.ps1       # Initial setup logic (never overwrites .env/creds unless -Reconfigure, backs up first)
│   ├── OneClick-Start.ps1       # Fail-closed launcher (-SkipEnter starts sandbox without interactive window)
│   ├── Fetch-ClaudeBinary.ps1   # Downloads official binary + manifest, pure .NET SHA-256/size check
│   ├── Build-Sandbox.ps1        # Image build via BuildKit secrets + zero password leak checks
│   ├── Start-Sandbox.ps1        # Core hard-gate acceptance startup (all launchers delegate here)
│   ├── Stop-Sandbox.ps1         # Clean stop of both containers
│   ├── Enter-Claude.ps1         # Interactive claude session via docker exec -it
│   ├── Watchdog.ps1             # External watchdog loop (TUN route, exit IP anti-flap check, health URL)
│   ├── Install-Watchdog.ps1     # Registers SYSTEM Scheduled Task with built-in powershell.exe
│   ├── Recover-Sandbox.ps1      # Verifies link + gateway exit IP before clearing lock and re-accepting
│   ├── Backup-Sandbox.ps1       # Exports config volume + 7-Zip AES-256 archive with encrypted file names
│   ├── Restore-Sandbox.ps1      # Decrypts + saves pre-restore copies + restores volume + runs acceptance
│   ├── Start-CleanLoginBrowser.ps1 # Isolated profile + forced proxy + WebRTC limits login browser (-UseLocalRelay supported)
│   ├── Start-LocalProxyRelay.ps1  # Loopback auth relay: injects upstream auth, no 407 popup, no proxy extension
│   └── Doctor.ps1               # Read-only status collector with multi-layer redaction
└── secrets/
    └── nm_auth.example.txt      # Single-line username:password format example
```

---

## 11. Honest limits and everyday hygiene

**What this setup genuinely protects:**
- Outbound IP path of Claude Code inside the container (fixed dedicated IP only; no fallback to home broadband when tunnel drops).
- Upstream proxy password confidentiality from the business container, environment variables, and image layers.
- Host filesystem safety: read-only container rootfs, non-root user, `cap_drop: [ALL]`, `no-new-privileges`, writable access only to `workspace/` and its own `claude` config volume.
- Fail-closed stopping and persistent lock enforcement on link/IP anomalies.

**What it does not automatically protect (your job):**
- Host browser fingerprints during OAuth login (unless you use the clean browser steps above or `Open-Login-Browser.cmd` in Section 12.2).
- Network behavior of other apps on your Windows host (the sandbox only governs containers).
- Deliberate weakening by you: mounting host drives or SSH keys into `compose.yaml`, setting `privileged: true`, or deleting `QUARANTINE.lock` by hand without fixing the network.
- **Account-level risk**: grey-market purchased accounts, suspicious payment methods, or abusive request patterns can still get accounts banned regardless of network quality. Use legitimate accounts, follow Anthropic's Terms of Service and applicable regional laws.

**Everyday habits that matter:**
- Never commit or share `.env` or `secrets\nm_auth.txt` (`.gitignore` blocks them and `.env.bak*` backups, but still check `git status` before pushing to a fork).
- Mask proxy passwords, your dedicated proxy IP, and tunnel subscription details in screenshots when asking for help.
- Avoid "free IP change" perks from your proxy provider unless you really mean it. A new IP is a new identity — if you do change it, update `UPSTREAM_PROXY_IP` and `EXPECTED_EXIT_IP` in `.env` (and align `TZ` with the new IP's region), then run `Start-Claude.cmd` (Compose automatically recreates the gateway with the new environment and runs acceptance; no image rebuild or binary re-download needed).

---

## 12. Bonus tools: encrypted backup & restore, clean login browser, anonymized Doctor report

The three main `.cmd` files (`OneClick-Setup`, `Start-Claude`, `Stop-Claude`) cover daily use. These four extra `.cmd` files are here for the things you'll eventually run into: moving to a new PC, logging in cleanly, or asking someone for help. All four can simply be double-clicked.

| Double-click this | What it does | Typical moment to use it |
| --- | --- | --- |
| `Backup-Sandbox.cmd` | Packs config + Claude login state into an encrypted archive | Before switching PCs or reinstalling Windows |
| `Restore-Sandbox.cmd` | Restores that encrypted archive onto a PC | Setting up a second PC with your existing login |
| `Open-Login-Browser.cmd` | Opens a clean, isolated Chrome window for OAuth | Authorizing Claude login without your Chinese browser |
| `Doctor.cmd` | Builds a system report with automatic redaction | Asking a friend or an AI for troubleshooting help |

### 12.1 Encrypted backup & restore between PCs

#### What's inside the archive — and what's NOT

Be clear on the scope so you don't assume everything got packed:

- **Three things ARE included:**
  1. `.env` (upstream IP, port, adapter name, Docker path, etc.);
  2. `secrets\nm_auth.txt` (proxy username and password);
  3. The Docker config volume `cc-claude-config` — most importantly **Claude's login token (`.credentials.json`)** and settings, so your second PC doesn't have to go through OAuth again.
- **Your `workspace\` folder is NOT included.** Any project code or files you put in `workspace\` stay behind. If you want them on another PC, copy the `workspace\` folder yourself with a USB drive or external disk.

#### Security details (and password reality check)

- The archive uses **AES-256 encryption with encrypted file names** (`-mhe=on`). Anyone who gets hold of the `.7z` without the password can't read the contents — they can't even list the file names inside it.
- Password must be at least **8 characters**. When typing it in the black console window, **nothing shows on screen** (no dots, no asterisks) — that is normal. Type it (or paste and press Enter), then type it a second time to confirm.
- **Lose the password and nobody can open it.** There is no recovery backdoor in AES-256. Don't use `12345678`; pick a passphrase you'll remember. Also never send the `.7z` archive and its password in the same chat message or store them together in a public cloud folder.

#### Making a backup

1. Optional but tidy: double-click `Stop-Claude.cmd` first (the backup works either way — it reads the volume via a temporary offline read-only container — but a stopped state is cleanest).
2. Double-click `Backup-Sandbox.cmd` and enter your password twice.
3. The `.7z` file appears in `backups\` inside the repo folder, named like `sandbox-backup-20261228-153000.7z`.
   - That `backups\` folder is in `.gitignore`, so git won't upload it.
   - Still: **never upload this `.7z` to GitHub, forums, or public group chats.** It holds everything needed to log into your Claude account, protected only by your password.

> Tip: if you also want the ~326 MB Claude binary packed so the second PC doesn't have to download it, run from PowerShell:
> `powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Backup-Sandbox.ps1" -IncludeBinary`

#### Restoring a backup (order matters — read this before clicking)

> **Hard rule: NEVER run the same Claude account on two PCs at the same time.**
> Two machines hitting Anthropic concurrently from different network paths (even if both are US IPs) and refreshing tokens against each other is a classic risk-control trigger.
> **Safe move sequence:** make backup on PC A → double-click `Stop-Claude.cmd` on PC A and stop using it there → copy the `.7z` to PC B → restore and start on PC B → from then on, run Claude only on PC B.

**If PC B is a brand-new computer, do it in this exact order:**

1. On PC B, install **Docker Desktop** and **7-Zip** (official site: `https://www.7-zip.org/`), and get this repo onto it (e.g., `D:\claude-sandbox`).
2. Run **`OneClick-Setup.cmd` once on PC B** first.
   - *Why run setup if I'm about to overwrite the config with my backup?*
   - Because the restore script moves **config and login data**, not Docker images. Setup builds the two required images (`cc-claude:1.0` and `cc-netgw:1.0`) and registers the watchdog. `compose.yaml` uses fixed image names with `pull_policy: never` and no build section, so `Start-Sandbox.ps1` expects those images to already exist. Setup injects **no Claude account identity** — it only builds and verifies an anonymous sandbox. Once it finishes, double-click `Stop-Claude.cmd` to stop it.
3. Connect your tunnel client on PC B (**US node, TUN mode ON**). Then run `Restore-Sandbox.cmd` in one of two ways:
   - **Easiest:** drag the `.7z` file and drop it directly onto `Restore-Sandbox.cmd`.
   - **Or:** put the `.7z` inside PC B's `backups\` folder, double-click `Restore-Sandbox.cmd`, and pick its number from the list (press Enter for the default #1).
4. It warns that `.env`, the credential file, and the config volume will be overwritten. Type **`YES`** to proceed, then type the archive password (input hidden).
5. Here is what it does automatically:
   - Saves PC B's current `.env` and `nm_auth.txt` into a `private-backup-before-restore-<timestamp>\` folder first (a safety net, also git-ignored).
   - **Heads up:** the Docker volume `cc-claude-config` is cleared and replaced with the backup's contents. If PC B already had a different Claude login in that volume, it gets replaced by the backed-up login.
   - Re-applies NTFS ACL on `nm_auth.txt` (`${env:USERNAME}:F` + `SYSTEM:F`) and immediately test-reads the file to make sure **you** didn't get locked out of it.
   - Imports the volume and runs the full anonymous `Start-Sandbox.ps1` acceptance gate (direct egress must fail, exit IP must match `EXPECTED_EXIT_IP`, etc.).

**What if yellow `[WARN]` lines show up at the end?**
It means `DOCKER_EXE` or `UNDERLAY_ADAPTER_NAME` from the old PC doesn't match PC B's machine.
- Your files and volume are already restored — nothing is broken.
- Open `.env` in Notepad and fix `UNDERLAY_ADAPTER_NAME` (check PC B's exact adapter `Name` with `Get-NetAdapter`) and/or `DOCKER_EXE` (PC B's `docker.exe` path).
- Save `.env` and double-click `Start-Claude.cmd` to run startup checks again.
- If the final automatic check failed and left a `QUARANTINE.lock` (usually because the tunnel wasn't connected during restore), just connect the tunnel and double-click `Start-Claude.cmd` — recovery checks run automatically and clear the lock once the link is clean.

### 12.2 One-click clean OAuth login browser (`Open-Login-Browser.cmd`)

Section 4 explained why you shouldn't open Claude's OAuth link in your everyday Chinese browser. Double-clicking `Open-Login-Browser.cmd` handles most of the browser hygiene for you:

1. **What it sets up automatically:**
   - Finds Chrome on your PC (if Chrome isn't installed in the standard locations, it tells you and exits with an error code instead of pretending it worked).
   - Launches Chrome with a separate, clean profile folder **outside the repository**: `C:\Users\<you>\AppData\Local\ClaudeSandboxLoginProfile`. No personal history or cookies mixed in, and nothing inside the repo to accidentally commit to git.
   - Forces Chrome's traffic through the upstream fixed proxy `IP:port` from `.env`. **Your proxy password is NOT placed on the command line** (so other programs on your PC inspecting process arguments can't read it).
   - Passes `--lang=en-US` and `--force-webrtc-ip-handling-policy=disable_non_proxied_udp` to reduce WebRTC IP leaks.
   - Passes `--accept-lang="en-US,en;q=0.9"` and opens `https://api.ipify.org` first so you can check the exit IP right away (override with `-Url`, e.g. `-Url "https://claude.ai/cdn-cgi/trace"`).
2. **What you still need to do by hand:**
   - **Proxy login popup:** if Chrome shows a proxy sign-in box, enter your **proxy provider's username and password** (NOT your Claude password).
   - **Verify the IP on screen:** confirm the IP shown on `api.ipify.org` is **character-for-character identical** to your fixed IP (`EXPECTED_EXIT_IP`). Do not continue logging in if it differs.
   - **Timezone honesty check:** the container's timezone is fixed to `America/Chicago`, **but Chrome on Windows reads its timezone from the Windows system clock**. If Windows is still on Beijing time (UTC+8), websites checking `Intl.DateTimeFormat` will still see UTC+8. The script **never changes your Windows timezone on its own**. If you want timezone to match a US Central IP too:
     - Right-click the Windows clock → **Adjust date/time** → turn **Set time zone automatically** off → set Time zone to **`(UTC-06:00) Central Time (US & Canada)`**;
     - Open the OAuth URL in this clean browser, authorize, and paste the code back into your sandbox terminal;
     - Close this clean browser window and switch Windows timezone back to **`(UTC+08:00) Beijing`** (you can turn automatic timezone back on afterward).
   - **Use this window for one thing only:** opening your Claude OAuth link. Don't browse personal sites, YouTube, shopping, or personal email in it. Once `claude auth status` inside the sandbox confirms you're logged in, close the browser window — Claude runs inside the container and does not need this browser window left open.

**Recommended option: add `-UseLocalRelay` (no password popup, zero proxy extensions)**

Some upstream HTTP proxies drop unauthenticated `CONNECT` requests instead of replying with a standard `407` challenge, making Chrome show `Network error` without prompting. With `-UseLocalRelay`, the launcher auto-starts `scripts/Start-LocalProxyRelay.ps1` on loopback `127.0.0.1:18081`: it reads upstream host/port from `.env` and `username:password` from `secrets/nm_auth.txt` and injects the `Proxy-Authorization` header for Chrome — **no password on Chrome's command line, no 407 popup, and no SwitchyOmega extension needed**. By default it listens on `127.0.0.1` only (unreachable from other LAN devices). Run from PowerShell at the repo root:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Start-CleanLoginBrowser.ps1" -UseLocalRelay -Url "https://claude.ai/cdn-cgi/trace"
# Or: .\Open-Login-Browser.cmd -UseLocalRelay
```

---

### 12.3 One-click anonymized diagnostic report (`Doctor.cmd`)

Need help debugging and worried about pasting secrets in logs? Double-click `Doctor.cmd`.

- **100% read-only:** it never starts or stops containers, never edits `.env`, never touches network or proxy settings, and never dumps container environment variable lists (so any API keys in container env stay out of the report).
- **What it checks:** Windows build, CPU and virtualization (checks `HypervisorPresent` too, so it won't scare you with a false "virtualization disabled" warning once Hyper-V is running), WSL status and distro version, Docker and Compose versions, whether required `.env` keys are present (checks presence only, never prints values), underlay adapter status and route ownership, Windows `ProxyEnable`, `nm_auth.txt` format and ACL (usernames masked), `QUARANTINE.lock` presence and masked reason, watchdog Scheduled Task state plus the last 15 watchdog log lines, container status/user/network mode/read-only/privileged flags (never env vars), attached networks and `Internal` flag, default routes inside `cc-claude` (expected `0`), and container `TZ`/`LANG`/`LC_ALL`.
- **Redaction layers built in:**
  - All IPv4 addresses are masked to `x.x.*.*` form (first two octets only);
  - Proxy password, full `user:pass` string, full upstream/expected IPs, your Windows username, your PC name, legacy tunnel/provider names in old debug log lines, and any non-ASCII text (like Chinese adapter names) are replaced with `<...>` placeholders;
  - **Hard pre-write gate:** if the full password or full upstream IP is still detected anywhere in the final text, the script throws an error and **refuses to write the file**.
- **Where the report goes:** saved as `logs\doctor-report-YYYYMMDD-HHMMSS.txt` and also printed to the console.
- **One last human check:** automated redaction is strict, but still open the `.txt` in Notepad and give it a quick once-over before pasting it on GitHub Issues or sending it to someone you don't know. It's only one page long and contains no chat prompts or code.

### 12.4 Open-source license and built-in repo protections

- **License:** MIT (see the `LICENSE` file in the repo root). You can use, modify, share, and use it commercially — just keep the copyright notice. It comes "as is" without warranty (standard MIT terms; read together with Section 11's compliance notes).
- **What `.gitignore` already keeps out of git:** `.env`, `.env.bak*`, `secrets/nm_auth.txt`, encrypted backups in `backups/`, pre-restore folders `private-backup*/`, `QUARANTINE.lock`, logs in `logs/`, `workspace/`, and downloaded binaries.
- **Before pushing to your own fork:** spend two seconds running `git status --ignored`. Confirm `.env`, `secrets/nm_auth.txt`, `backups/` and similar items sit under `Ignored files` and never under files to be committed.
