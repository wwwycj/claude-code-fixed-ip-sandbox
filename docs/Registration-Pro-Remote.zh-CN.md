# 懒人全流程复现：干净注册 Claude → iOS 内购 Pro → 沙箱 OAuth → 手机遥控

**简体中文** · [English](Registration-Pro-Remote.md) · 返回 [README.zh-CN.md](../README.zh-CN.md)

本文记录一套**实测完整跑通**的账号落地与遥控链路，全部按可直接照做的步骤编写：

```text
沙箱无身份验收通过
  → 1. 干净 Chrome（无插件本地认证中转 + 英文 + 美国时区 + 官方 trace 自检）
  → 2. 在同一个干净 Chrome 里注册新 Claude 账号（Free）
  → 3. 用美区 Apple ID 在 iPhone 官方 Claude App 内购 Pro（月付）
  → 4. 沙箱内 claude auth login 订阅 OAuth 授权（浏览器点 Authorize）
  → 5. 沙箱内 claude remote-control 常驻，手机 Claude App「Code」标签遥控
```

## 开始前的必备条件

- 已按仓库 `README` 第 3 节完成一键安装与沙箱验收（双击 `Start-Claude.cmd` 全绿，容器内出口 IP 等于 `.env` 的 `EXPECTED_EXIT_IP`）。
- 独享静态美国 HTTP 代理已写入 `.env`（`UPSTREAM_PROXY_IP`、`UPSTREAM_PROXY_PORT`）和 `secrets/nm_auth.txt`（单行 `用户名:密码`）。
- 电脑的加密底层通道（TUN 模式隧道客户端，连接美国节点）已开启，保证 Windows 能稳定连上上游静态代理。
- Windows 已装 Google Chrome、Docker Desktop。
- 第 3、5 步需要一部 iPhone（实测 iOS 18）和美区 Apple ID；不做 iOS 内购的账号可跳过第 3 步（但 **Free 套餐不能授权 Claude Code**，见第 3 步说明）。

> 合规提醒：请遵守 Anthropic 服务条款与当地适用规定。订阅 OAuth 凭据仅用于官方 Claude Code / Claude.ai 客户端。

---

## 1. 准备干净 Chrome 与官方自检页

### 1.1 为什么日常浏览器不能用

日常中文 Chrome / Edge 默认会带着家庭宽带真实 IP（系统代理通常是关的）、`Accept-Language: zh-CN`、UTC+8 时区去碰授权页，和容器里的美国固定 IP 直接冲突。所以注册新号和 OAuth 授权都**只在专用干净浏览器**里做。

### 1.2 一条命令打开干净 Chrome（免插件、免密码弹窗）

上游 HTTP 代理对不带认证的 `CONNECT` 请求有时**不返回标准 `407` 密码弹窗、直接断开**，导致 Chrome 只显示 `Network error`。仓库提供的 `Start-LocalProxyRelay.ps1` 在本地回环地址启动认证中转，自动从 `secrets/nm_auth.txt` 注入认证头——**密码不进浏览器命令行、不弹密码框、不需要装 SwitchyOmega 等任何代理插件**。

