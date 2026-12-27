# Claude Code 固定 IP 硬隔离沙箱（中文详细说明）

**简体中文** | [English](README.md)

本项目在 Windows（Docker Desktop + WSL2）上用**双容器架构**运行 Claude Code，核心目标是：**固定独享海外出口 IP + 链路异常立即硬隔离断网 + 永不回退家庭宽带直连 + 默认零账号身份**。

> 说明：这里的“纯净美国环境”指 **Claude Code 所在的沙箱容器内部**（`en_US.UTF-8`、`America/Chicago` 达拉斯时区、纯英文环境变量、全 ASCII 代码与路径、主机名 `desktop-us01`），不会去改动你宿主机中文 Windows 的系统语言和时间显示。本说明文档是给人看的，不会挂载进沙箱容器。

---

## 1. 架构与防护原理

```text
+--------------------- Windows 宿主机 (Docker Desktop on WSL2) -------------------+
|  外部看门狗（Windows 计划任务，SYSTEM 权限，运行系统 powershell.exe）            |
|    - 检查底层加密隧道网卡是否 Up，且到上游代理 IP 的路由确实走该隧道网卡          |
|    - 通过网关本地代理查询公网出口 IP，必须精确等于 EXPECTED_EXIT_IP               |
|    - 检查经网关代理访问 Anthropic API 是否可达（200/401/429）                     |
|    - 任何硬指标异常：立即写入 QUARANTINE.lock 并 docker stop cc-claude            |
|                                                                                |
|  +---------------- cc-claude（业务容器，uid=10002） ----------------+            |
|  |  官方原版 Claude Code Linux x64 二进制（下载时已核对官方 SHA-256） |            |
|  |  LANG=en_US.UTF-8  TZ=America/Chicago  hostname=desktop-us01      |            |
|  |  HTTP_PROXY=http://172.31.240.2:18080（NO_PROXY 为空）            |            |
|  |  只连 internal: true 内网（172.31.240.0/24），路由表无默认网关    |            |
|  |  不代理直连公网必定失败；不挂载 docker.sock；只读根文件系统       |            |
|  +-------------------------+----------------------------------------+            |
|                            | 只发 HTTP CONNECT / 普通 HTTP 到网关 18080           |
|                            v （业务容器里没有任何上游代理密码或上游 IP）         |
|  +---------------- cc-netgw（网关容器，代理进程 uid=10001） -------+              |
|  |  本地代理监听 172.31.240.2:18080（空闲超时 3600 秒，不断长思考）  |              |
|  |  上游密码只通过 Docker Secret 挂载到本容器的 /run/secrets/nm_auth|              |
|  |  iptables OUTPUT 默认全 DROP：                                  |              |
|  |    只允许 TCP 到 $UPSTREAM_PROXY_IP 的 $UPSTREAM_PROXY_PORT 端口 |              |
|  |  IPv6 全 DROP；内核 ip_forward=0（不能转发绕路）                 |              |
|  +-------------------------+----------------------------------------+            |
|                            |                                                      |
|              cc_egress 网桥（172.31.241.0/24，只挂网关）                          |
|                            |                                                      |
+----------------------------|----------------------------------------------------+
                             v
       [ 宿主机底层加密 TUN 网卡：UNDERLAY_ADAPTER_NAME（例如翻墙客户端 TUN 网卡） ]
                             |  （只负责把到上游代理 IP 的 TCP 连接加密运出去）
                             v
                  上游独享静态代理 IP:端口
                  （支持 HTTP CONNECT + Basic 用户名密码认证）
                             |
                             v
                    公网 / api.anthropic.com
                    （网站只看到你的上游固定 IP）
```

### 为什么双容器分离很关键

- **业务容器（`cc-claude`）零权限、零默认网关**：`cap_drop: [ALL]`、非 root（uid 10002）、只连 `internal: true` 的 Docker 内部网桥。就算 Claude 里的命令故意 `unset HTTP_PROXY` 想直连，路由表里没有默认网关，包根本出不去。
- **网关容器（`cc-netgw`）自己也被防火墙锁死**：不仅业务只走网关，网关自己的 `OUTPUT` 链也默认全 DROP，只放行去 `UPSTREAM_PROXY_IP:PORT` 这一条 TCP 连接。网关想连别的任何公网 IP 都会被自己的 iptables 拦下（实测 `curl http://1.1.1.1` 超时失败）。
- **密码不落镜像层、不进业务环境变量**：构建镜像时用 BuildKit `--secret id=proxy_env` 临时挂载 apt 代理配置，构建脚本最后 `finally` 强制删除临时文件，并用 `docker history` 和镜像环境变量反向扫描确认密码没有残留在镜像里。运行时上游密码以 Docker Secret 文件挂进网关，代理进程读完密码后**主动降权到 uid=10001** 再监听端口。
- **外部看门狗在宿主机上**：跑在 Windows 计划任务里（`SYSTEM` 权限），沙箱里的 Claude 进程没有任何办法杀掉它或改它的脚本；看门狗锁死后，手动 `docker start` 也会被它按停。

