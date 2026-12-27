# Claude Code 固定 IP 防封沙箱（在国内把 Claude 稳稳跑起来）

**简体中文** | [English](README.md)

一句话说清这个仓库是干嘛的：**让你在中国大陆也能正常用官方正版 Claude Code，同时尽量别因为网络和环境问题被官方风控盯上、把号“抬”了。**

这里的“被抬”，就是大家平时说的号被风控盯上：用着用着弹验证、提示异常、限流，严重的直接封号。我们自己平时也在用，所以把踩过的坑都填平了，连一键脚本也给你写好了。

顺带说一句：**这个笼子虽然是为了 Claude Code 搭的，但装别的 AI 工具也一样好用。** Codex CLI、Gemini CLI、Aider 这类命令行 AI 都能直接放进同一个“固定 IP 防直连房间”里跑，具体怎么放后面第 5 节专门写了。

> 先说一句大实话：没有任何办法能保证 100% 不封号。Claude 官方从不公开自己的风控打分表，最后还要看你的账号是怎么来的、用什么卡充的值、平时怎么用。这套沙箱管的是**网络和运行环境**这一大块：让 Claude 看到的你永远是一个固定、干净、稳定的美国网络环境，并且隧道一断就宁可断网也绝不直连暴露国内真实 IP。环境这块稳了，号才不容易莫名其妙出事。

---

## 1. 为什么在国内直连或用普通梯子跑 Claude 容易“被抬”？

很多人号用着用着没了，真不一定是干了什么违规操作，而是下面这几个坑踩中了：

1. **IP 到处乱跳，像人一会儿在美国一会儿在东南亚**
   普通机场或很多代理默认是自动选节点、负载均衡。今天这个节点出口是洛杉矶，明天换成另一个州的机房，过半小时网络一抖又换了个国家。你人坐在国内没动，账号背后却像在全球“瞬移”。换得多了，风控很容易判定账号被盗或多人共享。

2. **一大堆人挤同一个出口 IP，“一人生病全家吃药”**
   便宜或公共节点后面可能同时挂着几百上千个人。里面只要有几个号做批量注册、盗刷或者疯狂滥用，这个 IP 在官方眼里就脏了。你跟别人合租一个“门牌号”，别人违规你也跟着受牵连。所以想要稳，最好用**独享的静态固定 IP**（一个人用、长期不变的那种）。

3. **梯子一抖，请求直接拿你家里的宽带真实 IP 发出去了（最伤）**
   这是最常见的“破功”现场：代理软件卡了、断了，或者某个连接没走代理，Claude 客户端重试时直接连国内公网出口。Anthropic 服务器突然看到一个中国大陆家庭宽带的 IP 在调接口，前面装得再像美国也没用，一暴露一个准。

4. **跨境明文代理卡断，拼命重连看着就像异常程序**
   很多海外独享静态 IP 给的是**明文 HTTP / SOCKS5 端口**（端口外面没有 TLS 加密层）。我们实测过：国内宽带直连这种端口，发个小请求测一下能通，但一跑大文件下载或者 Claude 流式长回答，大包流走到半路就被跨境链路掐断（TCP Reset）。断了客户端就疯狂重连，又卡又容易触发异常行为判断。

5. **IP 在美国，电脑却满嘴中文、挂中国时区**
   代理 IP 在得克萨斯州，结果容器里语言是 `zh-CN`、时区是中国时间、主机名带着你电脑的中文拼音。这些细节单独看不一定直接封号，但凑在一起就是个明显的矛盾信号。顺手收拾干净没坏处。

这套沙箱就是对着这五条痛点去设计的。

---

## 2. 它具体是怎么护住你的？（说人话版）

你不用看懂 Linux 网络也能用，只要知道我们给它上了**四道保险**：

- **第一道：Claude 待的“房间”本身没有出门的路。**
  运行 Claude Code 的业务容器（`cc-claude`）放在一个 Docker `internal: true` 内网里，**路由表里连默认网关都没有**。就算它在里面跑代码时想绕过代理直接联网（比如 `unset HTTP_PROXY`），数据包也根本发不到外网。我们还每次启动都会实测“去掉代理直连 `1.1.1.1` 必须失败”来验证这一点。
- **第二道：唯一的大门只通向你买的那一个固定 IP。**
  业务容器要出去，必须经过隔壁的网关容器（`cc-netgw`）。这个网关自己也上了锁：用 Linux `iptables` 防火墙把出口全封死，**只允许连你配置的上游代理 `IP:端口`**。你的代理账号密码也只放在网关里，Claude 进程看不到密码，甚至看不到真实上游 IP 和端口。
- **第三道：Windows 宿主机上站着一个关不掉的“保安”（看门狗）。**
  看门狗是一个 Windows 开机自启的计划任务（`ClaudeSandboxWatchdog`，用系统最高权限 SYSTEM 跑），它不在容器里，所以 Claude 无论如何也杀不掉它。它每隔几秒就检查：隧道网卡还好吗？去上游代理的路是不是走隧道？查到的出口 IP 跟你的固定 IP 一字不差吗？官方 API 通吗？
  **只要不对劲，它立刻写一个隔离锁 `QUARANTINE.lock`，并在几秒内停掉 Claude 容器**。这里有个细节我们专门调过：查出口 IP 的第三方网站偶尔会自己抽风返回网页报错，所以**查到真实的“另一个 IP”时立刻拉闸；只是查询超时或返回乱码时，隔 3 秒再查一次，连续 3 次都拿不到正常 IP 才拉闸**——既不让 IP 真漂移漏过去，也不让查 IP 的网站替你背锅停掉跑了一半的活。 锁没解开之前，你就算手动去启动容器，它也会马上给你按停——哪怕隧道后来又自己连上了，它也不自动放行，必须你确认链路没问题再恢复。这就彻底堵死了“网络半通不通时悄悄用错 IP 跑任务”。
- **第四道：容器里布置成一套干净的美国英文桌面。**
  里面是 `en_US.UTF-8` 英文环境、`America/Chicago`（美国达拉斯）时区、12 小时 AM/PM 时间显示、普通英文主机名 `desktop-us01`，关掉了自动更新（防止它偷偷换掉我们核对过哈希的官方原版程序）。注意：**这只是改容器里面，不会动你 Windows 电脑本身的中文界面和时间显示。**