在仓库根目录打开 PowerShell 运行（脚本会自动拉起本地中转，再打开干净 Chrome）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Start-CleanLoginBrowser.ps1" -UseLocalRelay -Url "https://claude.ai/cdn-cgi/trace"
```

也可以运行 `.\Open-Login-Browser.cmd -UseLocalRelay`（但默认首屏是 `api.ipify.org`，上面那条命令直接打开 Claude 官方自检页更方便）。

- **独立配置目录**：`%LOCALAPPDATA%\ClaudeSandboxLoginProfile`（在仓库目录外，不会被 git 跟踪），和你日常 Chrome 完全隔离。
- **启动参数自动带上**：`--lang=en-US`、`--accept-lang="en-US,en;q=0.9"`、`--proxy-server="http://127.0.0.1:18081"`、`--proxy-bypass-list="localhost;127.0.0.1"`、`--force-webrtc-ip-handling-policy=disable_non_proxied_udp`。
- **本地中转安全边界**：默认只监听 `127.0.0.1`（本机回环），局域网其他设备连不上。不用时可在任务管理器结束运行 `Start-LocalProxyRelay.ps1` 的 PowerShell 进程，或直接关机即停；下次带 `-UseLocalRelay` 启动会自动再拉起。不传 `-UseLocalRelay` 则保持仓库原默认行为（Chrome 直连上游代理、弹窗输代理密码）。

### 1.3 临时对齐 Windows 系统时区

容器内时区固定为 `America/Chicago`（美中部），但 Windows 上的 Chrome 读的是 **Windows 系统时钟时区**。授权/注册期间把 Windows 时区临时改成代理 IP 所在时区（以达拉斯为例）：

```powershell
# 注册/授权期间执行（若你的固定 IP 不在美中部，换成对应城市的 Windows 时区 ID）
tzutil /s "Central Standard Time"

# 关掉干净 Chrome、全部授权完成后改回中国标准时间：
tzutil /s "China Standard Time"
```

也可以走图形界面：右键任务栏右下角时间 → **调整日期/时间** → 关闭“自动设置时区” → 选 `(UTC-06:00) 中部时间（美国和加拿大）`，完事再改回北京时区。

### 1.4 官方环境自检页（唯一信任的自检地址）

在干净 Chrome 打开的 **`https://claude.ai/cdn-cgi/trace`**（Claude 官方域名自带的 Cloudflare 诊断接口）核对这几行：

| 字段 | 必须满足 | 说明 |
| --- | --- | --- |
| `ip=` | 等于你的固定独享 IP（`EXPECTED_EXIT_IP`） | 不是家里宽带 IP，也不是机场节点 IP |
| `loc=` | **必须是 `US`** | 这是服务器判定的国家代码；`HK`（香港）也不适合注册 Claude |
| `colo=` | 美国机房代码（如达拉斯是 `DFW`） | 辅助确认落地位置 |
| `uag=` | `Chrome/...`（Windows） | 确认你在干净 Chrome 里，而不是手机 Safari |

### 1.5 干净 Chrome 防污染（极易踩坑）

- **如果在干净 Chrome 里登录了谷歌账号**：Chrome 可能自动开启同步，把你日常浏览器里的插件（如油猴 Tampermonkey）自动同步进来。
  - 打开 `chrome://settings/syncSetup/advanced`，把同步开关全部关掉。
  - **不要点 `Sign out of Chrome`**（退出流程可能提示清空本地 Cookie，把已登录状态清掉）。
  - 若发现已经同步进来的第三方扩展，去 `chrome://extensions` 移除它们，并关闭右上角「开发者模式」。保持干净 Chrome **零第三方插件**。
- 这个窗口以后只用于 `claude.ai`、OAuth 授权链接和必要的谷歌邮箱收信，不拿来日常刷网页。

---

## 2. 在干净 Chrome 里引导注册新 Claude 账号

以下每一步都在第 1 步打开的**同一个干净 Chrome** 中完成（保持 `trace` 检查 `ip` 正确、`loc=US`）。

1. **打开登录入口**：访问 `https://claude.ai/login`。
   - 注意：页面**没有单独的 `Sign up` 按钮**。新账号注册和登录共用入口——填邮箱后点 `Continue with email`，或点 `Continue with Google` / `Continue with Apple`。
2. **邮箱验证码 / 魔法链接（magic link）**：
   - 选 `Continue with email` → 输入邮箱 → 页面显示 `Check your email` → 收到主题类似 `Your secure link to Claude...` 的邮件。
   - **链接有时效（实测约 10 分钟）**：如果点开显示 `This link has expired`，回到登录页点 `Try again` 重发一封，收到后尽快打开。
   - **点开位置必须对**：直接在这个干净 Chrome 里登录 Gmail 再点邮件里的登录链接也可以（跳转发生在同一个干净 Chrome 内），或者复制链接到干净 Chrome 地址栏打开。**千万别复制到日常中文浏览器、手机微信或别的设备里点开。**