### 为什么要套一层底层 TUN 加密隧道（可选但实测强烈建议）

很多海外静态 ISP 代理的端口只提供**明文 HTTP / SOCKS5**（端口本身没有 TLS 加密外层）：

- 家庭宽带直连这种明文跨境代理端口时，小包（比如 API 返回 `401` 状态码）经常能通，造成“链路没问题”的假象；
- 一旦下载大文件或 Claude 流式长回复持续传输，明文跨境 TCP 流很容易被链路干扰 **TCP Reset 中途掐断**。

解决办法是两层配合：

1. **底层**：你电脑上已连接的 TUN 模式隧道客户端（网卡名写进 `.env` 的 `UNDERLAY_ADAPTER_NAME`）把发往 `UPSTREAM_PROXY_IP:PORT` 的底层连接加密运出国。它只当“加密运输管道”。
2. **上层**：网关代理仍然只连 `UPSTREAM_PROXY_IP:PORT` 并用你的独享代理账号密码认证。

这样访问目标网站（包括 `api.ipify.org` 查出口 IP 和 Anthropic API）时，对方看到的**永远是你的独享静态代理 IP**，而不是隧道客户端节点的 IP。`Start-Sandbox.ps1` 和看门狗都会严格校验出口 IP 字符串**完全等于** `EXPECTED_EXIT_IP`，差一个字符都判失败。

---

## 2. 目录与文件说明

```text
.
├── .env.example                 # 配置模板（复制成 .env 填真实值；.env 不进 Git）
├── .gitattributes               # 强制 *.sh / *.py 用 LF 换行，防止 Windows clone 后脚本坏掉
├── .gitignore                   # 忽略 .env、真实密码文件、二进制、锁文件、日志、workspace
├── compose.yaml                 # 双容器编排：内网隔离、权限收敛、资源上限、美式时区语言
├── build/
│   ├── Dockerfile.claude        # 业务镜像：Debian slim + en_US.UTF-8 + America/Chicago + 二进制
│   ├── Dockerfile.gateway       # 网关镜像：Python3 + iptables + curl + CA 证书
│   ├── gateway_entry.sh         # 启动时按环境变量配 iptables，然后 exec 启动 Python 代理
│   ├── gateway_proxy.py         # 降权到 10001 的 HTTP CONNECT 转发器，向上游注入 Basic 认证
│   └── settings.json            # 预置 Claude 配置（关闭自动更新，保证二进制哈希固定）
├── scripts/
│   ├── Common.ps1               # 统一读取 .env（显式按 UTF-8 解码，兼容中文网卡名）
│   ├── Fetch-ClaudeBinary.ps1   # 从官方地址下载二进制与 manifest 并核对 SHA-256 和文件大小
│   ├── Build-Sandbox.ps1        # 构建两个镜像 + 镜像层密码泄露检查 + 无网络运行自检
│   ├── Start-Sandbox.ps1        # 硬门检查隧道 → 起网关验出口 IP → 起业务做全套匿名验收
│   ├── Stop-Sandbox.ps1         # 干净停止两个容器（保留工作区与配置卷）
│   ├── Enter-Claude.ps1         # 进入运行中的业务容器交互式运行 claude
│   ├── Watchdog.ps1             # 外部看门狗主循环（隧道、出口 IP、API 三重检查）
│   ├── Install-Watchdog.ps1     # 注册/修复 SYSTEM 计划任务（使用系统 powershell.exe）
│   └── Recover-Sandbox.ps1      # 验证链路和出口 IP 干净后才删隔离锁并重新验收启动
└── secrets/
    └── nm_auth.example.txt      # 凭据格式示例（单行 username:password）
```

**所有 `.ps1` 脚本和代码文件都是 100% 纯 ASCII**，所以 Windows 自带的 **PowerShell 5.1（`powershell.exe`）** 和 **PowerShell 7（`pwsh.exe`）** 都能直接运行，不需要额外装运行时，也不会出现 PS 5.1 把无 BOM 的中文 UTF-8 脚本读成乱码的问题。你的中文 TUN 网卡名只放在 `.env` 里，由 `Common.ps1` 用 UTF-8 显式读出来。

---

## 3. 准备工作（前置条件）