还有前面第 4 点提到的明文跨境代理卡断问题，我们的解法是**两层配合**：

```text
[ 你的 Windows 电脑 ]
   |
   |  底层先走一层加密隧道（翻墙客户端开 TUN 模式，网卡名填进 .env）
   v
[ 把发往上游固定代理 IP 的明文连接加密运出国 ]  <-- 隧道只当“运输工”
   |
   v
[ 上游独享静态代理 IP:端口 ]（负责用户名密码认证）
   |
   v
[ Anthropic / 互联网 ]  <-- 对方看到的永远是这个独享固定 IP，不是隧道节点 IP
```

隧道只负责把路修通、不让运营商重置明文连接；真正面对 Anthropic 的，始终是你那一个固定的独享 IP。`Start-Sandbox.ps1` 和看门狗都会死磕一件事：查到的出口 IP **必须跟 `.env` 里的 `EXPECTED_EXIT_IP` 一模一样**，差一个字符都拒绝启动或直接拉闸。

---

## 3. 懒人第一次装：先看准备清单，再用一键脚本

如果你不想一行行敲命令，仓库根目录给你准备了三个**双击就能运行**的 Windows 批处理文件：

| 双击哪个文件 | 什么时候用 | 它会替你干什么 |
| --- | --- | --- |
| **`OneClick-Setup.cmd`** | **这辈子只跑一次的首次安装** | 一步步引导你填参数和密码 → 下载 Claude 官方原版程序并核对哈希 → 构建两个镜像 → 装系统看门狗 → 做第一次全套联网体检 |
| **`Start-Claude.cmd`** | **以后每次要用 Claude 时双击** | 自动叫醒 Docker Desktop → 检查隧道和固定 IP → 全套安全验收（不过绝不打开 Claude）→ 弹出一个新黑框直接进入 Claude |
| **`Stop-Claude.cmd`** | **用完想关掉省资源时双击** | 干净停掉两个容器。你的工作文件（`workspace`）和 Claude 登录配置都会留着，下次接着用 |

### 3.1 开始前，确认这几样东西已经就位

1. **Windows 10 / 11 64 位电脑**，BIOS 里开了 **VT-x 虚拟化**（Intel 叫 `Intel Virtualization Technology`，AMD 叫 SVM；注意不是 VT-d）。改完按 F10 保存并正常热重启即可。
2. **现代版 WSL 2**。用管理员身份打开 PowerShell（开始菜单右键 Windows PowerShell (管理员)），跑这两行：
   ```powershell
   wsl --update --web-download
   wsl --set-default-version 2
   ```
   跑完重启一次电脑。如果老 Win10 报 `WSL update required` 或 `wsl --version` 不认识，基本就是系统自带老版 WSL 的问题，上面这两条命令就是专门治它的。
3. **Docker Desktop** 已安装（WSL2 后端）。装 C 盘还是别的盘都行，比如装 D 盘可以用官方安装器：
   ```powershell
   # 示例（安装目录和虚拟磁盘位置可按需修改）：
   # "Docker Desktop Installer.exe" install --quiet --installation-dir="D:\Apps\Docker" --wsl-default-data-root="D:\Apps\Docker\wsl" --backend=wsl-2
   ```
   第一次先手动打开 Docker Desktop 让它初始化好（任务栏小鲸鱼图标不动了再点）。建议给 Docker 分 4 核 CPU、6GB 内存左右。
4. **一个独享静态 IP 的代理**，要支持 HTTP `CONNECT` 和 `用户名:密码` 认证（Basic Auth）。买的时候看清楚是“独享静态 IP / Static ISP / Dedicated IP”，别买成动态轮换或多人共享池。记好四样东西：**IP、端口、用户名、密码**。
5. **一个能开 TUN 模式的隧道客户端**（就是你的加密梯子客户端），用来在前面说的明文跨境链路上包一层加密。连接**美国节点**（直连/全局或规则能覆盖上游代理 IP 的模式），并**开启 TUN 模式**。

把仓库代码下载下来，解压到**一个简单、短、不带特殊符号的英文路径**（强烈推荐 `D:\claude-sandbox` 这种），别解压到很深的“桌面\新建文件夹 (1)\最终版”里。如果会 git，直接：

```powershell
git clone https://github.com/wwwycj/claude-code-fixed-ip-sandbox.git D:\claude-sandbox
```

### 3.2 第一次安装：双击 `OneClick-Setup.cmd`

双击它之后会出现一个黑框，屏幕可能弹一次系统的 **UAC 蓝色弹窗（“是否允许此应用对你的设备进行更改”）**，点**“是”**（因为看门狗要用 SYSTEM 权限注册开机任务）。

它会先列出你电脑现在的网卡列表让你挑隧道网卡名，然后问 5 个问题。下面这张表告诉你每句英文在问啥、该怎么填：

| 屏幕上显示的英文 | 它在问什么 | 你怎么填（举例） |
| --- | --- | --- |
| `1. Upstream static proxy IPv4 address` | 你买的独享代理的 IP 是多少？ | 填代理商家给你的数字 IP，比如 `203.0.113.10`（这只是文档示例 IP，必须换你自己的） |
| `2. Upstream proxy port [default 48112]` | 代理端口是多少？ | 商家给啥填啥；直接回车就用默认的 `48112` |
| `3. Expected exit IP seen by websites [default ...]` | 网站最后看到的出口 IP 应该是多少？ | 独享静态 IP 一般直接**回车**就行（跟第 1 个一样）。除非商家明说入口和出口 IP 不同，那填实际出口 IP |
| `4. Underlay TUN adapter Name...` | 你的隧道网卡叫什么名字？ | 照屏幕上方的网卡表 `Name` 那一列**一字不差地抄**（中文名也能填，后面统一按 UTF-8 读写） |
| `5. docker.exe path [default ...]` | Docker 的命令行程序在哪？ | 一般它自己已经猜对了，直接**回车** |
| `Proxy username` | 代理用户名 | 输入商家给的用户名，回车 |
| `Proxy password (hidden while typing)` | 代理密码 | **输入时屏幕上什么都不会显示（连星号都没有），这是正常的安全设定**，你只管打字（或 Ctrl+V 粘贴后右键确认）回车即可 |