3. **谷歌安全验证（若出现）**：如果用 Google 登录或新环境触发谷歌风控，页面提示 `To get your security code, go to g.co/sc...`，按提示在已登录该谷歌账号的页面打开 `https://g.co/sc` 获取安全码并填入。这是 Google 自身的验证，不是 Claude 额外收费或封号。
   - 补充说明：Google OAuth 只在你同意后向 Claude 提供基本账号资料（邮箱/名字），不会把该 Gmail 的历史登录 IP 清单发给 Claude。
4. **创建资料页 `Let's create your account`**：勾选同意服务条款和「已满 18 岁」，点击创建按钮。
5. **套餐选择页（`Plans that grow with you`）**：选左列 **Free** 的 **`Use Claude for free`**。先建号不要在这步网页绑卡付款（下一步用手机内购 Pro）。
6. **隐私选项页 `Before your first chat`**：找到 **`Help improve our AI models`**（用你的对话帮助改进模型），如果开关默认是开启状态，**把它关掉**再点 `Continue`。
7. **角色页 `What kind of work do you do?`**：下拉选一个接近的角色（或点 `Set up later`）。下拉框展开后注意收起选项、点到底部继续按钮。
8. **成功标志**：进入 Claude 主聊天界面，左下角套餐标识为 **`Free plan`**。

---

## 3. 用 iPhone 美区内购 Pro（月付）

### 3.1 为什么走 iOS 内购

- **Free 套餐无法授权 Claude Code**：实测 Free 账号打开沙箱 OAuth 链接，页面会停在 `Choose a plan to use Claude Code`（提示需要 Pro / Max / Team 等套餐）。
- **避开网页 Stripe 绑卡风控**：国内银行卡在网页 Stripe 拒付率高，多次尝试容易触发支付风控。iOS App 内购直接从你的美区 Apple ID 余额/苹果付款方式扣款，不经过 Stripe 网页收银台，权益会直接同步到同一个 Claude 账号。

### 3.2 前提条件

- **美区 Apple ID**：iPhone「设置 → 你的姓名 → 媒体与购买项目（Media & Purchases）」登录的是美区账号（App Store 商店为美国区）。
- **系统版本**：iOS 18（或当前 Claude App 要求的最低 iOS 版本以上）。
- **正版 App**：App Store 下载 **`Claude by Anthropic`**，开发者必须是 **Anthropic PBC**（不要装 `Claude for Intune` 这类企业托管版本）。
- **美区余额**：美区 Apple ID 通常绑不了国内卡，建议提前用 Apple 美国官网或 Amazon 美国自营的正规美区 Apple Gift Card 充值到 Apple Account 余额（避开低价黑卡，并预留少量州消费税余量）。

### 3.3 内购前：确认手机访问 Claude 走美国 IP

**最简单方案（日常推荐）**：手机代理 App（小火箭 Shadowrocket 或代理商家自家 App）选择一个**固定的美国节点**（建议美国住宅/独享节点，不要乱跳），模式选「规则模式（Rule）」。

- 注意：规则模式可能因规则库未收录而让个别域名直连。所以在付款前，**用手机 Safari 打开官方自检地址**：
  `https://claude.ai/cdn-cgi/trace`
- 确认返回里有 **`loc=US`**，`ip=` 是你的美国代理节点 IP。如果 `loc` 显示 `CN` 或 `HK`，切换到美国节点或临时开「全局」模式再查一次。
- 手机端同时只允许一个 VPN 生效：用代理商家自家 App 时就先关掉小火箭，二者二选一。

**进阶可选（让手机内购也严格走你的同一个独享固定 IP）**：仅在内购期间，在电脑 Windows 上临时开一个局域网认证中转，手机小火箭指过来。内购完立刻关闭。

