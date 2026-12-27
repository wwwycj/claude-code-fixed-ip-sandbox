# Claude Code 固定 IP 防泄露隔离沙箱（美国环境，国内可用）

**简体中文** | [English](README.md)

一个开箱即用、严格防直连泄露的 Windows Docker 沙箱：让 Claude Code（以及 Codex、Gemini CLI 等支持代理的 AI 工具）在一个**只允许走你指定静态 IP、掉线立刻断网、初始不带任何账号身份**的美国环境里运行，尽量降低因为网络环境异常导致 Claude 封号的风险。

> **重要声明**：本项目只是帮你**把网络出口、时区语言和宿主机隔离做好**的技术工具，**不承诺 100% 不被封号**。账号是否被封受支付渠道、账号历史、使用行为、Anthropic 风控策略等多重因素影响。使用本工具即表示你理解并自行承担相应风险，请遵守 Anthropic 的服务条款。

---

## 1. 为啥国内用 Claude 容易触发风控？

很多人以为"买了代理"就万事大吉了，实际上有几个最容易踩的坑：

1. **浏览器授权那一刻破功**：沙箱里面跑得再好，最后 `claude` 登录时给你的授权链接，你用 Windows 平时上网的中文浏览器点开——系统代理如果是关的，浏览器直接拿着你家宽带真实 IP 去连 `claude.ai`，还带着 `zh-CN` 中文语言和中国时区。
2. **IP 跳来跳去**：今天美国住宅 IP，明天日本机房 IP，后天香港节点。平台看到登录地点频繁跨国家跳变，很容易判定账号异常或被盗。
3. **掉线直连裸奔**：代理软件一卡或断开，如果容器有默认外网网关，程序会自动回退走直连，真实公网 IP 立刻暴露。
4. **隧道只包了一半**：Windows 上开了代理客户端，但 Docker 容器走的是自己的虚拟网桥，流量根本没走隧道，直接从宽带出去了。
5. **DNS / WebRTC 泄露**：浏览器通过 WebRTC 或本地 DNS 把真实内网/公网信息漏出去。

---

## 2. 它具体是怎么护住你的？（说人话版）

整个结构分成两层容器加一个宿主机看门狗：

```text
[Windows 宿主机]
  ├── 加密隧道客户端（TUN 模式，负责连你的静态住宅代理 IP）
  ├── 外部看门狗（开机自启，每 10 秒查一次隧道、出口 IP 和健康接口）
  └── Docker 网络：cc-sandbox-internal（标记为 internal，无直连外网默认网关）
        ├── 容器 1：cc-claude（业务容器，跑 Claude Code，非 root 用户 uid=10002）
        │      只把 HTTP 代理指向同网络的网关容器，自己没有网关密码
        └── 容器 2：cc-netgw（网关容器，iptables 白名单锁死）
               只允许出站连你的那一个上游固定 IP:端口
               代理进程降权运行（uid=10001），启动时注入 Basic 账号密码
```

**核心保护机制（全部实测验证过）：**

| 风险点 | 我们的解决办法 |
| --- | --- |
| 代理掉线直接裸奔 | 业务容器所在 Docker 网络是 `internal` 内部网络，**没有直连外网的默认网关**，物理上根本无路可直连 |
| 业务容器偷连别的 IP | 网关容器配 `iptables` 出站白名单，**只允许去你 `.env` 里写的那个上游代理 `IP:端口`**，其他一律丢弃 |
| 代理密码泄露给 AI 或命令历史 | 密码只存在宿主机权限锁死的 `secrets/nm_auth.txt`（仅当前用户和 SYSTEM 可读），网关启动时通过 Docker Secret 注入环境变量给代理进程，**业务容器里没有任何代理密码** |
| 代理软件换节点导致 IP 漂移 | 看门狗每 10 秒核对一次经隧道后的公网出口 IP，一旦不是你设定的 `EXPECTED_EXIT_IP`，立刻锁定隔离（生成 `QUARANTINE.lock` 并停掉业务容器），绝不带病运行 |
| 重启电脑后容器自己乱启动 | 容器重启策略设为 `no`，必须双击 `Start-Claude.cmd` 做完一整套网络体检全绿后才会启动 Claude |
| 容器里出现中文环境 | 镜像和容器强制设置 `TZ=America/Chicago`、`LANG=en_US.UTF-8`、`LC_ALL=en_US.UTF-8`，主机名和 locale 全部美式英文 |
| 把本机隐私带进容器 | 默认只挂载一个独立的 `./workspace` 目录（放你的项目代码），**不挂载**宿主机的用户目录、SSH 密钥、`.gitconfig` 或 `~/.claude` |

### 为什么还要加一层加密隧道？

直接从国内家庭宽带去连境外某些 HTTP 代理端口，有时会遇到跨境链路**大流量被重置、TCP 连接不稳定**的情况。加密隧道负责在 Windows 宿主机层面把到上游代理 IP 的流量包进加密通道里稳定送达；隧道本身用什么节点只是"运输管道"，**Claude 最终看到的永远是管道尽头那个固定的静态独享 IP**，隧道出口 IP 不会暴露给 Claude。隧道断开时，看门狗和隔离网关会立刻拦住后续流量。

---

## 3. 懒人第一次装：先看准备清单，再用一键脚本

如果你不想一行行敲命令，仓库根目录给你准备了三个**双击就能运行**的 Windows 批处理文件：

- `OneClick-Setup.cmd`：【双击 1】第一次安装引导，自动检查环境、下载官方 Claude 二进制并核对 SHA-256、构建镜像、配置开机自启看门狗，跑完全套断网与出口 IP 验收。
- `Start-Claude.cmd`：【双击 2】日常使用，自动拉起加密隧道检查、业务验收和隔离检查，全绿后进入 Claude Code。
- `Stop-Claude.cmd`：【双击 3】一键停止两个沙箱容器（保留你的工作目录和登录配置卷，不会删数据）。

### 3.1 运行前你需要准备的东西