1. **Windows 10/11 64 位**，主板 BIOS 开启 CPU 虚拟化（Intel 是 `Intel Virtualization Technology` / **VT-x** = Enabled，不是 VT-d；AMD 是 SVM）。改完按 `F10` 正常热重启保存（华硕部分老板子冷拔电源容易掉 CMOS，尽量别拔电源线）。进系统后可用 `Get-Service hvhost,vmcompute` 或 `systeminfo` 确认 Hyper-V 虚拟机监控程序已运行。
2. **现代版 WSL 2**（支持 `wsl --version` 的 Store/Web 版，老 Win10 自带 inbox WSL 不支持 `--version` 会导致 Docker 报 `WSL update required`）。管理员 PowerShell 运行：
   ```powershell
   wsl --update --web-download
   wsl --set-default-version 2
   ```
3. **Docker Desktop**（WSL2 后端）已安装并能正常启动。想装到 D 盘不占 C 盘空间，可以在安装时用官方安装器参数指定目录，例如：
   ```powershell
   # 示例：把程序装在 D:\Docker\Docker，把 WSL 虚拟磁盘放在 D:\Docker\wsl
   # "Docker Desktop Installer.exe" install --quiet --installation-dir="D:\Docker\Docker" --wsl-default-data-root="D:\Docker\wsl" --backend=wsl-2
   ```
   建议给 Docker 分配 4 核 CPU / 6 GB 内存左右（实测配置）。
4. 一个**支持 HTTP CONNECT 和 Basic 用户名密码认证的独享静态代理 IP:端口**（最好固定 IP 不漂移，这样 IP 归属地和时区能长期保持一致）。模板默认端口写的是 `48112`，可在 `.env` 改。
5. 如果家庭宽带直连上游代理端口不稳定（大包被重置），需要一个**开启 TUN 模式的隧道客户端**在 Windows 上运行，并选美国节点（直连/全局或规则能覆盖上游代理 IP 的路由模式）。

---

## 4. 一步一步完整操作流程

请用 **PowerShell 5.1** 执行以下命令（命令里写 `powershell` 指的就是系统自带 `C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe`）。其中**第 3、7 步建议用“以管理员身份运行”的 PowerShell 窗口**。

### 第 1 步：下载代码到本地

```powershell
git clone https://github.com/<你的GitHub用户名>/claude-code-fixed-ip-sandbox.git
cd claude-code-fixed-ip-sandbox
$Root = (Get-Location).Path
```

没有 git 的话直接下载仓库 ZIP 解压到一个纯英文路径的文件夹里，然后 `cd` 进去设置 `$Root`。

### 第 2 步：填写本地私有参数 `.env`

把模板复制成 `.env` 再编辑（`.env` 已被 `.gitignore` 排除，不会被提交）：

```powershell
Copy-Item .env.example .env
notepad .env
```

内容示例（`203.0.113.10` 是国际互联网编号局专门留作**文档示例**的保留 IP，不是真实代理，必须换成你自己的）：

```ini
UPSTREAM_PROXY_IP=203.0.113.10
UPSTREAM_PROXY_PORT=48112
EXPECTED_EXIT_IP=203.0.113.10
UNDERLAY_ADAPTER_NAME=YourTunnelAdapter
DOCKER_EXE=D:/Docker/Docker/resources/bin/docker.exe
```

逐项解释：

| 字段 | 作用与怎么填 |
| --- | --- |
| `UPSTREAM_PROXY_IP` | 上游独享代理的 IPv4。会作为环境变量传给网关容器：`gateway_entry.sh` 据此写 iptables 放行规则，`gateway_proxy.py` 也只连这个 IP |
| `UPSTREAM_PROXY_PORT` | 上游代理端口，默认 `48112` |
| `EXPECTED_EXIT_IP` | 验收和看门狗期望看到的出口 IP。独享静态代理一般就等于 `UPSTREAM_PROXY_IP`；万一服务商入口 IP 和出口 IP 不同，这里填实际查到的出口 IP |
| `UNDERLAY_ADAPTER_NAME` | Windows 里底层隧道 TUN 网卡的准确名字，用 `Get-NetAdapter` 查（名字可以是中文，写在 `.env` 里没问题）。如果不用隧道、直接走有线网卡，就填 `以太网` 或 `Ethernet`（注意普通物理网卡只检查路由归属，不检查链路加密） |
| `DOCKER_EXE` | `docker.exe` 完整路径。Docker 装 D 盘时通常在 `D:/Docker/Docker/resources/bin/docker.exe`；已在 PATH 里就写 `docker` |

### 第 3 步：存放代理账号密码并锁 NTFS 权限

新建 `secrets\nm_auth.txt`，内容**只有一行** `用户名:密码`（英文冒号，不要引号，不要多余空格换行），并设置只有当前用户和 SYSTEM 能读：