填完之后你就可以去喝口水了，它会自动往下跑：
1. 把 `.env` 写到本地，把 `secrets\nm_auth.txt` 写到本地并锁权限（只有你自己和 SYSTEM 能读）。这两个文件都已经写在 `.gitignore` 里，**永远不会被 git 提交上去**。
2. 自动检查/启动 Docker Desktop。
3. 从 Claude 官方源 `downloads.claude.ai` 下载原版 Linux 程序（约 326 MB），**严格核对官方 SHA-256 和精确字节数**，对不上就报错停下来。
4. 构建网关和 Claude 两个镜像。构建时账号密码通过临时内存秘密挂载，用完立刻删，最后还会扫镜像历史记录确认密码零残留。
5. 安装好 SYSTEM 看门狗，跑第一次完整匿名验收。

> 如果你之前已经手动配好了 `.env` 和密码文件，再双击 `OneClick-Setup.cmd` 它会自动识别出来，不会重问也不会覆盖，直接接着做后面的步骤。真想重新填一遍，在 PowerShell 里带 `-Reconfigure` 参数运行它就行，旧 `.env` 也会先备份成 `.env.bak_日期时间`（同样被 `.gitignore` 忽略，不会误传）。

如果下载官方程序那步卡住了，先确认你的隧道客户端连着且开着 TUN；还不通就看看后面的手动第 4 步，用代理账号密码下载。

### 3.3 以后每天怎么用：双击 `Start-Claude.cmd`

以后每次要用 Claude，顺序就两步，**顺序千万别反**：

1. **先把隧道客户端连好**（美国节点，TUN 开着）。Docker Desktop 忘了开没关系，脚本会自己叫醒它，等它准备好（最多等 150 秒）。
2. **双击 `Start-Claude.cmd`**。

它会先跑一遍全身体检：隧道网卡在不在线、去代理的路是不是走隧道、网关查出来的出口 IP 是不是你那个固定 IP、业务容器绕开代理直连外网是不是**必定失败**、官方接口通不通、系统时区和语言对不对、看门狗在不在值班。

- **全部通过时**：你会看到一行绿字：
  `ANONYMOUS SANDBOX ACCEPTANCE PASSED`
  然后**它会自动弹出一个新的 PowerShell 黑框进入 Claude Code**，原来的一键启动窗口等 3 秒自己关掉。你就直接在新窗口里正常用 `claude` 就行。
- **没通过时**：看到红字 **`BLOCKED - Claude was NOT started`**，先别慌，也别觉得电脑坏了。**这恰恰说明保护机制在救命**——它发现网络不够干净，宁可不让你上，也不拿你的号去冒险。下面它列了 3 条检查点，照着查完修好再双击一次就行。

> 想给桌面建快捷方式？右键 `Start-Claude.cmd` → 发送到 → 桌面快捷方式，以后在桌面上双击就行，不碍事。

### 3.4 黑框里常见英文提示对照（看不懂英文也不怕）

脚本都是纯英文写的，这样 Windows 自带老版本 PowerShell 才不会乱码。给你把常见句子翻译成人话：

| 屏幕上的提示 | 人话意思 | 你要做什么 |
| --- | --- | --- |
| `ANONYMOUS SANDBOX ACCEPTANCE PASSED` | 体检全部通过！出口固定 IP 正确，绕过代理直连外网已被封死 | 放心用，后面会自动打开 Claude |
| `Setup script finished with exit code 0` | 一键安装全部成功完成 | 以后双击 `Start-Claude.cmd` 就行 |
| `[INFO] Docker daemon not ready. Launching Docker Desktop...` | Docker 还在睡觉，正在帮你打开它 | 等几十秒到两分钟，不用点别的东西 |
| `Underlay tunnel adapter '...' is not Up` | 你的隧道网卡没连上（名字跟你填的对不上，或者梯子没开 TUN） | 打开隧道客户端连美国节点、开 TUN；名字不对就改 `.env` 里的 `UNDERLAY_ADAPTER_NAME` |
| `QUARANTINE.lock present. Running link verification...` | 检测到之前留过隔离锁，正在重新验证链路干不干净 | 不用手动删锁，链路真好的话它会自动开锁并继续启动 |
| `BLOCKED - Claude was NOT started` | 体检没过，为保护账号拒绝启动 Claude | 看下面 `Reason:` 那一行的原因，按 3 条提示排查 |
| `ABORT: Underlay TUN adapter ... route ... is not via that adapter` | 虽然梯子显示连着，但去上游代理 IP 的路被 Windows 分给了物理宽带网卡 | 在隧道客户端里断开重连，确认开的是 TUN 模式（不是只改了系统代理） |
| `Gateway local proxy did not confirm exact expected exit IP` | 网关连上游代理没成功，或者查回来的 IP 不是固定的那个 IP | 检查代理账号密码有没有填错（`user:password` 一行）、代理是不是过期了、商家是不是偷偷换了出口 IP |
| 看到 `curl: (7) Failed to connect to 1.1.1.1` 但最后显示 PASSED | 这是我们故意测试“不走代理直连”能不能通，结果连不上说明防直连有效 | 正常现象，不用管 |

### 3.5 不想用了怎么关？

双击 `Stop-Claude.cmd` 就行。两个容器停掉，镜像、你的 `workspace` 文件夹和登录信息都不会删。下次想用再双击 `Start-Claude.cmd`（记得先连隧道）。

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

这个仓库名字里虽然带了 Claude Code，但说白了，**它搭的是一个“带固定 IP 和防直连门锁的 Linux 房间”**。房间里装 Claude 能跑，装别的 AI 命令行工具也一样跑——因为这个笼子管的是“数据包从哪张网出去”，它根本不关心你用的是哪家的模型。

在动手前先记住四条通用规矩：