1. 电脑查局域网 IP（PowerShell 运行 `ipconfig` 找到无线/以太网 IPv4，例如 `192.168.x.x`）。
2. 电脑管理员 PowerShell 临时放行内网端口并启动局域网中转（密码仍只从 `secrets/nm_auth.txt` 读取，不会下发给手机）：

```powershell
# 把 <电脑局域网IP> 换成你的实际内网 IPv4
$lanIp = "<电脑局域网IP>"
New-NetFirewallRule -DisplayName "ClaudeTempLAN-18082" -Direction Inbound -Protocol TCP -LocalPort 18082 -RemoteAddress LocalSubnet -Action Allow
.\scripts\Start-LocalProxyRelay.ps1 -BindIp $lanIp -Port 18082
```

3. 手机小火箭新建配置，内容如下（替换 `<电脑局域网IP>`）：

```ini
[General]
loglevel = notify
skip-proxy = 127.0.0.1, 192.168.0.0/16, 10.0.0.0/8, 172.16.0.0/12, localhost, *.local
dns-server = 223.5.5.5, 119.29.29.29

[Proxy]
ClaudeUS-PC-Relay = http, <电脑局域网IP>, 18082

[Proxy Group]
PROXY = select, ClaudeUS-PC-Relay

[Rule]
IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
IP-CIDR,172.16.0.0/12,DIRECT,no-resolve
IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
FINAL,PROXY
```

4. 启用该配置后，用手机 Safari 查 `https://claude.ai/cdn-cgi/trace`，确认 `ip=` 和 `loc=US` 与电脑固定 IP 完全一致。
5. **用完必须清理（重要）**：这份配置末尾是 `FINAL,PROXY`，全部流量都发往家里电脑的局域网端口——**人离开家里 Wi-Fi 或电脑中转关闭后，手机开着它会直接断网**。内购成功后立即：
   - 手机切回日常代理配置（或关闭小火箭、改用日常代理 App）；
   - 在电脑关掉第 2 步运行的 PowerShell 窗口，并用管理员 PowerShell 删除防火墙规则：
     `Remove-NetFirewallRule -DisplayName "ClaudeTempLAN-18082"`。

### 3.4 内购点击路径（防误扣年费）

确认手机 Safari `trace` 已是 `loc=US` 后，在 iPhone 上：

1. 打开 `Claude by Anthropic`，登录**第 2 步刚注册的那个同一账号**（在 Settings 里核对邮箱，别登成旧号或别的号）。
2. 点左上角侧边栏（两条横线）→ 左下角齿轮 **Settings** → **Upgrade** → **Get Pro plan**。
3. 套餐页核对三项再点确认：
   - 档位选 **Pro**（不是 Max）；
   - 周期选 **Monthly（按月）**（实测约 $20/月，具体以页面价格为准）；
   - **小心默认推荐年付**：页面常默认高亮 `Annual` 并写 `$17/month` 之类单价——那是一次性扣全年（约 $200/年），**不要点错**。不确定就宁可不付，截图核对。
4. 确认弹出的是**苹果系统内购扣款框**（显示 Apple 扣款金额与方式），用 Face ID / 密码确认。扣款走 Apple ID 余额。
5. 权益通常很快同步：在电脑上干净 Chrome 刷新 `https://claude.ai`，左下角套餐变成 `Pro` 即生效。

**后续续费与取消规则**：

- 内购订阅**只通过苹果渠道管理**：App Store 右上角头像 → Subscriptions（订阅），或 Claude 的 `Settings → Billing`。取消自动续费建议在下次扣款日前至少 **24 小时**操作。
- 既然已走苹果内购，**就不要再去 `claude.ai` 网页 Stripe 绑卡重复订阅**。

---

## 4. 在沙箱内完成 Claude Code 订阅 OAuth 登录

前置条件：沙箱已启动并通过网络验收（如未运行，在仓库目录执行 `.\Start-Claude.cmd -SkipEnter` 启动沙箱而不弹交互黑框）。