1. **Windows 10 / 11 专业版或家庭版（64 位）**，已开启 CPU 虚拟化（任务管理器 → 性能 → CPU 右下角"虚拟化：已启用"）。
2. **Docker Desktop**：已安装并处于运行状态，使用 WSL2 后端（官方下载：<https://www.docker.com/products/docker-desktop/>）。
3. **7-Zip**：可选，只有用备份/还原功能时才需要（<https://www.7-zip.org/>）。
4. **一个固定的独享静态 IP 代理**（HTTP 代理协议，带用户名密码认证）。
   - 怎么挑：选标明**独享（Dedicated）**、**静态（Static / ISP / Residential Static）**、固定一个美国城市 IP 不自动轮换的套餐。
   - 下单前看清楚**最小起购量**和**实付总价**（有的页面标的单价是买 10 个 IP 才给的单价），确认月付和流量限制符合你的预算。
   - 记下三样东西：代理服务器 IP（或域名解析出的固定 IP）、端口、用户名和密码。
5. **一个支持 TUN 模式的隧道客户端**（连到美国节点并开启 TUN 模式）。如果你的网络直连静态代理 IP 端口又快又稳，可以不配隧道（见第 9 节 FAQ），但大部分家庭宽带直连境外代理端口稳定性一般，建议开隧道。

### 3.2 用 `OneClick-Setup.cmd` 首次安装

1. 把整个仓库下载下来（`git clone` 或者点 GitHub 绿色 Code 按钮 → Download ZIP 解压到一个英文路径目录，比如 `D:\claude-sandbox`）。
2. 把 `.env.example` 复制一份改名成 `.env`，用记事本打开填好：
   - `UPSTREAM_PROXY_IP` 和 `UPSTREAM_PROXY_PORT`：你的静态代理 IP 和端口。
   - `EXPECTED_EXIT_IP`：一般就等于上面的 `UPSTREAM_PROXY_IP`。
   - `UNDERLAY_ADAPTER_NAME`：你的 TUN 隧道客户端的虚拟网卡名字（不确定的话，先在 PowerShell 运行 `Get-NetAdapter` 查名字；如果不用隧道直连静态代理，就填你的物理网卡名，如 `以太网`）。
   - `DOCKER_EXE`：你电脑上 `docker.exe` 的完整路径（默认 `D:/Docker/Docker/resources/bin/docker.exe`，装在 C 盘就改成 `C:/Program Files/Docker/Docker/resources/bin/docker.exe`，已加入 PATH 就填 `docker`）。
3. 把代理账号密码写成**单行** `用户名:密码`，保存到仓库目录下的 `secrets/nm_auth.txt`（可以把 `secrets/nm_auth.example.txt` 改名后编辑）。保存后安装脚本会帮你自动把文件权限锁成只有你自己和 SYSTEM 能读。
4. **双击 `OneClick-Setup.cmd`**（如果弹用户账户控制 UAC 提权提示，点是，因为装看门狗计划任务和改网卡路由需要管理员权限）。
5. 脚本全自动跑：环境预检 → 拉取 Docker 基础镜像 → 从 Claude 官方下载二进制并核对官方 SHA-256 哈希 → 构建两个镜像并扫描镜像层里有没有残留密码 → 注册开机自启的外部看门狗 → 启动沙箱并做匿名验收（检查直连失败、出口 IP 匹配、无默认网关、环境全英文）。
6. 最后如果看到绿色的 **匿名环境验收全部通过** 提示，就说明沙箱搭好了。第一次跑完**不会**替你登录账号，是纯粹干净无身份的环境。

> 脚本已有配置保护：如果检测到已经有 `.env` 或 `nm_auth.txt`，默认不会覆盖你的配置，想重配需要加 `-Reconfigure` 参数（重配前会自动备份）。

### 3.3 日常用 `Start-Claude.cmd` 启动

- 直接双击 `Start-Claude.cmd`：自动检查隧道、拉起容器、跑出口 IP 和隔离规则检查，全绿后直接进入交互式 Claude Code。
- 如果之前生成过隔离锁 `QUARANTINE.lock`，它不会盲目启动，会提示你先用 `Recover-Sandbox.ps1` 排查恢复（见第 6 节）。
- 想启动沙箱但**不**打开 Claude 窗口（比如先给别的工具用），在 PowerShell 里运行 `.\Start-Claude.cmd -SkipEnter` 或双击后按提示退出。

### 3.4 黑框里常见英文提示对照（看不懂英文也不怕）

脚本都是纯英文写的，这样 Windows 自带老版本 PowerShell 才不会乱码。给你把常见句子翻译成人话：

| 屏幕上的提示 | 人话意思 | 你要做什么 |
| --- | --- | --- |
| `[OK] Exit IP matches EXPECTED_EXIT_IP` | 出口 IP 对上了，没问题 | 继续用 |
| `[OK] Direct egress blocked` | 直连外网测试失败（这是好事，说明封网生效） | 继续用 |
| `[WARN] Tunnel adapter not found` | 没找到 `.env` 里写的隧道网卡名 | 打开 `.env` 核对 `UNDERLAY_ADAPTER_NAME` 拼写，或用 `Get-NetAdapter` 查真名 |
| `[FAIL] Proxy unreachable` | 连不上上游静态代理 IP:端口 | 看隧道客户端是不是断了，或者上游账号流量用完了/到期了 |
| `QUARANTINE.lock exists` | 有隔离锁文件，脚本拒绝直接启动防裸奔 | 连好隧道后运行 `scripts/Recover-Sandbox.ps1` 自动体检恢复 |
| `nm_auth.txt must be username:password` | 密码文件格式不对 | 确认只有一行 `用户名:密码`，不要有多余空格或换行 |

---

## 4. 进去以后怎么登录 Claude？（这一步最容易破功，仔细看）

沙箱本身**不带任何账号密码**，刚装好时跑 `claude` 能打开界面、看帮助，但调不了模型，要登录你自己的账号。

**铁律：一定要先确认网络体检全部绿了，再登录。** 顺序反了，账号先在裸奔网络上留过一次记录，后面再怎么隔离都白搭。

登录方式二选一，**别同时混着用**（Claude 内部认钥匙有优先级：`ANTHROPIC_AUTH_TOKEN` > `ANTHROPIC_API_KEY` > `apiKeyHelper` > 订阅 OAuth，混着留容易走错计费渠道或者串号）。

### 方式 A：按量付费的 API Key（`ANTHROPIC_API_KEY`）

适合不想包月、用多少充多少的情况。为了不把 Key 写进任何文件，我们每次用的时候临时喂给它一次：

1. 先确保容器已经通过体检跑起来了（在仓库目录的 PowerShell 里跑 `.\Start-Claude.cmd -SkipEnter` 只启动不开窗口，或直接跑手动第 7 步的 `Start-Sandbox.ps1`）。
2. 在 Windows 的 PowerShell 窗口里粘贴下面这段回车，它会隐藏输入让你贴 Key：

