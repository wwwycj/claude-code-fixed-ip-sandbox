# End-to-End Walkthrough: Clean Sign-up → iOS Pro IAP → Sandbox OAuth → Phone Remote Control

[简体中文](Registration-Pro-Remote.zh-CN.md) · **English** · Back to [README.md](../README.md)

This guide documents a **fully tested, end-to-end account and remote-control workflow**, written as direct, step-by-step instructions:

```text
Anonymous sandbox acceptance passed
  → 1. Clean Chrome (extension-free loopback auth relay + en-US + US timezone + official trace check)
  → 2. Register a brand-new Claude account (Free) inside that clean Chrome
  → 3. Purchase Pro (Monthly) via US Apple ID in-app purchase in the official iPhone Claude App
  → 4. Run claude auth login inside the sandbox and click Authorize in clean Chrome
  → 5. Keep claude remote-control running in the sandbox and control it from the Code tab on iPhone
```

## Prerequisites

- Completed the one-click setup and sandbox acceptance from `README` Section 3 (`Start-Claude.cmd` passes all checks; container exit IP equals `EXPECTED_EXIT_IP` in `.env`).
- Dedicated static US HTTP proxy configured in `.env` (`UPSTREAM_PROXY_IP`, `UPSTREAM_PROXY_PORT`) and `secrets/nm_auth.txt` (single line `username:password`).
- Encrypted underlay tunnel on Windows (TUN-mode VPN client connected to a US node) is ON and stable so Windows can reach the upstream proxy.
- Google Chrome and Docker Desktop installed on Windows.
- Steps 3 and 5 require an iPhone (tested on iOS 18) and a US Apple ID. Skipping iOS IAP is fine only if you use Option A (API key) — **a Free plan cannot authorize Claude Code** (see Step 3).

> Compliance note: follow Anthropic's Terms of Service and applicable local laws. Subscription OAuth credentials are intended for official Claude Code / Claude.ai clients.

---

## 1. Prepare Clean Chrome and the Official Check URL

### 1.1 Why your everyday browser is not safe for OAuth

Your everyday browser typically connects from your home broadband IP (Windows system proxy is intentionally OFF), sends `Accept-Language: zh-CN`, and reports UTC+8. That contradicts the US fixed-IP environment inside the container. Do both account creation and OAuth approval **only in a dedicated clean browser**.

### 1.2 One command to open clean Chrome (zero extensions, no password popup)

Some HTTP upstreams **drop an unauthenticated `CONNECT` request instead of returning a standard `407` challenge**. Chrome then shows `Network error` and never opens a password prompt. `scripts/Start-LocalProxyRelay.ps1` solves this with a local loopback relay that injects `Proxy-Authorization` from `secrets/nm_auth.txt` — **no password on Chrome's command line, no 407 popup, and no SwitchyOmega extension needed**.

In PowerShell at the repository root (the script auto-starts the hidden relay if it is not already listening, then opens clean Chrome):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Start-CleanLoginBrowser.ps1" -UseLocalRelay -Url "https://claude.ai/cdn-cgi/trace"
```

You can also run `.\Open-Login-Browser.cmd -UseLocalRelay` (its default first page is `api.ipify.org`, so the command above is more direct for Claude).

- **Isolated profile folder**: `%LOCALAPPDATA%\ClaudeSandboxLoginProfile` (outside the repo, never tracked by git).
- **Chrome flags applied automatically**: `--lang=en-US`, `--accept-lang="en-US,en;q=0.9"`, `--proxy-server="http://127.0.0.1:18081"`, `--proxy-bypass-list="localhost;127.0.0.1"`, `--force-webrtc-ip-handling-policy=disable_non_proxied_udp`.
- **Loopback relay security boundary**: binds only to `127.0.0.1` by default (not reachable from your LAN). Stop it by ending its PowerShell process in Task Manager (or rebooting); `-UseLocalRelay` will start it again next time. Omitting `-UseLocalRelay` keeps the original default behavior (direct connection to the upstream proxy with Chrome's credential prompt).

### 1.3 Temporarily align the Windows system timezone

The container timezone is `America/Chicago`, **but Chrome on Windows reads its timezone from the Windows system clock**. During sign-up and OAuth approval, temporarily switch Windows to your fixed IP's timezone (Central Time example for Dallas):

```powershell
# Run during registration / OAuth (use your fixed IP's actual timezone ID if not Central)
tzutil /s "Central Standard Time"