```powershell
[System.IO.File]::WriteAllText("$Root\secrets\nm_auth.txt", "你的用户名:你的密码", (New-Object System.Text.UTF8Encoding($false)))

icacls "$Root\secrets\nm_auth.txt" /inheritance:r
icacls "$Root\secrets\nm_auth.txt" /grant:r "$env:USERNAME:F" "SYSTEM:F"
```

可以随时用 `git status --ignored` 检查：确认 `.env` 和 `secrets/nm_auth.txt` 出现在 `Ignored files` 列表里，而不是待提交文件。

### 第 4 步：连好底层隧道，保持 Windows 系统代理关闭

1. 打开你的隧道客户端，连上美国节点，开启 **TUN 模式**。
2. 确保 Windows 用户级 HTTP 系统代理关闭（注册表 `ProxyEnable = 0`）。后面的启动脚本每次都会自动把它设回 `0`（因为有些隧道客户端一连上会偷偷打开系统代理，若你自己重连隧道，最好再确认一下）。
3. 手动核对网卡状态和路由（PowerShell）：

```powershell
Get-Content .env | ForEach-Object { if ($_ -match '^([^=]+)=(.*)$') { Set-Item -Path "Env:$($matches[1])" -Value $matches[2] } }

Get-NetAdapter -Name $env:UNDERLAY_ADAPTER_NAME
Find-NetRoute -RemoteIPAddress $env:UPSTREAM_PROXY_IP | Where-Object { $_.PSObject.Properties['NextHop'] } | Select-Object -First 1 InterfaceAlias, NextHop
```

要求：网卡 `Status = Up`，且查到的 `InterfaceAlias` **正好等于** `UNDERLAY_ADAPTER_NAME`。

> **实测踩过的坑（重要）**：有些 TUN 客户端，如果你用 `Disable-NetAdapter` 再 `Enable-NetAdapter` 去重启它的虚拟网卡，GUI 界面虽然还显示“已连接”，但底层默认路由（例如下一跳 `198.18.0.x`）**不会恢复**。这时不要反复禁网卡，直接在客户端窗口里点“断开”→ 等几秒 → 再点“连接”，路由就回来了。

### 第 5 步：下载 Claude Code 官方原版二进制并校验哈希

不从镜像市场乱拉第三方打包镜像，而是从 Claude 官方发布源 `https://downloads.claude.ai/claude-code-releases` 下载 `linux-x64` 原生二进制，按官方 `manifest.json` 核对 **SHA-256 和精确字节数**：

```powershell
# 方式 A：宿主机经隧道/直连能顺畅访问官方下载站时
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Fetch-ClaudeBinary.ps1"

# 方式 B：需要通过你的上游 HTTP 代理下载时（运行时会弹窗让你输代理账号密码，不写进命令行）
$cred = Get-Credential
$ip = ((Get-Content .env | Where-Object { $_ -like 'UPSTREAM_PROXY_IP=*' }) -replace 'UPSTREAM_PROXY_IP=','')
$port = ((Get-Content .env | Where-Object { $_ -like 'UPSTREAM_PROXY_PORT=*' }) -replace 'UPSTREAM_PROXY_PORT=','')
& "$Root\scripts\Fetch-ClaudeBinary.ps1" -ProxyUrl "http://$ip`:$port" -ProxyCredential $cred
```

成功后 `build\` 下会多出 `claude-linux-x64`（约 326 MB，不进 Git）、`VERSION`、`manifest.json`。以后想只校验现有文件不重新下载，加 `-VerifyOnly`：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Fetch-ClaudeBinary.ps1" -VerifyOnly
```

### 第 6 步：构建两个 Docker 镜像

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Build-Sandbox.ps1"
```

脚本自动完成的事：

1. 把 `gateway_entry.sh` 统一转成 Linux 的 LF 换行（即使 Windows git 开了 `autocrlf` 也不会出 `bad interpreter`）。
2. 临时生成 `build\proxy.env`（含上游代理用户名密码和 `IP:端口`），只通过 BuildKit `--secret id=proxy_env` 在容器内 `apt-get` 安装软件包时挂载使用。
3. 无论构建成功还是失败，`finally` 都会**立刻删除** `build\proxy.env`。
4. 检查两个镜像的 `docker history --no-trunc` 和 `Config.Env`，确认密码字符串**一次都没出现**，有残留直接报错终止。
5. 在 `--network none`（完全无网）的临时容器里跑 `claude --version` 和 `id`，验证二进制能跑且默认用户是 `uid=10002(claude)`，报告写入 `logs\build-verification.json`。

> 如果 `apt-get` 阶段因为跨境小包慢导致超时：Dockerfile 里已经加了重试 5 次、关闭管线并发、限速等保守参数（所有 apt 流量也强制只走代理、绝不回退直连），重新执行一次 `Build-Sandbox.ps1` 即可。

### 第 7 步：安装外部看门狗计划任务

在**管理员** PowerShell 窗口执行一次：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Install-Watchdog.ps1"
```