> 下文命令直接写 `docker`；若 Windows PATH 里没有 `docker`，请把命令中的 `docker` 换成 `.env` 里 `DOCKER_EXE` 配置的完整路径（如 `"D:/Docker/Docker/resources/bin/docker.exe"`）。

### 4.1 确认容器内没有混用 API Key

Claude Code 的凭据优先级是 `ANTHROPIC_AUTH_TOKEN` > `ANTHROPIC_API_KEY` > 订阅 OAuth。混着留环境变量会走错计费渠道：

```powershell
docker exec cc-claude sh -lc 'env | grep -E "^ANTHROPIC_(API_KEY|AUTH_TOKEN)=" || echo "CLEAN: no API key env"'
```

看到 `CLEAN: no API key env` 再继续。

### 4.2 发起订阅登录

新开一个 Windows PowerShell 窗口，运行：

```powershell
docker exec -it -u 10002:10002 -w /workspace cc-claude /usr/local/bin/claude auth login --claudeai
```

（或者进入交互式 `claude` 后输入 `/login` 选择 Claude 订阅登录，二者等价。）

终端会打印一个 `https://claude.ai/oauth/authorize?...` 链接，并停在：

```text
Paste code here if prompted >
```

### 4.3 在干净 Chrome 里点授权

1. 回到第 1 步的**干净 Chrome**，先新开标签确认 `https://claude.ai/cdn-cgi/trace` 依然是固定 IP、`loc=US`。
2. 把 `https://claude.ai/oauth/authorize?...` 完整粘贴进**这个干净 Chrome** 打开。
3. 已是 Pro 账号时，页面标题为 **`Claude Code would like to connect to your Claude chat account`**，下方有黑色 **`Authorize`** 按钮。确认页面底部显示的邮箱是你的目标账号后，点击 **`Authorize`**。
   - **如果仍显示 `Choose a plan to use Claude Code`**：说明 Pro 权益还没同步、或登错账号。到 `claude.ai` 确认左下角显示 `Pro`，点授权页的 `Switch account` 切换正确账号或刷新重开链接。**不要为了过这个页面去网页 Stripe 重复付款。**
4. 授权后页面给出一串授权码（格式为 `代码#状态码`，形如 `xxxx#yyyy`，中间带 `#`）。**整串复制**（含 `#` 前后全部字符）。

### 4.4 粘贴回沙箱并验证

把整串授权码粘贴回刚才运行 `claude auth login` 的 PowerShell 窗口的 `Paste code here if prompted >` 后面，按回车。看到 `Login successful` 即成功（授权码短时有效且只能用一次，若提示失效就重新执行 4.2 拿新链接）。

在新 PowerShell 窗口里做三项验收：

```powershell
# 1. 核对登录身份与套餐（应输出 loggedIn: true, authMethod: "claude.ai", subscriptionType: "pro"）
docker exec -u 10002:10002 cc-claude /usr/local/bin/claude auth status

# 2. 核对容器出口仍是固定独享 IP（输出须等于 EXPECTED_EXIT_IP）
docker exec cc-claude curl -s https://api.ipify.org

# 3. 真实调用一次模型（正常返回 SANDBOX_OK 即全链路可用）
docker exec -u 10002:10002 cc-claude /usr/local/bin/claude -p "Reply with exactly: SANDBOX_OK"
```

- 凭据保存在 Docker 命名卷 `cc-claude-config`（容器内 `/home/claude/.claude/.credentials.json`，权限 `0600`），**重启或重建容器都不会丢**。
- 授权前就已经开着的交互式 `claude` 旧终端若仍提示未登录，在那个窗口里重开 `claude` 或输入 `/login` 即可，互不影响。
- 登录完成后，关掉干净 Chrome，把 Windows 时区改回中国标准时间（`tzutil /s "China Standard Time"`）。

---

## 5. 手机 Remote Control 遥控沙箱里的 Claude Code