1. **代理变量已经配好了，但它是 HTTP 代理，不是 SOCKS5。** 业务容器里 `HTTP_PROXY` 和 `HTTPS_PROXY` 都指向 `http://172.31.240.2:18080`。现在主流的 AI CLI（Codex、Gemini CLI、Aider、OpenCode 这类基于 Node、Python 或 Rust 写的工具）一般都认这两个变量。注意**别自己加一句 `ALL_PROXY=socks5://...`**——网关只提供 HTTP 代理，写 socks5 反而连不上。
2. **先测好网络再输 Key。** 这条对所有 AI 一视同仁。别在代理还没通过体检时就把 OpenAI 或 Gemini 的 Key 塞进去用。
3. **健康探测地址 `HEALTH_CHECK_URL` 可换可不换。** 脚本和看门狗默认拿 `https://api.anthropic.com/v1/models` 当“探路石”：不带 Key 访问它，返回 `401` 就代表“已经通过你的固定 IP 摸到官方服务器门口了”。你就算只用 Codex 或 Gemini、根本不登 Claude，这个默认探针照样能帮你盯紧专线通不通。如果你更想探测自己服务商的接口，在 `.env` 里加一行 `HEALTH_CHECK_URL=你的接口地址` 就行，但注意**脚本目前认的“网络通”状态码是 `200`、`401`、`429`**，挑不带 Key 访问会返回这几个码之一的地址填；拿不准就保持默认当专线探针，最省心。
4. **想让看门狗帮你盯着进程，就把程序放进 `cc-claude` 这个容器里跑。** 看门狗拉闸时只负责停名叫 `cc-claude` 的容器。下面两种玩法里，玩法一就能完整吃到这个保护。

### 玩法一（最省心，推荐）：放进现有的 `cc-claude` 容器里跑

容器里默认带了 `bash`、`git`、`curl`、`python3`。有两件事要知道：默认**没装 Node.js / npm**；而且容器根目录是**只读**的，进去不能往系统目录 `apt install` 装软件（能写的只有 `/workspace` 工作目录、自己的配置卷和 `/tmp` 临时目录）。所以我们推荐“绿色解压、就地运行”的办法：

- **单文件 Linux 版程序**：很多 AI CLI 都提供免安装的 Linux x86_64 单文件二进制。在 Windows 上下载 **Linux 版**（别下成 Windows 的 `.exe`！），放进仓库下的 `workspace\` 文件夹（我们实测过 `/workspace` 允许执行程序）。确保沙箱已通过 `Start-Claude.cmd` 体检启动，然后在 PowerShell 里跑：

```powershell
$docker = "docker"  # 不在 PATH 就写 docker.exe 的完整路径
# 把 ./my-ai-cli 换成你放进 workspace 的实际文件名
& $docker exec -it -u 10002:10002 -w /workspace cc-claude ./my-ai-cli
```

  它跑在 `cc-claude` 里，天然继承现成的英文语言、美国时区和网关代理；一旦网络异常看门狗停掉 `cc-claude`，它也跟着一起停。

- **需要 Node.js / npm 的工具**：不用改系统，直接把官方 Linux 版 Node.js 压缩包（`node-vXX-linux-x64.tar.xz`）在 Windows 上解压好，把里面那整个文件夹里的内容放进 `workspace\node/`（路径对上就行）。然后在容器里直接用它的路径调用，并把 npm 全局目录指到 `/workspace` 下面：

```powershell
$docker = "docker"
# 先检查 node 能不能跑（路径名换成你实际的）
& $docker exec -it -u 10002:10002 -w /workspace cc-claude /workspace/node/bin/node --version
# 进入容器交互终端后再执行下面这几行，把 node 和 npm 加进当前会话（全局目录放可写目录）：
# export PATH=/workspace/node/bin:/workspace/.npm-global/bin:$PATH
# npm config set prefix /workspace/.npm-global
# npm install -g 你要装的工具包名
```

### 玩法二：单独给别的 AI 开一个“隔壁房间”（接在同一张内网上）

如果你不想动 `cc-claude`，也可以自己起一个兄弟容器。我们实测业务内网在 Docker 里的完整名字固定是 `claude-sandbox_cc_internal`（只要沙箱成功跑过一次 `Start-Claude.cmd` 这个内网就已经存在了）：

```powershell
$docker = "docker"  # 换成你 docker.exe 的实际路径
& $docker run -it --rm --name other-ai-box --network claude-sandbox_cc_internal `
  -e HTTP_PROXY=http://172.31.240.2:18080 -e HTTPS_PROXY=http://172.31.240.2:18080 `
  -e http_proxy=http://172.31.240.2:18080 -e https_proxy=http://172.31.240.2:18080 `
  -e NO_PROXY="" -e no_proxy="" `
  -e LANG=en_US.UTF-8 -e LC_ALL=en_US.UTF-8 -e TZ=America/Chicago `
  --read-only --tmpfs /tmp:rw,size=256m --cap-drop ALL `
  <你的镜像名> bash
```

用玩法二，有三句实在话得跟你说清楚：

- 只要它接在 `claude-sandbox_cc_internal`（内网本身没有默认网关）且代理变量指向网关、你自己别乱改网络配置，**防直连外网、必须走固定 IP 网关这两道网络底线照样有效**。
- 但是**看门狗只盯着名叫 `cc-claude` 的容器**：触发拉闸时它会停 `cc-claude` 并写隔离锁，**不会主动 `docker stop` 你这个 `other-ai-box`**。虽然内网没网关、网关又锁死了上游 IP（专线一断一样出不去），但少了“立刻把进程也停掉”这层主动保护。介意这一点就老老实实选玩法一。
- 命令里带了 `--rm`，容器一退出就会自动删掉，没挂载出来的临时文件会跟着没。想存代码或配置，自己加一个 `-v` 参数把 `workspace` 下的文件夹挂进去，别把密钥随手落在临时容器里。

---

## 6. 被拉闸了（出现隔离锁）怎么办？电脑重启了怎么办？

### 6.1 看到 `QUARANTINE.lock`，记住三句话：别慌、别手删锁、先查网

看门狗拉闸一般是因为：隧道掉了、出口 IP 变了、或者连续两次连不上健康探测接口。它停下来是为了保护号。

1. **看一眼原因**：去 `logs` 文件夹里找最新的 `watchdog-年月日.log` 文本文件，用记事本打开看最后几行：
   - 写 `Underlay lost` → 隧道网卡掉了或者路由没走隧道；
   - 写 `Exit IP mismatch` → 查出来的出口 IP 不对（代理那边出问题了或换 IP 了）；
   - 写 `Upstream/proxy unreachable` → 连续两次访问健康探测接口失败（上游代理卡了或不通）。