# Switch back to China Standard Time after closing clean Chrome:
tzutil /s "China Standard Time"
```

GUI alternative: right-click Windows clock → **Adjust date/time** → turn off **Set time zone automatically** → select **`(UTC-06:00) Central Time (US & Canada)`** → restore `(UTC+08:00) Beijing` afterwards.

### 1.4 Official environment self-check URL

In clean Chrome, open **`https://claude.ai/cdn-cgi/trace`** (Claude's official domain backed by Cloudflare's trace endpoint) and verify:

| Field | Must satisfy | Why |
| --- | --- | --- |
| `ip=` | Exactly equals your fixed dedicated IP (`EXPECTED_EXIT_IP`) | Rules out home broadband or random VPN exit IP |
| `loc=` | **Must be `US`** | Country code judged by Cloudflare/Claude; `HK` or `CN` is unsuitable |
| `colo=` | US edge datacenter code (e.g., `DFW` for Dallas) | Extra confirmation of routing |
| `uag=` | `Chrome/...` (Windows) | Confirms you are in clean Chrome, not mobile Safari |

### 1.5 Keep the clean profile unpolluted (common pitfall)

- **If you sign into your Google account inside clean Chrome**, Chrome may enable sync and pull in extensions from your daily browser (such as Tampermonkey).
  - Open `chrome://settings/syncSetup/advanced` and turn all sync toggles **off**.
  - **Do NOT click `Sign out of Chrome`** — signing out can prompt to clear local cookies and log you out.
  - If third-party extensions already synced in, remove them at `chrome://extensions` and turn off **Developer mode**. Keep this clean Chrome at **zero third-party extensions**.
- Use this window only for `claude.ai`, OAuth approval URLs, and (if needed) checking the Gmail inbox to click a sign-in link.

---

## 2. Guided New-Account Registration inside Clean Chrome

Perform every step below inside the **same clean Chrome** from Step 1 (re-check `trace` if unsure).

1. **Open the login page**: visit `https://claude.ai/login`.
   - Note: there is **no separate `Sign up` button**. New accounts start from the same entry as returning users — enter an email and click `Continue with email`, or click `Continue with Google` / `Continue with Apple`.
2. **Magic link flow (email)**:
   - Choose `Continue with email` → enter your email → page shows `Check your email` → open the message with a subject like `Your secure link to Claude...`.
   - **Links expire quickly (~10 minutes in testing)**: if you see `This link has expired`, click `Try again` on the login page to send a fresh link and open it promptly.
   - **Open it only in this clean Chrome**: either sign into Gmail *inside this clean Chrome* and click the email's sign-in link, or paste the link into this clean Chrome's address bar. **Never open it in your daily browser, mobile WeChat, or another device.**
3. **Google security code check (if prompted)**: if Google displays `To get your security code, go to g.co/sc...`, open `https://g.co/sc` in a context where that Google account is already signed in, get the code, and enter it. This is Google's own check.
   - Context: Google OAuth only shares basic profile info you approve (name/email) with Claude — it does not hand over your Gmail historical login IP list.
4. **Account creation screen `Let's create your account`**: check the boxes for the Terms of Service and being 18 or older, then submit.
5. **Plan picker (`Plans that grow with you`)**: select **Free** via **`Use Claude for free`**. Do not enter card details on the web here — you will upgrade via iOS IAP next.
6. **Privacy screen `Before your first chat`**: find **`Help improve our AI models`** (sharing chats to improve models). If it is toggled on by default, **switch it off** before clicking `Continue`.
7. **Role screen `What kind of work do you do?`**: pick a role from the dropdown (or click `Set up later`). Make sure the dropdown is closed and click the bottom continue button.
8. **Success indicator**: you land on the main Claude chat UI with **`Free plan`** in the bottom-left corner.