`Remote Control` 让你的手机成为电脑沙箱的遥控器：你在手机 Claude App 里打字或发图下指令，**Claude Code 进程、代码执行和文件读写都发生在你电脑的 Docker 沙箱容器里**，模型流量依然走沙箱锁死的固定美国 IP 出口。

> **硬性要求**：Remote Control 必须用**订阅账号**（Pro / Max / Team / Enterprise）登录，**纯 Console API Key 登录不支持**。官方参考文档：
> - `https://code.claude.com/docs/en/remote-control`
> - `https://code.claude.com/docs/en/mobile`

### 5.1 在容器里启动常驻 Remote Control

在 Windows 新开一个 PowerShell 窗口并保持开着（或直接双击 `Start-Claude.cmd` 后另开窗口运行下面命令）：

```powershell
docker exec -it -u 10002:10002 -w /workspace cc-claude /usr/local/bin/claude remote-control --name My-Sandbox
```

首次运行会出现两次确认（注意键盘操作细节）：

1. **目录信任确认 `Trust this folder?`**：光标默认停在 **`No, cancel`** 上！直接回车会取消。必须**先按一次键盘「方向键 ↓」**，把高亮移到 `Yes, I trust this folder` 再按回车（这里信任的只是容器内 `/workspace` 目录）。
2. **开启遥控确认 `Enable Remote Control? (y/n)`**：输入字母 **`y`** 再回车。

看到类似下面的输出即上线成功：

```text
✔ Connected · workspace
Session URL: https://claude.ai/code/session_...?from=cli
Environment: https://claude.ai/code?environment=...
```

> 提示：也可以用 `docker exec -d` 配合脚本把它放后台跑，但新手直接保留这个 PowerShell 窗口开着最直观——窗口关了或电脑休眠了，手机遥控就断开。

### 5.2 手机端怎么连

1. iPhone 保持代理开启（用手机 Safari 查 `claude.ai/cdn-cgi/trace` 确认 `loc=US` 即可）。注意：手机日常浏览用代理规则模式时，只要确认 Claude 流量落地 `loc=US`，其他国内 App 直连不受影响；**不需要**手机再经家里电脑中转，电脑关机也不影响手机自身代理 App 联网（但电脑关了沙箱本身就会停，遥控自然不可用）。
2. 打开 iPhone 的 `Claude by Anthropic` App（登录同一个已订阅 Pro 的账号）。
3. 点底部导航栏的 **`Code`** 标签（图标是 `< >`），在会话列表里找到你的沙箱会话（如 `My-Sandbox`）点进去；也可以直接用 Safari 打开第 5.1 步终端里显示的 `Session URL`（需同一账号已登录）。

### 5.3 在手机上能做什么、不能做什么