```powershell
# 如果 docker 已经在系统 PATH 里，直接把路径改成 "docker"
$docker = "C:\Program Files\Docker\Docker\resources\bin\docker.exe"
$k = Read-Host "Paste ANTHROPIC_API_KEY (input hidden)" -AsSecureString
$plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($k))
& $docker exec -it -e ANTHROPIC_API_KEY=$plain -e ANTHROPIC_AUTH_TOKEN= -u 10002:10002 -w /workspace cc-claude /usr/local/bin/claude
$plain = $null
```

这样 Key 只对这一次打开的 `claude` 生效：不写进镜像、不写进容器配置、不落任何文件，退出黑框就没了。觉得每次输麻烦，可以把这段命令单独存成 `.ps1` 放在**仓库文件夹以外**的地方（千万别存进仓库里又传 GitHub）。

### 方式 B：包月订阅 Pro / Max / Ultra（OAuth 登录，大白话版重点提醒）

包月重度用比较划算。在沙箱里运行 `claude` 后输入 `/login`（或者直接跑 `claude auth login`），它会给你一串网址让你去浏览器授权，成功后会保存在容器专属卷 `/home/claude/.claude/.credentials.json` 里（重建容器也不会丢）。

**这里有个巨大的坑，很多沙箱做得挺好的人就是死在这一步：**
`claude` 打印出来的授权链接，是让你在 **Windows 电脑的浏览器**里打开的。你平时用的中文 Chrome / Edge 默认会：
- 因为你的 Windows 系统代理是关着的（沙箱脚本专门关掉它防干扰），**直接用你家里的宽带真实 IP 去访问授权页**；
- 浏览器自带 `Accept-Language: zh-CN`（中文语言），网页还能读到你的电脑时区是中国时间（UTC+8）。

你想想：Claude 在容器里以为你在美国得州用固定 IP，结果一授权登录，浏览器带着中国家庭宽带 IP 和中文环境去登录同一个账号——两边信息一对不上，风控不盯你盯谁？

**正确做法（照做，别偷懒）：**
专门准备一个**只用来登录 Claude 的干净浏览器**（或者 Chrome 里新建一个干净的独立 Profile），按下面 4 点配好：

1. **语言改成纯英文**：界面语言和 `Accept-Language` 都设成 `en-US`（英语-美国）。
2. **时区改成代理 IP 所在地区**：默认达拉斯就是美国中部时区（Windows 里叫“美国中部时间” `America/Chicago`），跟你的固定 IP 归属地对上。可以专门建一个改好时区的干净系统环境/浏览器环境，或者用浏览器指纹配置。
3. **关掉 WebRTC**（不然网页可能绕过代理读到你本机真实公网 IP）。
4. **让这个浏览器强制走你那个上游固定 IP 代理**：推荐直接用免插件的 `-UseLocalRelay` 本地中转（见下方和 12.2 节，无需装扩展也不弹密码框）；不用本地中转时也可以装 Proxy SwitchyOmega 之类的代理扩展，代理填你的上游 `IP:端口`（类型选 HTTP），第一次弹窗输你的代理账号密码（尽量不要把密码直接拼进浏览器启动命令行里，同电脑别的软件能看到命令行参数）。配好后先在这个浏览器里访问 `https://api.ipify.org` 确认显示的**正好是 `EXPECTED_EXIT_IP` 那个固定 IP**。

> **想省事的话**：仓库里自带了一个一键干净登录浏览器启动器——双击 `Open-Login-Browser.cmd`，它会自动用一个独立的干净配置目录打开 Chrome，强制走你的上游固定 IP 代理（密码不在启动参数里，弹窗输账号密码就行）、带 `en-US` 语言参数、禁掉 WebRTC 非代理 UDP 泄露。它的详细用法和时区那一步怎么弄见**第 12.2 节**。

确认这个干净浏览器查出来是固定美国 IP、时区语言也是美国之后，再在这个浏览器里打开 OAuth 链接登录授权，把拿到的验证码粘回沙箱黑框里。登录完可以在沙箱里敲 `claude auth status` 确认一下登录状态。

> 合规提醒：按 Anthropic 官方条款，订阅 OAuth 令牌是给官方 Claude Code / Claude.ai 客户端用的。具体套餐、价格和条款以 Anthropic 官网实时页面为准，付费前自己先看一眼。

### 从零注册到手机遥控：懒人全流程复现（实测跑通）

如果你还没有 Claude 账号，或者卡在「浏览器打不开授权页 / Free 套餐不能授权 Claude Code / 想用 iPhone 内购 Pro / 想用手机遥控沙箱」，按这份**逐步复现手册**照抄即可：

- **中文版手册**：[docs/Registration-Pro-Remote.zh-CN.md](docs/Registration-Pro-Remote.zh-CN.md)
- 覆盖 5 个环节：
  1. 用 `-UseLocalRelay` 本地认证中转打开**零插件**干净 Chrome（免代理弹窗、免装代理扩展），用 Claude 官方 `https://claude.ai/cdn-cgi/trace` 核对 `ip` 与 `loc=US`；
  2. 在同一干净 Chrome 里从零注册新号（magic link 约 10 分钟时效、`g.co/sc` 安全码、Free 建号、关掉 `Help improve our AI models`、关闭 Chrome 同步防插件混入）；
  3. 用美区 Apple ID 在 iPhone 官方 Claude App 内购 **Pro Monthly**（避开网页 Stripe 国内卡风控，附内购前手机 `loc=US` 验证和防误选年付提醒）；
  4. 沙箱内 `claude auth login --claudeai` 订阅 OAuth 授权，并核对 `auth status` 显示 `subscriptionType: "pro"`；
  5. 沙箱内 `claude remote-control` 常驻上线，手机 Claude App 底部 `Code` 标签直接发任务遥控（附中文输入、工作目录边界和「能做/别做」速查表）。

---

## 5. 不只装 Claude：Codex、Gemini CLI、Aider 这些也能跑

虽然镜像和脚本名字叫 Claude，但**这套隔离外壳本身不认牌子**。只要你的 AI 命令行工具支持标准 HTTP/HTTPS 代理环境变量（`HTTP_PROXY` / `HTTPS_PROXY`），放进这套沙箱里都一样受固定 IP 和封网保护。

### 方式 1（推荐）：直接在已经跑起来的 `cc-claude` 容器里装