效果：

- 注册名为 `ClaudeSandboxWatchdog` 的 Windows 计划任务，`SYSTEM` 账户、开机自启（`AtStartup`）。
- 执行程序固定为 Windows 自带的 `C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe`，不依赖任何第三方运行时路径，换机器或升级软件也不怕路径失效。
- 安装脚本会先停掉同名旧任务（如果有），重新注册后立刻启动它。

### 第 8 步：启动沙箱并执行完整匿名验收

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Start-Sandbox.ps1"
```

**启动前硬门（任一不满足直接拒绝，绝不连任何容器）：**

- 存在 `QUARANTINE.lock` → 拒绝启动，提示先排查再走恢复流程。
- 底层隧道网卡不是 `Up`，或者到 `UPSTREAM_PROXY_IP` 的路由不走这块网卡 → 抛错拒绝启动。

**启动顺序与验收：**

1. 先只启动网关 `cc-netgw`，从宿主机通过网关本地代理 `http://172.31.240.2:18080` 查询 `api.ipify.org`（最多等 15×2 秒）。查到的 IP **精确等于** `EXPECTED_EXIT_IP` 才继续；不对就停掉网关并抛错，**业务容器绝不启动**。
2. 网关验证通过后启动 `cc-claude`，做全套匿名验收：
   - 去掉代理变量直连 `http://1.1.1.1` **必须失败**（能通说明封网漏了，立刻判失败并隔离）；
   - 业务容器里通过代理查出口 IP 必须等于 `EXPECTED_EXIT_IP`；
   - 业务容器里请求 `https://api.anthropic.com/v1/models` 状态码必须是 `200`/`401`/`429`（没填 Key 时返回 **`401` 是正常的**，代表网络通到了 Anthropic 官方）；
   - 检查非特权容器、非 host 网络、只挂 1 个内部网络、只读根文件系统、没挂 `docker.sock`、业务环境变量里**没有上游端口和代理认证头**；
   - 检查 `LANG=en_US.UTF-8`、`LC_ALL=en_US.UTF-8`、`/etc/timezone` 为 `America/Chicago`。
3. 全部通过把结果写进 `logs\acceptance-latest.json`，并确保看门狗计划任务在运行。任何一项失败都会自动停掉 `cc-claude` 并写入 `QUARANTINE.lock`。

### 第 9 步：进入沙箱开始使用（先匿名试用）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Enter-Claude.ps1"
```

请在真实的 Windows 终端（Windows Terminal / PowerShell 窗口）里运行这一条，因为它用了 `docker exec -it` 分配交互式终端。

- 容器内工作目录是 `/workspace`，对应 Windows 上的 `<仓库目录>\workspace\` 文件夹。你放进去的项目文件、Claude 改出来的代码都在这个目录里，方便直接用编辑器查看。
- Claude 的配置目录 `/home/claude/.claude` 放在 Docker 命名卷 `cc-claude-config` 中，重建容器不会丢配置。
- 已关闭 Claude 自动更新（`DISABLE_AUTOUPDATER=1`），防止它在后台偷偷换掉你校验过哈希的二进制。

此时还没注入任何付费身份，`claude` 可以启动查看帮助和界面，但调用模型需要先做第 6 节的认证注入。

### 日常停止与启动

```powershell
# 停止两个容器（保留 workspace 和 claude 配置卷）：
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Stop-Sandbox.ps1"

# 确认隧道客户端连上后，重新走硬门验收启动：
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Start-Sandbox.ps1"
```

---

## 5. 手动抽查命令（眼见为实）

```powershell
$docker = "D:\Docker\Docker\resources\bin\docker.exe"   # 若 docker 在 PATH 里直接写 "docker"

# 1. 业务容器出口 IP（必须显示你的独享固定 IP）：
& $docker exec cc-claude curl -sS https://api.ipify.org

# 2. 业务容器路由表（Destination 列不应有 00000000 默认网关）：
& $docker exec cc-claude cat /proc/net/route

# 3. 不走代理直连外网必须失败（预期报错超时或无法连接）：
& $docker exec cc-claude sh -c 'env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy curl -v --max-time 5 http://1.1.1.1'

# 4. 查看网关自己的出站防火墙规则（非回环只允许上游 IP:端口）：
& $docker exec cc-netgw iptables -S OUTPUT

# 5. 查看网关代理进程运行身份（Python 进程 UID 应为 10001 而非 root）：
& $docker top cc-netgw

# 6. 查看业务容器纯美式环境、时区和 12 小时制时间：
& $docker exec cc-claude sh -c 'hostname; locale; date; ls -l /etc/localtime'