---

## 3. Purchase Pro (Monthly) via US Apple ID In-App Purchase

### 3.1 Why use iOS in-app purchase

- **Free cannot authorize Claude Code**: a Free account opening the Claude Code OAuth link lands on `Choose a plan to use Claude Code` (requires a paid plan such as Pro / Max / Team).
- **Bypasses web Stripe card declines**: domestic bank cards frequently get declined on Stripe web checkout and repeated attempts can trigger payment risk controls. iOS IAP charges your **Apple Account balance / Apple payment method** directly and syncs Pro benefits to your Claude account.

### 3.2 Prerequisites

- **US Apple ID**: signed into **Settings → [your name] → Media & Purchases** with the store region set to the **United States**.
- **iOS version**: iOS 18 (or above the minimum iOS version required by the current Claude App).
- **Official App**: **`Claude by Anthropic`** from the App Store — developer must be **Anthropic PBC** (avoid enterprise-managed builds like `Claude for Intune`).
- **US balance funding**: US Apple IDs generally cannot add domestic Chinese cards. Top up Apple Account balance beforehand with legitimate US Apple Gift Cards from Apple's US store or Amazon US (sold by Amazon) — avoid cheap gray-market cards and leave a small buffer for state sales tax.

### 3.3 Before paying: verify your phone exits in the US

**Simplest approach (recommended for most days)**: on your phone's proxy app (Shadowrocket or your provider's own app), pick a **fixed US node** (preferably static residential/dedicated) and enable **Rule mode**.

- Caveat: Rule mode might send a domain DIRECT if it is missing from the rule list. So **before paying**, open the official check URL in iPhone **Safari**:
  `https://claude.ai/cdn-cgi/trace`
- Confirm the response contains **`loc=US`** and `ip=` is your US proxy node's IP. If `loc` is `CN` or `HK`, pick a US node (or temporarily enable Global mode) and check again.
- iOS allows only one VPN tunnel at a time: use either Shadowrocket or your provider's own app — never both simultaneously.

**Optional stricter path (make the phone exit through the exact same dedicated IP during IAP)**: temporarily run a LAN relay on your Windows PC and point Shadowrocket to it. Shut it down immediately after IAP.

1. Find your PC's LAN IPv4 via `ipconfig` (e.g., `192.168.x.x`).
2. In an **Administrator PowerShell** on the PC, temporarily open the port on LocalSubnet and start the LAN relay (proxy password stays in `secrets/nm_auth.txt` on the PC, never sent to the phone):

```powershell
# Replace <PC_LAN_IP> with your actual private IPv4 address
$lanIp = "<PC_LAN_IP>"
New-NetFirewallRule -DisplayName "ClaudeTempLAN-18082" -Direction Inbound -Protocol TCP -LocalPort 18082 -RemoteAddress LocalSubnet -Action Allow
.\scripts\Start-LocalProxyRelay.ps1 -BindIp $lanIp -Port 18082
```

3. In Shadowrocket on the phone, create a config replacing `<PC_LAN_IP>`:

```ini
[General]
loglevel = notify
skip-proxy = 127.0.0.1, 192.168.0.0/16, 10.0.0.0/8, 172.16.0.0/12, localhost, *.local
dns-server = 223.5.5.5, 119.29.29.29

[Proxy]
ClaudeUS-PC-Relay = http, <PC_LAN_IP>, 18082

[Proxy Group]
PROXY = select, ClaudeUS-PC-Relay

[Rule]
IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
IP-CIDR,172.16.0.0/12,DIRECT,no-resolve
IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
FINAL,PROXY
```

4. Enable it and verify in Safari `https://claude.ai/cdn-cgi/trace`: `ip=` should now equal your PC's fixed dedicated IP and `loc=US`.
5. **Mandatory cleanup after IAP**: because this config ends with `FINAL,PROXY`, ALL phone traffic goes to your PC's LAN port — **leaving home Wi-Fi or stopping the relay will cut off the phone's internet**. Right after purchasing:
   - Switch the phone back to its normal proxy profile (or turn off Shadowrocket);
   - Close the relay PowerShell window on the PC and delete the firewall rule (Administrator PowerShell):
     `Remove-NetFirewallRule -DisplayName "ClaudeTempLAN-18082"`.