沙箱镜像是 Debian slim 并带 Node/npm，你可以在容器里把别的 CLI 装到 `/workspace` 下的持久目录（注意 `/usr` 是只读挂载或容器层非持久，所以推荐把 npm 全局目录指到 `/workspace`）：

在容器交互终端里执行（或者新建 `.ps1` 脚本批量执行）：

```bash
# 在容器内的 shell 里执行（默认用户已是 claude uid=10002）：
mkdir -p /workspace/.npm-global /workspace/node-bin
# 如果 npm 默认全局路径没写权限，把全局安装目录放到 workspace
export PATH="/workspace/.npm-global/bin:$PATH"
npm config set prefix /workspace/.npm-global
npm install -g <你要装的包名>
# 例如 Codex: npm install -g @openai/codex
# 例如 Gemini CLI: npm install -g @google/gemini-cli
# 例如 Aider（Python 工具，可用 pip 装到 --user 或虚拟环境）
```

以后每次进容器跑之前，带上 `export PATH=/workspace/.npm-global/bin:$PATH` 就能直接用了。

### 方式 2：另起一个平级兄弟容器，挂在同一个隔离内网上

如果你想让另一个 AI 工具完全独立、不和 Claude 的环境混在一起，可以照抄 `compose.yaml` 里 `claude` 服务的网络配置另起一个服务：
- 网络只连 `sandbox_net`（内部 `internal: true` 网络），**绝对不要给它单独加外网 bridge 或 ports 映射**；
- 环境变量里设 `HTTP_PROXY=http://cc-netgw:8080`、`HTTPS_PROXY=http://cc-netgw:8080`（具体端口看 `.env` / `compose.yaml` 里网关监听端口，默认 `8080`）；
- 这样它的流量同样被网关 `iptables` 锁死只能走你的固定静态 IP，断网即停，不会泄露你的家庭宽带 IP。

---

## 6. 隔离锁（Quarantine）、恢复与重启规则

### 6.1 出现了 `QUARANTINE.lock` —— 别慌，也别手动乱删

看门狗一旦发现下面任意一种危险情况，会立即创建 `QUARANTINE.lock` 文件并停掉 `cc-claude` 业务容器：
- 上游静态代理连不上，或者隧道网卡掉了；
- 经代理查到的公网出口 IP 跟你设定的 `EXPECTED_EXIT_IP` 不一致（IP 漂移）；
- 健康检查地址连续超时。

**正确恢复步骤**：先确认你的隧道客户端已经连好美国节点、代理服务正常，然后在管理员 PowerShell 里到仓库目录运行：

```powershell
.\scripts\Recover-Sandbox.ps1
```

它会先检查隧道通不通、网关出口 IP 对不对，全部确认无误后才删掉 `QUARANTINE.lock` 并重新跑完整套隔离验收。如果你只想去掉锁文件而不查原因，等于自己拆掉了保险丝，不建议。

### 6.2 Windows 重启之后

- Docker 容器默认**不会**随开机自动启动业务（`restart: "no"`）。
- 宿主机外部看门狗注册成了 SYSTEM 计划任务，开机后会在后台静默运行，自动检查隧道与网关状态并写好日志（`logs/` 目录，已被 `.gitignore` 忽略）。
- 你要用 Claude 时，双击一次 `Start-Claude.cmd` 即可，它会重新拉起沙箱并做全套体检。

### 6.3 可选的断网破坏性自测（建议在注入账号前做）

想确认"就算代理断了也绝不直连"是真的，可以在**还没登录账号**时测试：
1. 双击 `Start-Claude.cmd` 让沙箱跑起来（先不登账号）；
2. 手动断开你的隧道客户端连接；
3. 在另一个 PowerShell 里运行 `docker exec cc-claude curl -s --max-time 10 https://api.ipify.org`：预期结果是**卡住超时失败、什么 IP 都返回不了**，而不是返回你家的宽带 IP。
4. 测完后重新连好隧道，跑 `scripts/Recover-Sandbox.ps1` 恢复正常。

---

## 7. 手动一步步安装（不想用一键脚本，想自己逐条敲命令）

如果你习惯自己掌控每一步，按下面顺序做。默认在仓库根目录打开 **PowerShell 7（或 Windows PowerShell 5.1）**：

### 第 1 步：配置 `.env`

复制 `.env.example` 为 `.env` 并填好参数（参数说明同第 3.2 节）。常用默认值：
- `HEALTH_CHECK_URL=https://api.anthropic.com/v1/models`（Claude 专用健康检查接口，返回 401 未授权也说明网络是通的；如果你主要跑 Codex 等别的工具，可在 `.env` 里改成对应服务商的健康检查地址）。

### 第 2 步：保存代理凭据并锁死文件权限

1. 把 `secrets/nm_auth.example.txt` 复制为 `secrets/nm_auth.txt`，里面写一行 `代理用户名:代理密码`，保存。
2. 运行下面 PowerShell 命令，把该文件 ACL 锁成"仅当前用户 + SYSTEM 可读"，防止别的程序或别的系统账户读取：

```powershell
$auth = Resolve-Path ".\secrets\nm_auth.txt"
$acl = Get-Acl $auth
$acl.SetAccessRuleProtection($true, $false)
$acl.Access | ForEach-Object { $acl.RemoveAccessRule($_) | Out-Null }
$me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$ruleMe = New-Object System.Security.AccessControl.FileSystemAccessRule($me, "FullControl", "Allow")
$ruleSys = New-Object System.Security.AccessControl.FileSystemAccessRule("NT AUTHORITY\SYSTEM", "FullControl", "Allow")
$acl.SetAccessRule($ruleMe)
$acl.SetAccessRule($ruleSys)
Set-Acl $auth $acl
```

### 第 3 步：连好加密隧道并确认路由

打开你的隧道客户端，选美国节点，开启 TUN 模式。然后在 PowerShell 里查网卡名：

```powershell
Get-NetAdapter | Format-Table Name, InterfaceDescription, Status
```

确认 `.env` 里的 `UNDERLAY_ADAPTER_NAME` 和这里显示的隧道网卡 `Name` **一字不差**（中文名比如"以太网 2"也可以写进 `.env`，脚本按 UTF-8 读完全支持）。

### 第 4 步：下载官方 Claude Code 二进制并校验 SHA-256