2. **把隧道重新连好**：在隧道客户端点“断开”，等几秒，再点“连接”（保持 TUN 模式、美国节点）。
3. **直接再双击一次 `Start-Claude.cmd` 就行**。它会看到锁，自动走恢复验证：先确认隧道网卡和路由没问题，再拉起网关实测出口 IP 一字不差，确认干净了才删掉锁、跑全套体检、启动 Claude。如果网还是坏的，它会拒绝开锁。

手动敲命令恢复也行（在仓库文件夹里打开 PowerShell）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Recover-Sandbox.ps1"
```

### 6.2 电脑重启之后会发生什么？

- 两个容器设的都是 `restart: "no"`，**重启电脑后它们不会自己偷偷启动**。
- 看门狗计划任务会随开机自动启动。没锁也没业务在跑时，它就安静待机；如果重启前留了锁没清，它会守着锁保证 Claude 起不来。
- 重启后照平时的顺序来就行：开隧道客户端（连好美国节点、开 TUN）→ **双击 `Start-Claude.cmd`**（它会自动帮你拉起 Docker Desktop 并验收启动）。

### 6.3 想知道看门狗是不是真管用？可以自己做个小测试（建议在还没登录账号前做）

1. **测试“锁没解开就不准起”**：手动建一个空的 `QUARANTINE.lock` 放在仓库根目录，然后试着启动容器 `docker start cc-claude`。大概 5 秒内看门狗就会把它停掉。测完双击 `Start-Claude.cmd` 自动恢复。
2. **测试“隧道一断就拉闸”**：在隧道客户端界面点“断开”。大约 10~20 秒内，业务容器就会被自动停掉并生成锁。重新连上隧道后双击 `Start-Claude.cmd` 恢复。
3. **测试“网关抖一下也会拦”**（**千万别在登录了账号、正在跑重要任务时做**）：运行 `docker restart cc-netgw`。网关重启期间如果探测连续失败（超出看门狗的复核次数），看门狗会停掉 `cc-claude` 并上锁。这也是为什么平时 Claude 正在干活时，你别手痒去重启网关容器。

---

## 7. 想不用一键脚本，手动一步步敲命令？看这里

一键脚本（`OneClick-Setup.ps1` / `OneClick-Start.ps1`）本质上就是在按顺序调用下面这些现成脚本，而且执行的是同一套硬门检查。你想完全掌握每一步，照着下面来就行。**下面所有命令都在仓库根目录打开 PowerShell 运行**（`powershell` 指的就是 Windows 自带的 `powershell.exe`，也就是 PowerShell 5.1）。

### 第 1 步：建 `.env` 填参数

```powershell
Copy-Item .env.example .env
notepad .env
```

把内容改成你自己的（`203.0.113.10` 是国际机构专门留给文档举例的假 IP，**必须换掉**）：

```ini
UPSTREAM_PROXY_IP=203.0.113.10
UPSTREAM_PROXY_PORT=48112
EXPECTED_EXIT_IP=203.0.113.10
UNDERLAY_ADAPTER_NAME=YourTunnelName
DOCKER_EXE=C:/Program Files/Docker/Docker/resources/bin/docker.exe
```

每个字段啥意思：

- `UPSTREAM_PROXY_IP`：你的独享上游代理 IPv4 地址。会传给网关容器写防火墙放行规则。
- `UPSTREAM_PROXY_PORT`：上游代理端口，默认 `48112`。
- `EXPECTED_EXIT_IP`：你希望网站看到的出口 IP。独享固定 IP 直接跟上面填一样；个别服务商入口和出口 IP 不一样时填实际出口 IP。
- `UNDERLAY_ADAPTER_NAME`：Windows 里隧道 TUN 网卡的名字。打开 PowerShell 跑 `Get-NetAdapter` 就能看到准确名字（中文名字也可以写这里，脚本会按 UTF-8 读，不会乱码）。
- `HEALTH_CHECK_URL`（可选，不写就用默认）：看门狗和验收脚本用来测专线通不通的网址，默认 `https://api.anthropic.com/v1/models`（返回 `401` 就算通）。不用 Claude 的人也可以照常用默认探针。
- `DOCKER_EXE`：`docker.exe` 的路径。Docker 默认装在 C 盘就写 `C:/Program Files/Docker/Docker/resources/bin/docker.exe`；已经在系统 PATH 里、终端敲 `docker` 能用的话写 `docker` 就行。

### 第 2 步：把代理账号密码存成文件并锁权限

在 PowerShell 里执行（把引号里的换成真实值，注意中间是英文冒号 `:`，不要带引号）：

```powershell
$Root = (Get-Location).Path
[System.IO.File]::WriteAllText("$Root\secrets\nm_auth.txt", "你的用户名:你的密码", (New-Object System.Text.UTF8Encoding($false)))
icacls "$Root\secrets\nm_auth.txt" /inheritance:r
icacls "$Root\secrets\nm_auth.txt" /grant:r "${env:USERNAME}:F" "SYSTEM:F"
```

> 小提醒：`${env:USERNAME}` 外面那对 `{}` 花括号千万别省。不写花括号的话，PowerShell 会把后面的 `:F` 一起当成变量名去查，查不到就展开成空字符串，结果把自己锁在文件外面。

不放心的话可以敲 `git status --ignored` 看一眼：`.env` 和 `secrets/nm_auth.txt` 应该在 `Ignored files`（已忽略文件）里面。

### 第 3 步：连上隧道，确认 Windows 系统代理是关的

1. 隧道客户端连上美国节点，打开 **TUN 模式**。
2. Windows 的“手动设置代理”（系统 HTTP 代理）保持**关闭**。因为有些隧道客户端一连上就帮你把系统代理开了，每次跑启动脚本我们都会自动把它设回 `ProxyEnable = 0`（防沙箱流量乱走系统代理绕弯子）。
3. 在 PowerShell 里核对路由（这几行不改任何设置，只查看）：