### 3.4 Exact taps in the Claude App (avoid accidental Annual billing)

Once Safari `trace` shows `loc=US`, on your iPhone:

1. Open `Claude by Anthropic` and sign in with **the exact same account** you just registered (verify the email in Settings).
2. Tap the **side menu** (top-left two lines) → **Settings** (bottom-left gear) → **Upgrade** → **Get Pro plan**.
3. Check all three items on the plan screen before confirming:
   - Tier is **Pro** (NOT Max);
   - Billing period is **Monthly** (about $20/month in testing; check the live price shown);
   - **Watch out for the Annual default highlight**: the paywall often highlights `Annual` showing `$xx/month` — that charges the full year upfront (around $200/year). Do not tap it by mistake. If unsure, pause and verify.
4. Confirm the popup is Apple's **system in-app purchase sheet** showing Apple billing details, then confirm with Face ID / passcode. Charges go against your Apple Account balance.
5. Benefits usually sync quickly: refresh `https://claude.ai` in clean Chrome on your PC — the bottom-left badge should change from `Free plan` to **`Pro`**.

**Renewal & cancellation rules**:

- Manage an IAP subscription **only through Apple**: App Store profile avatar → **Subscriptions**, or Claude **Settings → Billing**. Cancel auto-renewal at least **24 hours** before the next billing date.
- Since you subscribed via Apple, **do NOT also add a card on the Claude web Stripe checkout** (double billing).

---

## 4. Complete Claude Code Subscription OAuth inside the Sandbox

Prerequisite: sandbox is running and passed network acceptance (if not, run `.\Start-Claude.cmd -SkipEnter` in the repo root to start it without opening an interactive terminal).

> Commands below use `docker`. If `docker` is not on your Windows PATH, replace `docker` with the full `DOCKER_EXE` path from `.env` (e.g., `& "D:/Docker/Docker/resources/bin/docker.exe"`).

### 4.1 Ensure no API Key variables compete with OAuth

Credential precedence is `ANTHROPIC_AUTH_TOKEN` > `ANTHROPIC_API_KEY` > subscription OAuth. Check inside the container:

```powershell
docker exec cc-claude sh -lc 'env | grep -E "^ANTHROPIC_(API_KEY|AUTH_TOKEN)=" || echo "CLEAN: no API key env"'
```

Proceed once you see `CLEAN: no API key env`.

### 4.2 Start subscription login

In a fresh Windows PowerShell window:

```powershell
docker exec -it -u 10002:10002 -w /workspace cc-claude /usr/local/bin/claude auth login --claudeai
```

(Or run interactive `claude` and type `/login` choosing the Claude subscription option — same flow.)

The terminal prints a `https://claude.ai/oauth/authorize?...` URL and waits at:

```text
Paste code here if prompted >
```

### 4.3 Click Authorize in clean Chrome

1. In the **clean Chrome** from Step 1, open a tab to `https://claude.ai/cdn-cgi/trace` and confirm fixed IP + `loc=US`.
2. Paste the full `https://claude.ai/oauth/authorize?...` URL into **this clean Chrome**.
3. With an active Pro subscription, the page heading reads **`Claude Code would like to connect to your Claude chat account`** with a black **`Authorize`** button. Confirm the email shown at the bottom of the page is your target account, then click **`Authorize`**.
   - **If it still says `Choose a plan to use Claude Code`**: Pro benefits have not synced yet or you are on the wrong account. Check `claude.ai` shows `Pro` bottom-left, use **`Switch account`** on the OAuth page or refresh. **Never pay a second time via web Stripe just to pass this screen.**
4. After authorizing, copy the full code string shown — its format is `code#state` (contains a `#` in the middle). Copy the **entire** string including everything before and after `#`.