# 7. 查看业务容器全部环境变量（确认没有上游密码和真实上游 IP）：
& $docker exec cc-claude env
```

---

## 6. 注入 Claude 付费认证（强烈建议：所有封网测试全过后再做）

仓库和镜像默认**完全不带账号身份**。认证方式二选一，不要混用：Anthropic 官方优先级是 `ANTHROPIC_AUTH_TOKEN` > `ANTHROPIC_API_KEY` > `apiKeyHelper` > 订阅 OAuth，环境变量混留会导致走错计费渠道或身份。

### 方案 A：API Key 按量付费（`ANTHROPIC_API_KEY`，Console 充值）

适合不想买包月订阅、用多少算多少的情况。为了**不把 Key 写进任何会进 Git 的文件**，启动容器后可以在交互时临时注入单次会话：

```powershell
$k = Read-Host "粘贴你的 ANTHROPIC_API_KEY（输入不显示）" -AsSecureString
$plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($k))
& D:\Docker\Docker\resources\bin\docker.exe exec -it -e ANTHROPIC_API_KEY=$plain -e ANTHROPIC_AUTH_TOKEN= -u 10002:10002 -w /workspace cc-claude /usr/local/bin/claude
$plain = $null
```

这样 `-e` 只对这一次 `claude` 进程生效，不写进容器 `Config.Env`、不写进镜像层、也不落盘到仓库文件。退出后想长期免输，可以把启动命令保存成**仓库目录之外**的私人 `.ps1` 脚本。

### 方案 B：Pro / Max / Ultra 订阅 OAuth（`claude auth login`）

订阅制包月更适合长时间重度跑 Claude Code。在容器里运行 `claude` 后输入 `/login`（或执行 `claude auth login`）会走 OAuth 授权流程，成功后凭据保存在命名卷 `/home/claude/.claude/.credentials.json`（权限 `0600`）。

**重要浏览器卫生提醒（不然前面沙箱做得再干净也会在登录这一步破功）：**

OAuth 会打印一个网址让你在 **Windows 宿主机浏览器**里打开授权。你平时的默认中文浏览器：

- 直接走你的家庭宽带公网 IP 访问授权页（因为脚本强制关了 Windows 系统代理）；
- 会带上中文 `Accept-Language`（如 `zh-CN`）和你电脑的真实系统时区（中国 UTC+8）。

这和沙箱里的达拉斯时区 + 美国固定 IP 完全对不上。正确做法是专门准备一个**干净的独立浏览器配置（独立 Profile 或独立干净浏览器）**：

1. 语言设为纯英文 `en-US`（浏览器 Accept-Language 也设为 `en-US`）。
2. 时区改成与上游 IP 归属地一致（达拉斯对应 `America/Chicago` / UTC-6 或夏令时 UTC-5，可用浏览器启动环境变量或指纹配置修改）。
3. 关闭 WebRTC（防止浏览器绕过代理泄露本机真实公网 IP）。
4. 该浏览器访问流量**强制走同一个上游固定 IP 代理**（可用浏览器代理扩展指向 `http://<上游IP>:<端口>` 并在弹窗里输代理账号密码；尽量不要把密码写在浏览器命令行参数里，本机进程列表能看到命令行）。
5. 在这个干净浏览器里打开 OAuth 授权链接、登录授权，把返回的验证码粘回沙箱里的 `claude`。
6. 授权完成后在沙箱里跑 `claude auth status` 确认登录状态，并确认容器环境里没有残留 `ANTHROPIC_API_KEY`。

合规提示：Anthropic 官方条款规定订阅 OAuth 令牌仅限官方 Claude Code / Claude.ai 客户端使用。价格与套餐权益以 Anthropic 官网结算页实时信息为准，先了解清楚再付费。

---

## 7. 看门狗、隔离锁、故障恢复与重启后的行为

### 看门狗什么时候会“拉闸”

只要 `cc-claude` 处于运行状态，看门狗大约每 10 秒一轮检查（出口 IP 隔一轮查一次）：

1. `UNDERLAY_ADAPTER_NAME` 网卡处于 `Up`，且到上游代理 IP 的路由走该网卡。
2. 经网关本地代理查 `api.ipify.org` 返回的出口 IP **精确等于** `EXPECTED_EXIT_IP`。
3. 经网关本地代理请求 Anthropic `/v1/models` 返回 `200`/`401`/`429`（第一次失败隔 4 秒再试一次，连续两次失败才判链路异常，减少偶发抖动误杀）。

一旦触发隔离，看门狗会：