```powershell
Get-Content .env | ForEach-Object { if ($_ -match '^([^=]+)=(.*)$') { Set-Item -Path "Env:$($matches[1])" -Value $matches[2] } }
Get-NetAdapter -Name $env:UNDERLAY_ADAPTER_NAME
Find-NetRoute -RemoteIPAddress $env:UPSTREAM_PROXY_IP | Where-Object { $_.PSObject.Properties['NextHop'] } | Select-Object -First 1 InterfaceAlias, NextHop
```

要求：网卡 `Status` 是 `Up`，下面查出来的 `InterfaceAlias` 跟你的隧道网卡名一样。

> **实测踩过的坑**：有些 TUN 软件，如果你用 `Disable-NetAdapter` / `Enable-NetAdapter` 去禁用再启用它的虚拟网卡，虽然软件界面还显示“已连接”，但底层默认路由（比如 `198.18.0.x` 那段）就丢了！遇到这种情况别反复禁网卡，直接在客户端窗口里点“断开”→ 等几秒 → 点“连接”就好了。

### 第 4 步：下载 Claude 官方原版二进制并核对哈希

我们不从第三方镜像市场拉来路不明的打包镜像，直接从 Claude 官方发布源 `https://downloads.claude.ai/claude-code-releases` 拿 `linux-x64` 原版二进制，按官方清单核对 SHA-256 和文件大小（脚本用纯 .NET 计算哈希，不依赖 PowerShell 模块，PS 5.1 和 PS 7 混着调用也不会报错）：

```powershell
# 方式 A：宿主机挂着隧道能顺畅访问官方下载站时（一键脚本默认就是走这条）
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Fetch-ClaudeBinary.ps1"

# 方式 B：下载慢/连不上，需要直接通过上游 HTTP 代理下载时（会弹窗让你输代理账号密码，不写进命令行）
$cred = Get-Credential
$ip = ((Get-Content .env | Where-Object { $_ -like 'UPSTREAM_PROXY_IP=*' }) -replace 'UPSTREAM_PROXY_IP=','')
$port = ((Get-Content .env | Where-Object { $_ -like 'UPSTREAM_PROXY_PORT=*' }) -replace 'UPSTREAM_PROXY_PORT=','')
& ".\scripts\Fetch-ClaudeBinary.ps1" -ProxyUrl "http://$ip`:$port" -ProxyCredential $cred
```

下载完 `build\` 下会有 `claude-linux-x64`、`VERSION`、`manifest.json`（这几个也被 `.gitignore` 忽略）。以后只想校验文件没坏不重下，加 `-VerifyOnly`。

### 第 5 步：构建两个 Docker 镜像

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Build-Sandbox.ps1"
```

它会自动帮你处理这些细节：
- 把 `gateway_entry.sh` 转成 Linux 认识的 LF 换行（Windows 换行符会让 Linux 报 `bad interpreter`）。
- 构建时临时生成 `build\proxy.env` 给 `apt-get` 走代理下载软件包，通过 BuildKit `--secret` 挂载，用完**不管成败都立刻删掉**。
- 反过来扫两个镜像的历史层和默认环境变量，确认密码字符串零残留。
- 在**完全断网**（`--network none`）的临时容器里试跑 `claude --version` 和 `id`，确认二进制正常且运行用户是 `uid=10002(claude)`。

> 构建时如果卡在 `apt-get` 超时：跨境小包下载量大了偶尔会抽风。确认隧道全程连着，重新跑一遍上面这条命令就行，Docker 有缓存，前面已经成功的层不会重下。Dockerfile 里我们已经加了重试 5 次和限速参数。

### 第 6 步：安装看门狗（要用管理员 PowerShell 跑一次）

右键开始菜单 → 用管理员身份打开 PowerShell，执行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "D:\claude-sandbox\scripts\Install-Watchdog.ps1"
```

这只会注册一次：开机自启、SYSTEM 权限、固定调用系统 `powershell.exe`（以后换运行环境也不怕找不到程序）。

### 第 7 步：启动沙箱并跑完整匿名验收

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Start-Sandbox.ps1"
```

它做的事跟一键启动完全一样：先查锁和隧道路由，再单独起网关验出口 IP（最多等 15×2 秒），IP 不对直接停网关绝不碰业务容器；网关过了才拉起 `cc-claude` 跑全套验收（直连必须失败、IP 精确匹配、探测接口状态码是 `200`/`401`/`429`（`401` 表示还没登录但网络通了官方）、权限和挂载检查、英文环境和时区检查）。全部通过结果会写进 `logs\acceptance-latest.json`。

### 第 8 步：进入容器开始使用

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Enter-Claude.ps1"
```

这条要在真正的 PowerShell 窗口或 Windows Terminal 里跑（内部用了 `docker exec -it`）。进去之后：
- 当前目录 `/workspace` 对应 Windows 上的 `<仓库目录>\workspace\` 文件夹。要处理什么项目代码，提前拷进这个 `workspace` 文件夹里最方便。
- Claude 的配置存在 Docker 卷 `cc-claude-config`（`/home/claude/.claude`），重建容器不丢。
- 自动更新已经关了（`DISABLE_AUTOUPDATER=1`），保证里面永远是那个你亲手核对过哈希的官方原版二进制。想升级版本时手动重跑 `Fetch-ClaudeBinary.ps1` 和 `Build-Sandbox.ps1` 就行。

---

## 8. 想自己抽查验证？这几条命令眼见为实

```powershell
# 把路径换成你 docker.exe 的真实路径；在 PATH 里就直接 $docker = "docker"
$docker = "C:\Program Files\Docker\Docker\resources\bin\docker.exe"

# 1. 看业务容器出口 IP（必须是你独享的那个固定 IP）：
& $docker exec cc-claude curl -sS https://api.ipify.org

# 2. 看业务容器路由表（里面不应该有默认网关 00000000 出去）：
& $docker exec cc-claude cat /proc/net/route

# 3. 测试不走代理直连外网（预期超时或失败，能通才说明出事了）：
& $docker exec cc-claude sh -c 'env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy curl -v --max-time 5 http://1.1.1.1'

# 4. 看网关自己的出站防火墙规则（非回环只放行上游 IP:端口）：
& $docker exec cc-netgw iptables -S OUTPUT