### 4.4 Paste back and verify

Paste the full string at `Paste code here if prompted >` in the PowerShell window running `claude auth login` and press Enter. `Login successful` confirms success (codes are short-lived and single-use; if rejected as expired, re-run Step 4.2 for a fresh URL).

Run three acceptance checks in a fresh PowerShell window:

```powershell
# 1. Identity & plan (expect loggedIn: true, authMethod: "claude.ai", subscriptionType: "pro")
docker exec -u 10002:10002 cc-claude /usr/local/bin/claude auth status

# 2. Container exit IP (must equal EXPECTED_EXIT_IP)
docker exec cc-claude curl -s https://api.ipify.org

# 3. Real model inference call (returns SANDBOX_OK)
docker exec -u 10002:10002 cc-claude /usr/local/bin/claude -p "Reply with exactly: SANDBOX_OK"
```

- Credentials persist on the named Docker volume `cc-claude-config` (`/home/claude/.claude/.credentials.json`, mode `0600`) and survive container recreation.
- Interactive `claude` windows that were already open before you logged in may still report logged-out — restart `claude` in them or type `/login`; they do not interfere with each other.
- Once done, close clean Chrome and restore Windows timezone (`tzutil /s "China Standard Time"`).

---

## 5. Control Your Sandbox from Your Phone (Remote Control)

`Remote Control` turns your phone into a controller for Claude Code running **inside your PC's Docker sandbox**. You type or send images from the Claude App, while the Claude Code process, shell commands, and file edits all run inside the container behind your locked US fixed-IP exit.

> **Requirement**: Remote Control requires sign-in with a **subscription plan** (Pro / Max / Team / Enterprise). **Pure Console API key auth is not supported.** Official references:
> - `https://code.claude.com/docs/en/remote-control`
> - `https://code.claude.com/docs/en/mobile`

### 5.1 Start persistent Remote Control in the container

Open a dedicated PowerShell window on Windows and leave it open:

```powershell
docker exec -it -u 10002:10002 -w /workspace cc-claude /usr/local/bin/claude remote-control --name My-Sandbox
```

On first run you will see two prompts (mind the keyboard navigation):