- 在仓库根目录写入 `QUARANTINE.lock`（里面有精确时间戳和英文原因），并在 `logs\watchdog-YYYYMMDD.log` 记日志；
- 执行 `docker stop --time 5 cc-claude` 停掉业务容器（**网关保留运行以便后续诊断**，业务彻底断开网络）；
- **持续守锁**：只要锁文件还在，你哪怕手动 `docker start cc-claude`，看门狗也会在约 5 秒内把它再次停掉；
- **绝不自动解锁复活**：就算隧道自己恢复了、网络又通了，锁依然存在。这是故意的——防止网络抖动时 Claude 在“半通不通”的状态下悄悄用错误出口继续跑任务。

### 电脑重启后会发生什么

- 两个容器都设了 `restart: "no"`，重启 Windows 后**不会自动启动容器**。
- 看门狗计划任务设了开机自启，会随系统启动。此时锁不存在且业务没在跑，它就安静待命；如果重启前有锁没清，它会确保 `cc-claude` 保持停止状态。
- 重启后的正确开机顺序：先开 Docker Desktop 等引擎就绪 → 连上隧道客户端（确认美国节点 + TUN 正常） → 跑 `Start-Sandbox.ps1`（它会重新检查路由和出口 IP 再拉起业务）。

### 网络恢复后如何正式解除隔离

先打开最新的 `logs\watchdog-YYYYMMDD.log` 看一眼触发原因（比如 `Underlay lost` 说明是隧道掉线，`Exit IP mismatch` 说明代理或出口变了）。确认隧道已重新连好、链路正常后执行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$Root\scripts\Recover-Sandbox.ps1"
```

`Recover-Sandbox.ps1` 会**先验证**两件事：① 隧道网卡 Up 且到上游 IP 的路由走隧道；② 启动网关并通过网关代理实测出口 IP 精确匹配期望值。两项都过了才删除 `QUARANTINE.lock`，并自动调用 `Start-Sandbox.ps1` 做完整验收。链不干净时它会拒绝删锁。

### 想自己做故障演练验证效果？

建议在**还没注入账号身份**的阶段测试（最安全）：

1. **隔离锁拦手动启动**：`docker stop cc-claude`，在根目录手动建一个空文件 `QUARANTINE.lock`，再运行 `docker start cc-claude`。几秒后看门狗就会把它停掉。测完运行 `Recover-Sandbox.ps1` 恢复正常。
2. **网关重启瞬断触发隔离**：在业务运行时执行 `docker restart cc-netgw`，网关重启的几秒里出口探测失败，看门狗会立刻写锁并停掉 `cc-claude`。这证明看门狗是真的在干活，不是摆设（所以以后别在 Claude 正在跑重要任务时随便重启网关）。
3. **隧道掉线演练**：在隧道客户端界面点“断开”。看门狗检测到网卡掉线或路由偏离后，通常在约 10–20 秒内把业务隔离停掉。重新连上隧道后再跑 `Recover-Sandbox.ps1` 恢复。

---

## 8. 为什么不用 GitHub 上现成的方案？（对比结论）

我们查证过几个公开主流方案，都不能直接满足“只走指定独享静态代理 IP + 掉线硬隔离 + 无身份纯净”：

- **Claude Code 官方 `.devcontainer/init-firewall.sh`**（[anthropics/claude-code](https://github.com/anthropics/claude-code)）：在**同一个容器里**用 iptables+ipset 做目标域名解析 IP 白名单，需要给容器 `NET_ADMIN`/`NET_RAW` 权限，放 UDP 53 DNS 和宿主机子网，并且是**直连目标 IP**出去，不走你的上游 Basic 认证代理。在我们这种宽带直连代理端口会被重置、且必须固定从指定静态 IP 出去的场景下，它会直接从 WSL 出口或隧道节点 IP 出去，破坏固定身份。
- **官方 `sandbox-runtime` 的 `srt-proxy`**（[anthropics/sandbox-runtime](https://github.com/anthropics/sandbox-runtime)）：定位本地进程沙箱，代理侧要求挂载 CA 证书做 TLS 解密终结（`--ca-fd`），上游父代理令牌文件只支持 `Bearer` 类型（不兼容上游 ISP 代理的 `Basic` 认证），且需要 Node >= 22.12 / Bun >= 1.4.4 环境。
- **社区 Squid 双容器方案**（如 [MyKEms/claude-code-sandbox](https://github.com/MyKEms/claude-code-sandbox)）：双容器思路和我们一致，说明这条路是对的；但它的 Squid 默认直连公网目标 IP（没强制走上游固定 IP 父代理），没有给网关容器自身加“只准去这一个上游 IP:端口”的 iptables 锁，并且会把宿主机 SSH 私钥/agent、主机 `~/.claude` 或 `ANTHROPIC_API_KEY` 直接挂进/传进业务容器，不符合我们“初始零身份、凭据隔离”的要求。

借鉴其合理经验的一点：Squid 默认读超时常设几十分钟，所以我们的 `gateway_proxy.py` 把隧道空闲超时设成了 **3600 秒**（1 小时），避免模型长思考或执行耗时命令时因为 2 分钟没字节流动而被误判断流。

---

## 9. 常见问题排查（Troubleshooting）

| 报错 / 现象 | 原因 | 解决办法 |
| --- | --- | --- |
| `Docker daemon is not reachable` / 找不到 docker | Docker Desktop 没启动，或 WSL 版本太老 | 先启动 Docker Desktop 等右下角图标稳定；报 WSL update 就管理员运行 `wsl --update --web-download` 后重启 Docker Desktop；检查 `.env` 里 `DOCKER_EXE` 路径写对没 |
| `ABORT: Underlay TUN adapter ... is not active or route ... is not via that adapter` | 隧道没连、TUN 没开，或系统路由把上游 IP 分到物理网卡了 | 在隧道客户端里开启 TUN 并连接美国节点；用 `Find-NetRoute -RemoteIPAddress <上游IP>` 检查实际走路由的网卡名，和 `.env` 里 `UNDERLAY_ADAPTER_NAME` 对齐 |
| 界面显示隧道“已连接”，但路由表里找不到隧道默认路由 | 禁启用网卡导致隧道路由丢失（部分客户端通病） | 在隧道客户端窗口点断开再连接，不要禁用启用网卡；然后跑 `Recover-Sandbox.ps1` |
| `QUARANTINE.lock exists. Refusing to start.` | 之前探测失败或故障演练留了隔离锁 | 先看 `logs\watchdog-*.log` 找原因，链路恢复后运行 `Recover-Sandbox.ps1`（不建议不看原因直接手删锁） |
| `Gateway local proxy did not confirm exact expected exit IP` | 上游代理没通、账号密码文件格式错、隧道没把上游 IP 的流量运出去 | 检查 `secrets\nm_auth.txt` 是不是严格一行 `user:password`；宿主机连着隧道时手动 `curl.exe -x http://user:pass@IP:PORT https://api.ipify.org` 测代理本身通不通 |
| 验收日志里出现 `curl: (7) Failed to connect to 1.1.1.1` 但验收通过 | 这是故意做的“去代理直连测试”预期失败输出 | 正常现象，说明业务容器绕不过代理 |
| PS 5.1 跑 `.ps1` 报乱码或语法错误 | 手动编辑脚本时往 `.ps1` 里写了中文等非 ASCII 字符 | 保持 `.ps1` 纯英文 ASCII；中文路径或中文网卡名统一写到 `.env` 里，脚本通过 UTF-8 读 `.env` 获得 |
| 构建镜像时 `apt-get` 连上游代理超时 | 构建期包下载量大、并发高导致偶发超时 | 确认隧道客户端在构建全程保持连接，然后重跑 `Build-Sandbox.ps1`（镜像分层缓存，前面成功的层不会重来） |
| OAuth 登录时浏览器跳出的页面语言/地区不对 | 用了宿主机默认中文浏览器直连打开授权链接 | 严格按第 6 节方案 B 用 `en-US` + 对应时区 + 走同一上游代理的干净浏览器 Profile 打开 |