# 5. 看网关代理进程身份（Python 进程 UID 是 10001 普通用户，不是 root）：
& $docker top cc-netgw

# 6. 看容器里的英文环境、美国时区和 12 小时制时间：
& $docker exec cc-claude sh -c 'hostname; locale; date; ls -l /etc/localtime'

# 7. 看业务容器全部环境变量（里面不应该有上游密码，也没有上游真实端口）：
& $docker exec cc-claude env
```

---

## 9. 懒人常见问题（FAQ）

**问：我不开底层隧道，直接让网关连上游固定 IP 行不行？**
看网络情况。如果你的宽带直连上游代理端口稳定、不掉线、大包不重置，可以在 `.env` 里把 `UNDERLAY_ADAPTER_NAME` 填成你物理网卡的名字（比如 `以太网` 或 `Ethernet`），脚本会照样检查去上游 IP 的路确实走那块物理网卡。但要注意：**填物理网卡时脚本只查路由归属，查不了链路有没有加密**；一旦直连不稳出现卡断重连，还是建议套 TUN 隧道。

**问：为什么每次启动后，Windows 的“系统代理”开关都被关掉了？**
故意的。沙箱里的流量在容器内部已经配好了走网关 `172.31.240.2:18080`，Windows 系统代理只影响宿主机程序。有些隧道软件一连上就自动改系统代理，可能把本机其他程序的流量也绕进去，让去上游 IP 的路由判断变乱。所以脚本每次都会把 `ProxyEnable` 设回 `0`。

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

## 11. 丑话说在前面（几句真心提醒）

- **这套东西能保住的**：Claude 在容器里访问外网的出口 IP 固定且不会偷跑回家庭宽带；代理密码不会被业务容器和镜像层看到；Claude 改不到你宿主机系统文件（根文件系统只读，只能写 `workspace` 目录和它自己的配置卷）。
- **它管不到、要你自己留心的**：
  - 你用宿主机浏览器登录 OAuth 时的 IP、语言、时区（所以第 4 节专门强调了干净浏览器配置，第 12.2 节还给了个一键启动器）；
  - 宿主机上**其他软件**的网络行为（沙箱只隔离容器里面的东西）；
  - 你自己主动在 `compose.yaml` 里加挂 C 盘、D 盘、SSH 密钥目录，或者改成 `privileged: true`——那你等于自己把门拆了，出了问题别怪沙箱；
  - **账号本身的风险**：号贩子手里的黑号、来路不明的虚拟卡充值、短时间暴力刷接口这些行为层面的风控，网络再干净也救不了。请用正规渠道账号并遵守 Anthropic 服务条款和当地适用法规。
- **代理的“免费更换 IP”权益，能不用就别乱用**：换一个固定 IP 就等于换了网络身份。真换了新 IP，改 `.env` 里的 `UPSTREAM_PROXY_IP` 和 `EXPECTED_EXIT_IP`（顺带确认容器 `TZ` 时区跟新 IP 归属地对得上），然后重新双击 `Start-Claude.cmd` 就会自动按新配置拉起网关并验收启动，不用重新下载二进制或重建镜像。
- **别泄露隐私**：`.env` 和 `secrets\nm_auth.txt` 永远不要发给别人或推到公开仓库。发报错截图求助时，把代理密码、代理 IP（如果不想公开）、隧道软件里的订阅账号信息打码。

---

## 12. 几个加分小工具：加密备份搬家、干净登录浏览器、一键体检单

前面 3 个 `.cmd`（装、开、关）是天天要用的主力，下面这 4 个 `.cmd` 是你用一阵子后肯定会需要的“加分工具”。全部都可以直接双击，不用敲命令。

| 双击哪个文件 | 它是干嘛的 | 一句话使用场景 |
| --- | --- | --- |
| `Backup-Sandbox.cmd` | 把配置和 Claude 登录态打成一个加密压缩包 | 想换电脑、重装系统前留个底 |
| `Restore-Sandbox.cmd` | 把加密压缩包还原到本机 | 在新电脑上恢复登录态和配置 |
| `Open-Login-Browser.cmd` | 开一个干净独立的 Chrome 登录窗口 | 专门用来开 OAuth 授权页登录 Claude |
| `Doctor.cmd` | 生成本机体检报告并自动打码脱敏 | 出故障了想找人（或找 AI）帮忙看日志 |

---

### 12.1 多机加密备份与还原（换电脑搬家神器）

#### 备份包里装了什么？没装什么？

先搞清楚边界，别以为打包了就啥都有：

- **装了这三样**：
  1. `.env`（你填的代理 IP、端口、网卡名等配置）；
  2. `secrets\nm_auth.txt`（代理账号密码）；
  3. Docker 配置卷 `cc-claude-config`（重点是这里面的 **Claude 登录令牌 `.credentials.json`** 和设置，换电脑不用重新走 OAuth 登录就靠它）。
- **没装 `workspace\` 文件夹**：你平时在 `workspace\` 里放的代码和项目文件**不在**备份包里。要搬家的话，请自己用 U 盘或移动硬盘把仓库下的 `workspace\` 文件夹另外拷一份过去。

#### 安全性：密码和文件名都锁死了

- 压缩包用的是 **AES-256 加密**，而且开了**文件名单加密**（`-mhe=on`）。别人就算捡到了你的 `.7z` 文件、没有密码，连里面有哪些文件都看不到，更别说读内容。
- 密码至少 **8 位**，输入时黑框里**一个字符都不会显示**（连星号都没有），这是正常的，输完回车就行；第一次输完会让你再输一遍确认。
- **密码一定要记牢，忘了没有任何办法找回**：AES-256 没有后门，谁也解不开。别设 `12345678`，建议设一句自己记得住的英文词组加数字。密码也不要和压缩包存在同一个公开网盘文件夹里。

#### 怎么做备份？

1. 建议先双击 `Stop-Claude.cmd` 把沙箱停干净（不停也能备份，脚本会用只读方式导出数据卷快照，但停了最干净）。
2. 双击 `Backup-Sandbox.cmd`，按提示输两遍密码。
3. 成功后压缩包会放在仓库下的 `backups\` 文件夹里，名字类似：
   `sandbox-backup-20261228-153000.7z`
   这个 `backups\` 文件夹我们已经写进了 `.gitignore`，不会被 git 传上去。**但你自己也别把这个 `.7z` 发到 GitHub 或任何公开群/论坛里！** 里面毕竟有你还原登录态所需的全部钥匙，只是被密码锁住了。

> 想让备份包里连那 326 MB 的 Claude 官方程序本体也一起带上（新电脑就不用重新下载了），可以在 PowerShell 里这样跑：
> `powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Backup-Sandbox.ps1" -IncludeBinary`