| 场景 | 结论与说明 |
| --- | --- |
| 用手机发中文指令、改 iPhone 系统语言为中文 | **可以**。中文只是消息文本内容；iOS 原生 App 的网络风控主要看出口 IP/TLS 指纹，不看系统显示语言，也不会因为发中文把你的沙箱网络变成中国 IP |
| 用手机拍零件/报错截图发过去让它分析 | **可以**。支持图片/文件附件，附件会进入本地沙箱会话供模型读取 |
| 让它在电脑上干活时手机切去微信/刷短视频 | **可以**。手机代理保持后台运行，任务在电脑沙箱里继续跑；开启 iOS 通知权限后，任务完成或需要权限确认时会收到推送（推送走苹果 APNs，不经过你家庭宽带 IP） |
| 让它直接读写电脑 C 盘桌面、D 盘其他文件夹或控制鼠标桌面 | **不行**。它的文件系统边界在容器内，写文件对应 Windows 上的 **`<仓库目录>\workspace\`**（`compose.yaml` 把 `./workspace` 挂载到了容器 `/workspace`）。容器没挂载的电脑其他磁盘目录它看不到 |
| 在手机上跑命令突破代理直连外网 | **不行**。命令是在容器内执行的，业务容器所在 Docker 网络无直连默认网关，出口必须经过网关强制走你的固定上游 IP |
| 电脑关机/休眠、Docker 容器停止后还能遥控 | **不行**。手机 App 只是客户端界面，沙箱容器不运行就没有执行环境。电脑恢复后重跑 5.1 命令即可重新上线 |
| 同时保留电脑上的其他 `claude` 交互终端 | **可以**。Remote Control 是独立会话，不会抢占或关闭你原来开着的其他 `claude` 终端 |

---

## 6. 一页速查：放心做 vs 别做

| ✅ 放心做 | ❌ 别做 |
| --- | --- |
| 只在 `-UseLocalRelay` 打开的干净 Chrome 里登录 `claude.ai`、点 magic link、点 OAuth `Authorize` | 在日常中文浏览器、手机自带默认直连网络或微信内置浏览器里打开登录/授权链接 |
| 干净 Chrome 保持零第三方扩展，关掉 Chrome 账号数据同步 | 为了改代理往干净 Chrome 里装 SwitchyOmega 等插件（用 `-UseLocalRelay` 就不需要） |
| 授权/注册期间临时改 Windows 时区为固定 IP 所在地时区，做完改回 | 容器在美国中部时区、授权浏览器却是 UTC+8 中国时区长期混用 |
| 手机代理开规则模式（Rule），用 `claude.ai/cdn-cgi/trace` 实测 `loc=US` | 不看实测只看「规则模式」四个字，结果 Claude 直连或落到香港节点（`loc=HK`） |
| Pro 订阅统一走美区 Apple ID 内购与苹果订阅管理 | iOS 内购一次、网页 Stripe 又绑卡订阅一次（双份扣费） |
| 容器内保持纯净订阅 OAuth（`auth status` 显示 `claude.ai` / `pro`） | 给容器塞 `ANTHROPIC_API_KEY` 或 `ANTHROPIC_AUTH_TOKEN`（会覆盖订阅 OAuth 走错计费） |
| 手机 Remote Control 只让模型在 `/workspace` 工作目录里干活 | 把宿主机敏感目录、密码文件夹额外挂载进容器给手机遥控调用 |

## 7. 常见报错对照

| 现象 | 原因 | 解决办法 |
| --- | --- | --- |
| 干净 Chrome 显示 `Network error` / 代理连接直接中断，不弹密码框 | 上游代理对无认证 `CONNECT` 不回 `407`，Chrome 无法弹认证框 | 改用 `Start-CleanLoginBrowser.ps1 -UseLocalRelay`（本地回环中转自动注入认证） |
| 邮件链接点开显示 `This link has expired` | 魔法链接超过约 10 分钟有效期 | 回登录页点 `Try again` 重发，收到后尽快在干净 Chrome 内打开 |
| 授权页显示 `Choose a plan to use Claude Code` | 当前是 Free 套餐，或 Pro 权益未同步/登错号 | 先完成第 3 步 Pro 内购，核对 `claude.ai` 左下角为 `Pro` 后刷新授权页或 `Switch account` |
| `Paste code here if prompted >` 提示无效或失败 | 只复制了 `#` 前半段、漏字符，或授权码过期/重复使用 | 重新跑 `claude auth login --claudeai` 生成新链接，复制完整 `code#state` 整串立即粘贴回车 |
| 手机 Safari 查 `trace` 显示 `loc=HK` 或 `loc=CN` | 当前节点不是美国，或规则模式让 `claude.ai` 直连了 | 手动锁定美国节点；必要时临时切全局模式验证 `loc=US` 后再内购/遥控 |
| 干净 Chrome 里突然多出油猴等插件 | 登录谷歌账号后 Chrome 同步把日常浏览器扩展同步进来了 | 到 `chrome://extensions` 删除多余扩展，`chrome://settings/syncSetup/advanced` 关闭同步（别点 Sign out） |