---

## 10. 安全边界与注意纪律（诚实说明）

- **能防住的**：沙箱内 Claude 进程的公网出口漂移（掉线/换 IP 立即断网停机，绝不回退家庭宽带）、上游代理密码对业务容器和镜像层的泄露、容器内程序随意读写宿主机文件（只读根文件系统 + 仅开放 `workspace` 目录和 `claude` 配置卷）、未经授权的进程绕过看门狗重启业务。
- **不会自动防住、需要你自己注意的**：
  - 宿主机浏览器做 OAuth 登录时的语言、时区、公网 IP 指纹（除非按上面方案 B 配干净浏览器）；
  - 宿主机上**其他软件**的网络行为（沙箱只管容器里跑的东西）；
  - 如果你主动在 `compose.yaml` 里加挂宿主机敏感目录（如整个盘符、SSH 密钥目录）或改回 `privileged: true`，安全保证即失效。
- **日常纪律**：
  - `.env` 和 `secrets\nm_auth.txt` 永远不要发给外人或推到自己 fork 的公开分支，提交前 `git status` 看一眼；
  - 截图发给别人求助时，把代理账号密码、你的独享 IP（如果不想公开）、隧道客户端账号信息打码；
  - 上游独享静态代理如果有“免费更换 IP”之类的权益，**默认别随便换**：换了 IP 就意味着 `EXPECTED_EXIT_IP`、时区归属地以及后续任何白名单都要同步改。