#### 怎么做还原？（顺序很重要，照着做不容易出错）

**先把最重要的一句红线放在前面：**

> **两台电脑绝对不能同时用同一个 Claude 账号跑任务！**
> 同一个账号一会儿从这个美国 IP 发请求、一会儿从另一个网络发请求（哪怕两个都是美国 IP），或者两边令牌互相刷新打架，都是实打实的风控雷区。
> **搬家的正确顺序是：旧电脑备份好 → 旧电脑双击 `Stop-Claude.cmd` 停掉不再用 → 把 `.7z` 拷到新电脑 → 新电脑还原并启动 → 之后只在新电脑上跑。**

**如果是一台全新的电脑，请按下面顺序来：**

1. 在新电脑上装好 **Docker Desktop** 和 **7-Zip**（官网 `https://www.7-zip.org/`），把本仓库下载/克隆好（比如放在 `D:\claude-sandbox`）。
2. 先在新电脑跑一遍 `OneClick-Setup.cmd`。
   - 有人要问：“我都要还原老电脑的配置了，为啥还要先装一遍？”
   - 原因很实在：还原脚本只负责搬**配置和登录数据**，它不负责构建 Docker 镜像。你得先靠 `OneClick-Setup.cmd` 把两个镜像（`cc-claude:1.0`、`cc-netgw:1.0`）构建出来、把系统看门狗注册好。这一步**不会往容器里塞任何 Claude 账号**，跑完只是验证新电脑网络环境没问题。跑完双击一次 `Stop-Claude.cmd` 把它停掉。
3. 在新电脑上**连好隧道客户端**（美国节点、开 TUN），再双击 `Restore-Sandbox.cmd`（如果新电脑的隧道软件网卡名跟老电脑不一样，先连上也没事，后面有提示教你怎么改网卡名）：
   - **最省事**：直接把拷过来的 `.7z` 文件**拖拽**到 `Restore-Sandbox.cmd` 图标上松手。
   - **或者**：把 `.7z` 放进新电脑仓库的 `backups\` 文件夹，直接双击 `Restore-Sandbox.cmd`，屏幕上会列出列表让你输序号（只有一个包时直接回车默认选 1）。
4. 它会警告你“这会覆盖本机的 `.env`、密码文件和配置卷”，确认没问题就输入 **`YES`** 回车，然后隐藏输入压缩包密码。
5. 它会自动完成下面几件事：
   - 先把新电脑当前的 `.env` 和 `nm_auth.txt` 存到 `private-backup-before-restore-日期_时间\` 文件夹（后悔药，同样被 git 忽略）。
   - **注意**：配置卷 `cc-claude-config` 会先清空再写入备份内容——也就是说，如果新电脑本来已经登录过另一个 Claude 账号，那个登录态会被顶掉，以备份包里的为准。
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

- **绝对只读，放心点**：它**不会**启停任何容器、**不会**改 `.env`、**不会**改网络或代理设置，也不会去读取容器里的环境变量列表（怕里面有你的 Key）。
- **它会查什么**：Windows 版本和虚拟化状态（会自动结合 Hyper-V 标志判断，不会因为 WMI 误报就吓你说没开虚拟化）、WSL 版本和发行版、Docker 和 Compose 版本、`.env` 必填项有没有填（只看在不在，不看具体内容）、隧道网卡在不在线、去上游代理的路是不是走隧道网卡、系统代理开关状态、密码文件格式和权限、有没有隔离锁以及锁的原因、看门狗计划任务状态、今天的看门狗日志最后 15 行、两个容器的运行状态/用户/网络模式/只读权限、业务容器默认网关数（正常是 0）、容器时区和语言。
- **自动脱敏做到了什么程度：**
  - 所有 IPv4 地址统一打码成 `203.0.*.*` 这种前两段可见、后两段 `*.*` 的形式；
  - 代理密码、完整的 `用户名:密码` 串、完整上游 IP、你的 Windows 登录用户名、电脑名字、早期日志里残留的相关软件名，统统替换成 `<...>` 占位符；
  - 非 ASCII 字符（比如日志里万一出现的汉字）也会替换成 `<non-ascii>`，避免漏出你的中文网卡名或电脑昵称；
  - 写完前还有一道**硬检查**：只要发现完整密码或完整上游 IP 还在文本里，直接报错拒绝写盘。
- **报告在哪**：生成在 `logs\doctor-report-日期-时间.txt`，同时屏幕上也会打印一份。
- **最后一句良心建议**：自动打码已经做得很严了，但你把文件发给陌生人或贴到 GitHub Issues 前，**还是自己用记事本打开扫一眼**（也就一页纸）。这个报告不包含你跟 Claude 的聊天内容或代码，放心。

---

### 12.4 开源协议与仓库自带的保护

- 本仓库采用 **MIT 开源协议**（根目录 `LICENSE` 文件）。简单说就是：随便用、随便改、随便分享，商用也行，只要保留原作者版权声明就行；同时软件按“现状”提供，作者不对使用后果做担保（这也是开源软件的常规条款，配合第 11 节的合规提醒一起看）。
- `.gitignore` 已经替你挡住了这些容易泄密的文件：`.env`、`.env.bak*`、`secrets/nm_auth.txt`、加密备份目录 `backups/`、还原前的旧配置备份 `private-backup*/`、`QUARANTINE.lock`、日志 `logs/`、工作目录 `workspace/` 以及下载的二进制文件。
- 如果你以后 fork 了自己的仓库想往上推代码，每次 `git push` 前花两秒钟敲一句 `git status --ignored`，确认上面这些东西都在 `Ignored files`（已忽略）那一栏里、不在待提交列表里，就稳了。