运行脚本自动下载与校验：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Fetch-ClaudeBinary.ps1"
```

- 如果 Windows 宿主机可以直接连通 `downloads.claude.ai`（走你的隧道），脚本会直接下载；
- 如果直连不通，脚本会读取你的上游代理并弹出凭据框让你输入代理用户名密码下载，**密码不会出现在命令行参数里**；
- 下载完会自动从官方渠道获取对应版本的 SHA-256 清单并逐字节核对大小和哈希值，不对直接报错退出，绝不拿一个来路不明或被篡改的二进制去构建。

### 第 5 步：构建两个 Docker 镜像

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Build-Sandbox.ps1"
```

脚本会做：
- 用 BuildKit 的 secret 挂载机制传二进制与配置，不写在 `Dockerfile` 的 `ARG` 或镜像元数据里；
- 构建后扫描镜像文件系统和镜像层历史，确认里面没有代理密码或私钥残留；
- 做一次匿名断网自检，确认镜像本身能正常启动。

### 第 6 步：安装宿主机外部看门狗（管理员 PowerShell，只需装一次）

右键开始菜单打开 **Windows PowerShell (管理员)**，进入仓库目录运行：

```powershell
.\scripts\Install-Watchdog.ps1
```

它会注册一个名为 `ClaudeSandboxWatchdog` 的开机自启计划任务（SYSTEM 账户后台运行，无窗口打扰）。如果你以后不玩了想卸载看门狗，运行 `scripts/Install-Watchdog.ps1 -Uninstall` 即可干净移除。

### 第 7 步：启动沙箱并跑全套匿名验收

```powershell
.\Start-Claude.cmd -SkipEnter
# 或者直接运行底层验收脚本（它会做所有硬门检查）：
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Start-Sandbox.ps1"
```

只有**所有硬门检查全部通过**，容器才会被判定为可用状态。任何一项不过（比如出口 IP 不符、直连居然通了、路由表里有默认外网网关），脚本都会报错并拒绝启动 Claude。

### 第 8 步：进入 Claude Code 与日常启停

- 进入交互式 Claude：双击 `Start-Claude.cmd`（已在运行时会直接 `docker exec` 进入，不重复折腾网络）。
- 日常退出 Claude：在 Claude 里输入 `/exit` 或按 Ctrl+D。
- 彻底停掉沙箱两个容器（保留代码和登录卷）：双击 `Stop-Claude.cmd`。

---

## 8. 手动验证命令（不信任宣传，自己动手查）

沙箱跑起来后，你可以自己在 PowerShell 里跑下面几条命令验证安全门是不是真在起作用：

```powershell
# 如果你的 docker 没在 PATH 里，把 docker 换成 docker.exe 完整路径，例如：
$docker = "docker"   # 或 "D:/Docker/Docker/resources/bin/docker.exe"

# 1. 业务容器查公网出口 IP（必须正好等于你的 EXPECTED_EXIT_IP）：
& $docker exec cc-claude curl -s https://api.ipify.org; echo ""

# 2. 业务容器查默认网关（应该看不到 0.0.0.0 默认网关，只有内部网段路由）：
& $docker exec cc-claude cat /proc/net/route

# 3. 绕过代理环境变量直连外网（必须失败/超时，绝不能返回结果）：
& $docker exec -e HTTP_PROXY= -e HTTPS_PROXY= -e http_proxy= -e https_proxy= cc-claude curl -s --noproxy "*" --max-time 8 https://api.ipify.org
echo "直连退出码（非 0 代表直连被成功阻断）：$LASTEXITCODE"

# 4. 网关容器防火墙出站规则（看 OUTPUT 链里是否只放行你的上游 IP 和已建立连接，其余 DROP）：
& $docker exec cc-netgw iptables -L OUTPUT -n -v --line-numbers

# 5. 网关代理进程是否降权运行（应显示 uid=10001 而非 root）：
& $docker exec cc-netgw ps -o user,uid,comm

# 6. 容器内美国时区、语言与主机名：
& $docker exec cc-claude sh -lc 'date; echo TZ=$TZ LANG=$LANG; locale 2>/dev/null | head -n 3'

# 7. 业务容器环境变量里不含上游代理密码（查 Proxy-Authorization 应该为空）：
& $docker exec cc-claude sh -lc 'env | grep -i -E "proxy" || true'
```

---

## 9. 懒人常见问题（FAQ）

**问：我不开底层隧道，直接让网关连上游固定 IP 行不行？**
看网络情况。如果你的宽带直连上游代理端口稳定、不掉线、大包不重置，可以在 `.env` 里把 `UNDERLAY_ADAPTER_NAME` 填成你物理网卡的名字（比如 `以太网` 或 `Ethernet`），脚本会照样检查去上游 IP 的路确实走那块物理网卡。但要注意：**填物理网卡时脚本只查路由归属，查不了链路有没有加密**；一旦直连不稳出现卡断重连，还是建议套 TUN 隧道。

**问：买静态住宅 IP 时怎么不踩坑？**
记住四点：① 看**最小起购总价**别只看广告上的单价（比如 "$1.5/IP" 常常是要买几十上百个的批发价，单个买可能起购几十美元）；② 确认商品写明 **Dedicated（独享）** 而不是 Shared（共享）或 Rotating（动态轮换）；③ 确认类型是 **Static / ISP（静态住宅）** 而不是按流量计费的普通机房 IP；④ 付款前截图保存结算页总价、IP 数量与退款政策，收货后第一时间用 `https://api.ipify.org` 和 IP 归属查询网站核对拿到的 IP 是不是美国固定 IP。

**问：我的 IP 是美国的，但 IP 库查出是达拉斯，容器时区要跟着改吗？**
容器默认时区设的是 `America/Chicago`（美国中部时间），覆盖达拉斯、芝加哥、休斯顿等中部城市。如果你的静态 IP 在纽约（美东）或洛杉矶（美西），可以把 `compose.yaml` 里的 `TZ` 改成 `America/New_York` 或 `America/Los_Angeles`（三处 `TZ` 一起改），同时干净登录浏览器和 Windows 临时时区也改成对应的地区，保持一致更自然。

**问：Claude Code 在容器里老提示权限不足或自动更新失败？**
沙箱里 Claude 是用普通用户 `uid=10002` 运行的，且预置了 `settings.json` 关闭自动更新，防止后台悄悄升级版本或尝试写系统目录触发异常。你的工作代码放在 `/workspace` 下是有读写权限的；如果某个项目需要特定的依赖编译工具，可以在 `build/Dockerfile.claude` 里加上安装包后重新运行 `Build-Sandbox.ps1`。