1. **Trust prompt `Trust this folder?`**: the highlight defaults to **`No, cancel`** — pressing Enter right away cancels. Press the **Down arrow key** once to highlight `Yes, I trust this folder`, then press Enter (this trusts only the container's `/workspace` folder).
2. **`Enable Remote Control? (y/n)`**: type **`y`** and press Enter.

When you see output like this, the sandbox is online:

```text
✔ Connected · workspace
Session URL: https://claude.ai/code/session_...?from=cli
Environment: https://claude.ai/code?environment=...
```

> Tip: leaving this PowerShell window open is the simplest way to keep Remote Control alive — closing the window or putting Windows to sleep disconnects phone control.

### 5.2 Connect from your phone

1. Keep your phone's proxy active so Claude traffic exits in the US (verify in Safari `claude.ai/cdn-cgi/trace` shows `loc=US`). Note: Rule mode is fine for daily phone use as long as `claude.ai` resolves to `loc=US` — your other Chinese apps can stay DIRECT, and phone browsing does **not** need to route through your home PC. (Remote Control itself still needs the PC sandbox running.)
2. Open **`Claude by Anthropic`** on iPhone (signed into the same Pro account).
3. Tap the **`Code`** tab (`< >` icon) in the bottom tab bar and select your sandbox session (e.g., `My-Sandbox`). You can also open the `Session URL` printed in Step 5.1 in a browser signed into the same account.

### 5.3 What you can and cannot do from the phone

| Scenario | Verdict & explanation |
| --- | --- |
| Send Chinese prompts from the phone, or set iPhone system display language to Chinese | **Allowed.** Chinese is just message text. Native iOS network risk signals depend on source IP / TLS / device environment, not iOS display language — typing Chinese never turns your container's exit into a Chinese IP |
| Snap and upload photos of parts or error messages for Claude to analyze | **Allowed.** Image and file attachments are supported in Remote Control sessions |
| Switch to WeChat or other apps while the task runs on your PC | **Allowed.** Leave the proxy VPN running in the background; jobs continue inside the sandbox. Allow iOS notifications to get push alerts when a task finishes or needs permission (pushes go through Apple APNs, not your home IP) |
| Expect it to browse C:\Users\...\Desktop, other D: folders, or click your PC mouse | **Not supported / out of scope.** Its filesystem scope is the container: files it writes appear on Windows in **`<repo-folder>\workspace\`** (`compose.yaml` binds `./workspace` to `/workspace`). Unmounted PC drives are invisible to it |
| Run commands on the phone to bypass the proxy and connect directly | **Impossible from inside the sandbox.** Commands execute inside the business container, whose Docker network has no direct default gateway and must exit via the gateway's fixed upstream proxy |
| Control the sandbox when the PC is off/asleep or containers are stopped | **No.** The phone App is just a client UI; no container = no execution environment. Re-run the Step 5.1 command after the PC is back up |
| Keep other interactive `claude` terminals running in the container at the same time | **Yes.** A Remote Control session runs independently and does not close your other `claude` terminals |

---

## 6. One-Page Cheat Sheet: Do vs Don't

| ✅ DO | ❌ DON'T |
| --- | --- |
| Only use clean Chrome opened via `-UseLocalRelay` for `claude.ai` login, magic links, and OAuth `Authorize` | Open login/OAuth links in your everyday browser, direct home network, or in-app WebViews like WeChat |
| Keep clean Chrome extension-free and turn off Chrome account sync | Install SwitchyOmega or other proxy extensions into the clean Chrome (unnecessary with `-UseLocalRelay`) |
| Temporarily set Windows timezone to your fixed IP's region during sign-up/OAuth, then restore | Keep Chrome reporting UTC+8 while authorizing a US-Central-timezone subscription session |
| Use Rule mode on phone proxy **and** verify `loc=US` via `claude.ai/cdn-cgi/trace` | Assume "Rule mode" is safe without testing — direct fallback or Hong Kong exits (`loc=HK`) break the region story |
| Handle Pro billing consistently through US Apple ID IAP and Apple Subscriptions | Pay once via iOS IAP **and** again via web Stripe card binding (double charges) |
| Keep pure subscription OAuth in the container (`auth status` = `claude.ai` / `pro`) | Inject `ANTHROPIC_API_KEY` or `ANTHROPIC_AUTH_TOKEN` into the container (overrides OAuth billing) |
| Let Remote Control operate inside `/workspace` only | Bind-mount host password folders or sensitive directories into `/workspace` for remote access |

## 7. Common Errors Quick Reference

| Symptom | Cause | Fix |
| --- | --- | --- |
| Clean Chrome shows `Network error` / proxy connection dropped with no password popup | Upstream drops unauthenticated `CONNECT` instead of returning `407` | Use `Start-CleanLoginBrowser.ps1 -UseLocalRelay` (loopback relay injects auth automatically) |
| Email link opens `This link has expired` | Magic link exceeded ~10-minute lifetime | Click `Try again` on the login page and open the fresh link promptly inside clean Chrome |
| OAuth page shows `Choose a plan to use Claude Code` | Account is still Free, or Pro benefit hasn't synced / wrong account | Complete Step 3 Pro IAP, verify `claude.ai` shows `Pro`, refresh or use `Switch account` |
| `Paste code here if prompted >` rejects your code | Only part before `#` copied, or code expired / already used | Re-run `claude auth login --claudeai` for a fresh URL and paste the entire `code#state` string immediately |
| Phone Safari `trace` shows `loc=HK` or `loc=CN` | Non-US node selected, or Rule mode sent `claude.ai` DIRECT | Manually lock a US node; temporarily use Global mode to verify `loc=US` before IAP/control |
| Extra extensions (e.g., Tampermonkey) appear in clean Chrome | Chrome Sync pulled them in after you signed into a Google account | Remove them at `chrome://extensions`, turn off sync at `chrome://settings/syncSetup/advanced` (do not click Sign out) |