**问：我能自己改 `.ps1` 脚本里面的文字（比如改成中文提示）吗？**
别往 `.ps1` 文件里直接写中文。Windows 自带的 PowerShell 5.1 如果读到没有 BOM 的 UTF-8 中文脚本，会按本地编码误读成乱码甚至语法报错。所以所有脚本都保持纯英文 ASCII，中文说明只放在 README 里；中文路径、中文隧道网卡名统一写进 `.env`（`.env` 是明确按 UTF-8 读的，放中文完全没问题）。

**问：看门狗一直跑着费不费电脑资源？**
几乎不费。它就是个每 10 秒醒来查一下状态的小循环，平常每 5~10 秒睡一次觉，内存占用几 MB 级别，不影响你打游戏或干活。

**问：GitHub 上不是有官方防火墙脚本和现成的沙箱方案吗，为啥还要自己搞这个？**
我们动手前专门查过并对比过这三个主流方案，确实都不太贴合“固定一个独享静态 IP + 掉线绝不直连 + 初始不带账号身份”这几个要求：
- **Claude Code 官方 `.devcontainer/init-firewall.sh`**（[anthropics/claude-code](https://github.com/anthropics/claude-code)）：它在**同一个容器里**自己装 `iptables` 白名单，要给容器开 `NET_ADMIN` 网络管理权限，并且是**直接连目标网站 IP** 出去，不走你的上游用户名密码代理。对我们来说，直连出去要么是家庭宽带 IP，要么是隧道节点 IP，唯独不是我们要固定住的独享 IP；而且容器自己有权限改防火墙，不如交给隔壁独立网关锁死来得放心。
- **官方 `sandbox-runtime`（`srt-proxy`）**（[anthropics/sandbox-runtime](https://github.com/anthropics/sandbox-runtime)）：它的上游父代理配置只支持 `Bearer` 令牌认证，不支持国内静态 ISP 代理普遍用的 `Basic` 账号密码认证；还要装 Node 22.12+ 或 Bun 1.4.4+ 环境。我们直接用 HTTP `CONNECT` 透明转发，不解密 TLS 流量，网关上自己注入 Basic 密码。
- **社区 Squid 双容器方案**（比如 [MyKEms/claude-code-sandbox](https://github.com/MyKEms/claude-code-sandbox)）：思路跟我们最像，但它的 Squid 默认直连目标网站 IP（没强制全走上游固定父代理），网关自身也没有“只准去这一个上游 IP:端口”的 iptables 铁律，而且有的配置会把宿主机的 SSH 密钥、本机 `~/.claude` 或 `ANTHROPIC_API_KEY` 挂进去。
另外我们借鉴了 Squid 长连接的做法：把网关代理的空闲超时设到了 **3600 秒（1 小时）**。这样模型长时间思考、或者跑一个几分钟不出字的命令时，连接不会因为 2 分钟没数据而被半路掐掉。

---

## 10. 文件目录说明

```text
.
├── OneClick-Setup.cmd           # 【双击 1】首次安装引导（调 scripts/OneClick-Setup.ps1）
├── Start-Claude.cmd             # 【双击 2】一键体检启动并进入 Claude（调 scripts/OneClick-Start.ps1）
├── Stop-Claude.cmd              # 【双击 3】一键停止两个容器
├── Backup-Sandbox.cmd           # 【双击加分】AES-256 加密打包配置与登录态（第 12.1 节）
├── Restore-Sandbox.cmd          # 【双击加分】还原加密备份（支持把 .7z 拖上去）（第 12.1 节）
├── Open-Login-Browser.cmd       # 【双击加分】一键打开干净 OAuth 登录专用 Chrome 窗口（第 12.2 节）
├── Doctor.cmd                   # 【双击加分】一键生成自动脱敏体检单（第 12.3 节）
├── LICENSE                      # MIT 开源协议
├── .env.example                 # 参数配置模板（复制成 .env 填你自己的值）
├── .gitattributes               # 强制 *.sh/*.py 用 LF、*.ps1/*.cmd 用 CRLF，防止 Windows 换行坑
├── .gitignore                   # 忽略 .env、密码、backups/、private-backup*、锁、日志、workspace 等
├── compose.yaml                 # 双容器配置：内网隔离、非 root 运行、只读文件系统、美式时区语言
├── backups/                     # 运行时自动创建的加密备份存放目录（被 git 忽略，不在仓库里）
├── docs/
│   ├── Registration-Pro-Remote.zh-CN.md # 懒人全流程手册：干净注册 → iOS 内购 Pro → OAuth → 手机遥控
│   └── Registration-Pro-Remote.md       # English version of the end-to-end walkthrough
├── build/
│   ├── Dockerfile.claude        # 业务镜像：Debian slim + en_US.UTF-8 + America/Chicago + 官方二进制
│   ├── Dockerfile.gateway       # 网关镜像：Python3 + iptables + curl + CA 证书
│   ├── gateway_entry.sh         # 启动时按 .env 配 iptables 出站白名单，再启动代理
│   ├── gateway_proxy.py         # 降权到 uid 10001 的 HTTP CONNECT 代理，只连上游 IP 并注入 Basic 认证
│   └── settings.json            # 预置 Claude 设置：关闭自动更新
├── scripts/
│   ├── Common.ps1               # 公共函数：按 UTF-8 读 .env、拉起 Docker、7-Zip 定位与加密支持
│   ├── OneClick-Setup.ps1       # 一键安装引导主逻辑（已有配置默认不覆盖，重配先备份）
│   ├── OneClick-Start.ps1       # 一键启动主逻辑（通不过检查绝不打开 Claude；可选 -SkipEnter 只启动不进窗口）
│   ├── Fetch-ClaudeBinary.ps1   # 下载官方二进制和清单，纯 .NET 核对 SHA-256 与字节数
│   ├── Build-Sandbox.ps1        # 构建镜像 + 镜像层密码残留扫描 + 断网自检
│   ├── Start-Sandbox.ps1        # 底层硬门验收启动脚本（所有启动都绕不开它）
│   ├── Stop-Sandbox.ps1         # 停止两个容器（保留 workspace 和配置卷）
│   ├── Enter-Claude.ps1         # 进入运行中的容器跑交互式 claude
│   ├── Watchdog.ps1             # 宿主机看门狗主循环（隧道、出口 IP 防误杀复核、健康接口三重巡检）
│   ├── Install-Watchdog.ps1     # 注册 SYSTEM 开机自启计划任务
│   ├── Recover-Sandbox.ps1      # 验证隧道和出口 IP 都干净后才清锁并重新验收启动
│   ├── Backup-Sandbox.ps1       # 导出配置卷 + 7-Zip AES-256 加密（连文件名单一起加密）
│   ├── Restore-Sandbox.ps1      # 解密校验 + 旧文件安全备份 + 配置卷还原 + 自动全套验收
│   ├── Start-CleanLoginBrowser.ps1 # 独立配置目录 + 强制代理 + WebRTC 限制的登录专用浏览器（支持 -UseLocalRelay）
│   ├── Start-LocalProxyRelay.ps1  # 本地回环认证中转：自动注入代理认证头，免 407 弹窗、免代理插件
│   └── Doctor.ps1               # 只读采集状态并多重脱敏生成纯文本体检单
└── secrets/
    └── nm_auth.example.txt      # 凭据文件格式示例（单行 username:password）
```

---

## 11. 实话实说的局限与日常卫生习惯

再好的网络隔离也替代不了好的使用习惯，下面几点请务必知道：

1. **本沙箱不隐藏浏览器指纹以外的账号历史问题**：如果你这个 Claude 账号以前已经在乱跳的 IP 上注册或登录过，历史记录本身在 Anthropic 那边已经存在，本工具只能保证**从今往后**的流量都干净固定，没法抹掉过去。
2. **支付和充值渠道同样关键**：订阅付款尽量用干净稳定的渠道（比如美区 Apple ID 官方内购），不要频繁更换付款国家或找风险代充——很多封号其实出在支付端风控，而不是 IP。
3. **不要把 `workspace` 当成绝对保险箱**：挂载目录 `./workspace` 是双向读写的，你在宿主机放进去的代码、密钥文件，容器里的程序都能读到。所以**千万别把包含生产服务器密钥、私钥或其他账号密码的文件丢进 `./workspace`**。
4. **浏览器体检页别偷懒**：每次准备登录或授权前，在干净浏览器里先打开 `https://api.ipify.org` 或 `https://claude.ai/cdn-cgi/trace` 扫一眼，确认 IP 真的是固定那个，比事后被封号再排查省事一百倍。
5. **手动直改容器网络配置有风险**：别为了让某个软件"能上网"去手动给业务容器加外网路由或 `NET_ADMIN` 权限，那样等于在防漏墙上凿了个洞。

---

## 12. 附加工具：加密备份与还原、干净登录浏览器、脱敏体检单

除了核心沙箱，仓库还附带了三个实用小工具，入口都是仓库根目录的双击 `.cmd` 文件：

- `Backup-Sandbox.cmd`：加密备份
- `Restore-Sandbox.cmd`：还原备份
- `Open-Login-Browser.cmd`：干净 OAuth 登录浏览器
- `Doctor.cmd`：脱敏体检单

### 12.1 换电脑 / 重装前的加密备份与还原

**备份（`Backup-Sandbox.cmd`）**：

1. 双击后脚本会提示你输入一个**加密密码**（输入时屏幕不显示字符），请自己记牢——用的是 **7-Zip AES-256 加密**，连压缩包里的文件名单一起加密（`-mhe=on`），没有密码别人连里面有什么文件都看不到。
2. 打包内容包含：
   - `.env` 配置；
   - `secrets/nm_auth.txt` 代理凭据；
   - Docker 命名卷 `cc-claude-config`（里面装着你的 Claude 登录凭据、配置和会话记录）。
3. **不会打包** `./workspace` 里的项目代码（项目代码建议你自己用 Git 或网盘单独同步，备份包也不会塞进几百 MB 的 node_modules）。
4. 生成文件保存在仓库的 `backups/` 目录下，文件名带时间戳（如 `claude-sandbox-backup-20261228-153000.7z`）。`backups/` 和 `private-backup*` 都已写进 `.gitignore`，**正常 git 提交永远不会把它们推上 GitHub**，但你自己也别手动把 `.7z` 传去公开网盘。

**还原（`Restore-Sandbox.cmd`）**：

1. 在新电脑上按第 3 节装好同一仓库，先跑通隧道客户端。
2. 双击 `Restore-Sandbox.cmd`（或者直接把 `.7z` 文件拖到 `Restore-Sandbox.cmd` 图标上松开）。
3. 输入备份时设置的加密密码，脚本会：
   - 在解压前先检查压缩包完整性（密码不对直接报错，不动现有数据）；
   - 还原前把新电脑上现有的 `.env` 和 `nm_auth.txt` 备份一份带时间戳的副本（`.env.bak-*`），不会无声覆盖；
   - 把 `nm_auth.txt` 权限重新锁死为“当前用户 + SYSTEM 可读”，并自动试读一次确认不会把你自己锁在门外。
   - 导入配置卷，然后自动调用底层验收脚本做**全套匿名体检**（直连必须失败、出口 IP 必须等于 `EXPECTED_EXIT_IP` 等）。

**还原完如果提示黄字 `[WARN]` 是什么意思？**
说明老电脑备份里的 `DOCKER_EXE`（Docker 程序路径）或 `UNDERLAY_ADAPTER_NAME`（隧道网卡名）在新电脑上对不上号。
- 文件和数据其实已经还原成功了，别慌。
- 打开仓库根目录的 `.env`（用记事本打开就行），对照新电脑改两处：`UNDERLAY_ADAPTER_NAME` 改成新电脑 `Get-NetAdapter` 查到的隧道网卡名，`DOCKER_EXE` 改成新电脑 `docker.exe` 的真实路径。
- 保存后双击 `Start-Claude.cmd` 重新体检启动即可。
- 如果最后自动体检没过、产生了隔离锁 `QUARANTINE.lock`，也别慌，多半是还原时隧道还没连好。把隧道连好再双击一次 `Start-Claude.cmd` 就会自动恢复。

---

### 12.2 一键干净 OAuth 登录浏览器（`Open-Login-Browser.cmd`）

第 4 节讲过：Claude 的授权链接是在你 Windows 的浏览器里打开的，直接用平时的中文 Chrome 打开，就会带着家庭宽带 IP 和中文语言去碰你的账号。

双击 `Open-Login-Browser.cmd`，比手动配代理插件省事很多：

1. **它会自动做什么：**
   - 找本机 Chrome（默认路径下的 Chrome；找不到会提示你先装 Chrome）；
   - 在仓库**外面**建一个专门的干净配置目录：`C:\Users\<你的用户名>\AppData\Local\ClaudeSandboxLoginProfile`（里面没有任何你的历史书签、Cookie，也不会被 git 看到）；
   - 强制这个浏览器走 `.env` 里配的上游固定 IP 代理（密码**不写**在命令行里，同电脑别的软件读进程列表也看不到你的密码）；
   - 带上 `--lang=en-US` 英文参数，关掉 WebRTC 的非代理 UDP 外连（防 WebRTC 泄露真实 IP）；
   - 带上 `--accept-lang="en-US,en;q=0.9"`，并自动打开第一个页面 `https://api.ipify.org` 让你核对 IP（可用 `-Url` 指定打开其他自检页，如 Claude 官方 `https://claude.ai/cdn-cgi/trace`）。
2. **你接下来手动做这几步：**
   - **弹代理认证框时**：Chrome 可能会弹一个小窗口让你输代理用户名和密码——**这里输的是你买代理商家的账号密码，不是 Claude 账号密码！**
   - **看第一页显示的 IP**：确认网页里显示的那串 IP **跟你的固定 IP（`EXPECTED_EXIT_IP`）一模一样**，不一样就千万别往下登录！
   - **时区问题（说句实在话）**：容器里面的时区我们固定成了美国达拉斯（`America/Chicago`），但 **Windows 桌面上的 Chrome 读的是 Windows 系统时钟的时区**。只要你的 Windows 还挂着北京时间（UTC+8），网页 JS 查到的时区就还是 UTC+8。脚本为了安全**不会偷偷帮你改系统时区**。如果你很在意时区跟 IP 完全一致，可以临时手动改一下：
     - 右键任务栏右下角时间 → “调整日期/时间” → 关掉“自动设置时区” → 时区选 **`(UTC-06:00) 中部时间（美国和加拿大）`**；
     - 在干净浏览器里把 OAuth 登录授权做完、把验证码粘回沙箱黑框；
     - 关掉这个干净浏览器窗口，再把 Windows 时区改回 **`(UTC+08:00) 北京`**（改回后把“自动设置时区”打开也行）。
   - **只在这个窗口里干一件事**：只拿它打开 Claude 的 OAuth 授权链接，别拿它刷 YouTube、逛淘宝或登你的私人邮箱。授权完确认沙箱里 `claude auth status` 显示已登录后，把这个窗口关掉就行。平时跑 Claude 是在容器里跑的，不依赖这个浏览器开着。

**推荐进阶用法：加 `-UseLocalRelay`（免弹密码框、免装任何代理插件）**

有些上游 HTTP 代理对不带认证的 `CONNECT` 请求不回标准 `407` 密码弹窗、直接断开连接，导致 Chrome 只报 `Network error`。加上 `-UseLocalRelay` 后，脚本会自动在本地回环 `127.0.0.1:18081` 拉起 `Start-LocalProxyRelay.ps1`：它从 `.env` 读取上游 IP/端口、从 `secrets/nm_auth.txt` 读取账号密码并自动注入认证头，Chrome 只需连本机回环地址——**密码不进命令行、不弹密码窗、不用装 SwitchyOmega 插件**，默认只监听 `127.0.0.1` 外部局域网连不到。在仓库根目录 PowerShell 里运行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Start-CleanLoginBrowser.ps1" -UseLocalRelay -Url "https://claude.ai/cdn-cgi/trace"
# 或者：.\Open-Login-Browser.cmd -UseLocalRelay
```

---

### 12.3 一键脱敏体检单（`Doctor.cmd`）

遇到毛病想找人帮忙看，最头疼的就是贴日志怕暴露 IP 密码，或者自己抓一堆命令又抓不全。双击 `Doctor.cmd` 就行：

- **100% 只读**：不启动也不停止容器、不改 `.env`、不改网络设置、不输出容器环境变量列表（防止你手工塞进容器的 Key 被打印出来）。
- **它采集什么**：Windows 版本、CPU 与虚拟化状态（连 Hyper-V 开启后的 `HypervisorPresent` 也一并判断，不会误报未开虚拟化）、WSL 状态与版本、Docker 与 Compose 版本、`.env` 必填项是否存在（只看有没有，不打印具体值）、隧道网卡状态与路由归属、Windows `ProxyEnable` 注册表值、`nm_auth.txt` 格式与权限（用户名打码）、`QUARANTINE.lock` 锁状态与脱敏原因、看门狗计划任务状态和最近 15 行看门狗日志、容器运行状态/用户/网络模式/只读与特权标志（绝不打印 env）、挂载网络与 `Internal` 标记、容器内默认路由数量（预期 0）、容器 `TZ`/`LANG`/`LC_ALL`。
- **多重自动脱敏保护**：
  - 所有 IPv4 地址统一打码成 `x.x.*.*`（只保留前两段）；
  - 代理密码、完整 `用户:密码` 串、完整上游 IP 和预期出口 IP、你的 Windows 用户名、电脑名、旧日志里出现的隧道/运营商品牌名、所有非 ASCII 字符（比如中文网卡名）统一替换成 `<...>` 占位符；
  - **写文件前的最后硬门**：如果最终文本里还能匹配到完整密码或完整上游 IP，脚本直接报错拒绝生成文件，绝不把带密码的报告交给你。
- 生成的纯文本文件默认放在 `backups/doctor-时间戳.txt`（同样被 `.gitignore` 忽略），你可以直接复制内容发给朋友或贴到 Issue 里求助。

### 12.4 开源协议与仓库防泄露保护

- 本项目采用 **MIT License** 开源，可自由使用、修改和分发（详见 `LICENSE` 文件），请同时遵守 Anthropic 等 AI 服务商各自的使用条款。
- `.gitignore` 已经默认排除了所有常见敏感文件和运行产物：`.env`、`.env.bak*`、`secrets/nm_auth.txt`、`backups/`、`private-backup*`、`QUARANTINE.lock`、`logs/`、`workspace/` 等，防止你正常 `git add .` 时把账号密码或工作代码提交进公开仓库。
- 仓库自带一个 `.githooks` 或 CI 防误提交检查（如已配置），但你每次往公开仓库推送前，最好还是养成习惯看一眼 `git status` 和 `git diff --cached`，确认里面只有你想公开的文件。
