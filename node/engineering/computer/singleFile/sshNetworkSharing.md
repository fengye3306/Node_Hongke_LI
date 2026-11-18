# 快速ssh网络共享

> 目标：Windows 已有可用的 Clash/FlClash 本机代理时，通过 SSH 反向端口转发，让 Linux 的命令行下载工具临时使用该代理，不修改网口 IP、默认路由、系统 DNS 或永久代理配置。

这里的“网络共享”是**应用层代理共享，不是整机 NAT 联网**。AI 执行的 curl、Git、APT 命令需要明确使用代理；远程桌面里的浏览器不会自动联网。需要整机联网时另立任务，不能擅自改成 ICS、TUN、网桥或默认路由方案。

本页是供人、AI 和工具共同执行的工作清单：输入规定前置条件，验收规定完成标准，Plan 规定动作和人工交接，历史反馈只记录实际取得的证据。

## 执行约定

- 任务标识：`SSH-PROXY-SHARE`；步骤使用 `P00`～`P05`，验收使用 `A01`～`A06`。
- 状态统一为 `NOT_STARTED`、`RUNNING`、`WAITING_USER`、`PASSED`、`FAILED`；未做过的测试不能从历史继承为通过。
- 开始前读取本页、项目约定和最近执行记录，说明影响，得到用户批准后再建立隧道或写入测试文件。
- AI 能自行取得的信息先只读检查；必要条件缺失时每次只向用户询问一个问题，不把输入密码的提示当作已经登录成功。
- 不保存账号密码、私钥、机场订阅链接、节点凭据或完整代理配置。认证使用已授权的交互方式或现有密钥；不把密码放进命令行和脚本。
- 主机身份必须通过已有可信记录或用户核对的指纹验证；禁止通过关闭主机密钥检查、忽略证书校验来消除连接错误。
- 不关闭防火墙、不改 SSH 服务策略、不开放局域网代理端口、不改 Clash 节点或订阅、不安装自启动服务。
- 检查到端口已有监听时先判断能否复用；不杀占用进程，不停止用户已有的隧道。只有本次创建且身份已确认的会话才可由本任务关闭。
- 本页的代理请求遵循 Windows 客户端当前规则和节点；访问成功不等于每个目标都经过机场节点，不能据此声称所有流量强制代理。

## 1. 输入：用户与 AI 需要提供什么

已有上下文明确的信息不重复问；下表中的值只是本案例示例，换机器必须重新核对。

| 输入 | 最低要求 | 本案例示例 / 缺失时的处理 |
| --- | --- | --- |
| Windows 控制端 | 能联网，已运行可用的 HTTP 或 mixed 代理 | 先测试 Windows 本机代理，不重装客户端 |
| Windows 代理地址 | 明确监听地址、端口、协议，代理不要求本流程尚未处理的额外认证 | `127.0.0.1:7890`，以实测为准 |
| Linux 目标 | SSH 地址、端口、用户名及已授权的认证方式 | `admin@192.168.1.31:22`；凭据不写入文档 |
| SSH 主机身份 | 已知可信指纹或用户可核对的主机指纹 | 不明或变更时停在 `WAITING_USER` |
| Linux 代理入口 | 未占用的非特权端口，且只监听回环地址 | `127.0.0.1:17890`；已存在时优先核对和复用 |
| 管理链路 | 明确现有管理口、地址及需保持的服务 | 本案例 eth2、`192.168.1.31/24`、SSH 和 RDP |
| 操作范围 | 建立/复用临时隧道，网络测试，临时下载文件，文档回写 | 不包含系统安装、全局联网、重启或网络配置修改 |
| 人工可用性 | 密码/主机指纹需要人工输入时能配合；用户持有隧道时能保持窗口运行 | AI 不具备认证方式或无法维持会话时明确交接 |

Linux 自带的 `ss`、`curl`、`git`、`timeout`、APT 下载工具是否存在，由 AI 检查。缺失组件先记录，不为验证代理而未经批准安装软件。

## 2. 验收：怎样判断完成

| 编号 | 检查方法 | 通过条件 | 失败或等待条件 | 必需证据 |
| --- | --- | --- | --- | --- |
| A01 | Windows 通过指定本机代理请求 GitHub | curl 退出 0，最终 HTTP 为 200 | 代理端口/协议错误或请求失败为 `FAILED` | 端口、目标 URL、退出码、HTTP 码 |
| A02 | SSH 身份核对、认证，Linux 检查监听 | 隧道建立或已核对复用；指定入口只绑定 `127.0.0.1` | 仅见密码提示不算成功；认证/转发策略受限则停下 | 目标身份、会话归属、监听地址、端口 |
| A03 | Linux 显式使用隧道入口执行 curl 和 Git | curl 退出 0、HTTP 200；Git 退出 0并返回指定标签 | 仅 TCP 端口存在、只有 HTTP CONNECT 200 或只成功一项都不足 | 最终 HTTP 码、Git 哈希和标签、退出码 |
| A04 | APT 经指定代理下载官方索引到临时目录 | HTTP、HTTPS 两种传输均成功，文件非空且有预期索引格式 | 不支持工具或下载失败不能冒充已通过；不做无关修源 | 工具路径、下载 URL、退出码、文件大小/格式 |
| A05 | 在本次独立测试隧道上关闭、重建并重测 | 关闭后端口释放；重建后请求再次成功 | 不得为此关闭用户持有的已有隧道 | 测试会话/端口、关闭前后监听、重建结果 |
| A06 | 比较前后网络快照并检查管理服务 | Linux 接口地址、路由和 DNS 未改变；新 SSH 会话可用；原先可达的 RDP 端口仍可达 | 没有测图形界面不得写 GUI 通过；原先不可达的服务单列问题 | 前后快照、SSH 与 RDP TCP 检查、最终保留会话及撤销方法 |

APT 的临时文件下载只验证传输，不等于软件源签名、`apt-get update` 或软件安装通过。RDP TCP 可达也不等于重新打开桌面做过人工验收。

### BDD 场景

```gherkin
# language: zh-CN
功能: 临时共享 Windows 本机代理给 Linux 命令行工具

  场景: 已有代理与 SSH 都可用
    假如 Windows 本机代理的真实请求已经成功
    而且 用户已批准临时隧道与连通性测试
    当 AI 建立或核对复用只绑定 Linux 回环地址的反向转发
    那么 Linux 的 curl 和 Git 应能显式通过该入口访问目标
    而且 Linux 网口地址、默认路由和系统 DNS 不应改变

  场景: 用户已有隧道占用标准端口
    假如 Linux 的目标端口已经监听
    当 AI 检查它可以正常提供预期代理
    那么 应当复用并记录用户持有该会话
    而且 生命周期测试应使用另一个空闲端口和本次独立会话

  场景: 服务端拒绝端口转发
    假如 已成功认证 SSH
    当 SSH 服务策略拒绝反向转发
    那么 应当记录失败并等待用户决定
    而且 不得擅自修改 sshd 或改用全局网络共享

  场景: 远程桌面浏览器没有配置代理
    假如 仅完成本任务的 SSH 代理隧道
    当 浏览器直接访问公网失败
    那么 不得将本任务宣称为整机联网
    而且 不得未经批准开启 TUN 或 ICS
```

## 3. 分步 Plan：AI 与用户怎样执行

以下命令使用案例地址和端口。Linux 命令在 SSH 内执行；Windows 命令在 CMD 执行。其他机器先替换输入，不盲目照抄。

### P00：确认目标、授权和基线

- AI 核对输入和授权，确认本次只做临时代理共享。
- Windows 记录代理监听及 SSH/RDP 的初始可达性；Linux 记录 `ip -4 -br addr`、`ip -4 route show table all`、`ip -6 -br addr`、`ip -6 route show table all`、`ip rule show`，以及 `/etc/resolv.conf` 目标与内容摘要。
- 不读取或输出代理配置、订阅和密码。

Linux 可在同一个 SSH shell 中保存基线，后续 P05 原样重取后比较；变量仅保存在本次 shell 内，不写配置文件：

```bash
SSH_SHARE_NET_BEFORE="$(ip -4 -br addr; ip -4 route show table all; ip -6 -br addr; ip -6 route show table all; ip rule show; readlink -f /etc/resolv.conf; sha256sum /etc/resolv.conf)"
printf '%s\n' "$SSH_SHARE_NET_BEFORE"
printf '%s\n' "$SSH_SHARE_NET_BEFORE" | sha256sum
```

如果这个 shell 已结束，变量不会保留；需要重新建立基线和执行验证，不能拿空变量比较后宣布通过。

**本步验收：**检查方法为输入核对及基线查询；目标与授权明确、快照完整才通过。缺少认证/授权/主机指纹则 `WAITING_USER`，返回用户需要确认的一件事后继续 P00。

### P01：验证 Windows 本机代理（A01）

在 Windows CMD 执行：

```bat
curl.exe -q --proxy http://127.0.0.1:7890 --noproxy "" --connect-timeout 10 --max-time 30 --fail --silent --show-error --output NUL --write-out "HTTP %{http_code}\n" https://github.com/
```

**本步验收：**按 A01 核对真实退出码和最终 HTTP 200。若失败，只排查已授权的地址/端口和现状，不改节点、订阅或客户端配置；需要用户打开客户端或选择节点时停在 `WAITING_USER`，成功后再继续 P02。

`-q` 必须紧跟 `curl.exe`，用来避免用户 curl 配置文件干扰此次测试。上面的空字符串和 `%{http_code}` 写法用于交互式 CMD；不要原样放入 `.bat` 文件，批处理中的百分号需要额外处理。

### P02：建立或复用 SSH 隧道（A02）

先从普通 SSH 会话检查 Linux 标准入口，若已有监听先验证其行为，不重复创建：

```bash
ss -ltn 'sport = :17890'
```

如果端口空闲，在 Windows **单独新开一个 CMD** 执行：

```bat
ssh -o StrictHostKeyChecking=yes -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -R 127.0.0.1:17890:127.0.0.1:7890 admin@192.168.1.31
```

首次连接且本机没有可信主机记录时，先按输入要求核对主机指纹，再正常建立信任；不能把关闭主机检查当作解决方法。

出现密码提示时输入已授权的登录密码；不回显正常。认证并建立转发后，无输出且窗口一直运行也正常。**密码提示本身不是隧道成功证据。** `ExitOnForwardFailure` 用于发现转发建立失败，不证明 Windows 代理或目标网站可用。

该窗口只负责代理，不提供操作 shell；需要另开一个 CMD 登录 Linux：

```bat
ssh -o StrictHostKeyChecking=yes admin@192.168.1.31
```

**本步验收：**按 A02 核对监听和归属。绑定到 `0.0.0.0`、`*` 或非预期地址时不继续使用，也不擅自改服务策略。身份或认证问题交给用户；用户持有的隧道必须提醒保持窗口运行，AI 持有的隧道必须交代会话生命周期。

### P03：在 Linux 验证真实请求（A03、A04）

先验证 curl：

```bash
curl -q --proxy http://127.0.0.1:17890 --noproxy '' \
  --connect-timeout 10 --max-time 30 \
  --fail --silent --show-error \
  --output /dev/null --write-out 'HTTP %{http_code}\n' \
  https://github.com/
```

再验证 Git，只查询标签，不下载或覆盖现有 LinuxCNC 源码：

```bash
env -u no_proxy -u NO_PROXY timeout 45s /usr/bin/git \
  -c http.proxy=http://127.0.0.1:17890 \
  ls-remote --exit-code --tags \
  https://github.com/LinuxCNC/linuxcnc.git refs/tags/v2.9.8
```

这里的 `env -u` 只从这一条 Git 命令的环境中移除代理绕过变量，不修改用户 shell 或永久环境。Git 输出的标签对象哈希不一定等于标签所指的提交哈希，不要与历史构建提交混淆。

APT 使用系统已有的 `/usr/lib/apt/apt-helper`，将 Ubuntu 官方的同一 `InRelease` 索引分别通过 HTTP、HTTPS 下载到本任务的临时目录。以下测试不需要 sudo，不更新系统索引、不安装软件、不修改仓库：

```bash
(
  set -eu
  SSH_SHARE_APT_DIR=$(mktemp -d /tmp/ssh-proxy-share.XXXXXX)
  case "$SSH_SHARE_APT_DIR" in
    /tmp/ssh-proxy-share.??????) ;;
    *) exit 1 ;;
  esac
  trap 'rm -f -- "$SSH_SHARE_APT_DIR/http.InRelease" "$SSH_SHARE_APT_DIR/https.InRelease"; rmdir -- "$SSH_SHARE_APT_DIR"' EXIT

  printf '临时测试目录：%s\n' "$SSH_SHARE_APT_DIR"
  for SSH_SHARE_SCHEME in http https; do
    env -u no_proxy -u NO_PROXY timeout 45s /usr/lib/apt/apt-helper \
      -o Acquire::http::Proxy=http://127.0.0.1:17890 \
      -o Acquire::https::Proxy=http://127.0.0.1:17890 \
      -o Acquire::Retries=0 \
      -o Acquire::http::Timeout=20 \
      -o Acquire::https::Timeout=20 \
      download-file \
      "$SSH_SHARE_SCHEME://ports.ubuntu.com/ubuntu-ports/dists/jammy/InRelease" \
      "$SSH_SHARE_APT_DIR/$SSH_SHARE_SCHEME.InRelease"

    test -s "$SSH_SHARE_APT_DIR/$SSH_SHARE_SCHEME.InRelease"
    test "$(head -n 1 "$SSH_SHARE_APT_DIR/$SSH_SHARE_SCHEME.InRelease")" = \
      '-----BEGIN PGP SIGNED MESSAGE-----'
    wc -c "$SSH_SHARE_APT_DIR/$SSH_SHARE_SCHEME.InRelease"
    sha256sum "$SSH_SHARE_APT_DIR/$SSH_SHARE_SCHEME.InRelease"
  done
)
SSH_SHARE_APT_RC=$?
printf 'apt_transport_test_exit=%s\n' "$SSH_SHARE_APT_RC"
```

验收：整体退出状态为 `0`，两次下载文件都非空且格式检查通过。`trap` 只清理本次两个下载文件及空目录；如果错误路径遗留了其他文件，记录具体位置并检查，不改用递归删除。示例索引是本次用于验证传输的 Ubuntu Jammy 官方文件，不是给其他发行版配置软件源。

**本步验收：**A03、A04 全部取得对应证据才通过。任何下载失败都记录实际错误；证书、仓库签名等问题不能通过关闭校验掩盖。没有需要用户介入的条件时 AI 自行检查；若涉及新增权限、缺失工具安装或代理节点变更则停止对应动作并每次询问一个问题。

### P04：验证关闭与重建（A05）

- 生命周期测试只操作本次创建且已确认归属的隧道。
- 标准入口由用户持有时，另选空闲测试端口，例如 `17891`；新会话仍只监听 `127.0.0.1`，转发到同一个 Windows 代理。
- 请求成功后关闭测试会话，确认测试端口释放；重新建立并再次请求成功，最后关闭测试会话并检查端口释放。
- 不停止用户标准隧道，不对占用进程执行强制终止，不使用 `killall` 或批量关闭 SSH。

本案例在 Windows 独立测试窗口使用以下命令；执行前先确认 Linux 的 `17891` 空闲：

```bat
ssh -o StrictHostKeyChecking=yes -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -R 127.0.0.1:17891:127.0.0.1:7890 admin@192.168.1.31
```

在 Linux 验证测试入口：

```bash
ss -ltn 'sport = :17891'
curl -q --proxy http://127.0.0.1:17891 --noproxy '' \
  --connect-timeout 10 --max-time 30 \
  --fail --silent --show-error \
  --output /dev/null --write-out 'HTTP %{http_code}\n' \
  https://github.com/
```

收到 HTTP 200 后，在这个**独立测试窗口**按 `Ctrl+C`，再检查 `ss -ltn 'sport = :17891'` 不再有监听行。原样重建、再次验证 HTTP 200，最后关闭测试窗口并复查端口释放。主动 `Ctrl+C` 的 SSH 退出码可能非 0，这是人为结束会话，不是下载验证失败；必须结合端口已释放来判定。

**本步验收：**按 A05 同时检查关闭前、关闭后和重建结果；仅“窗口关掉了”不等于端口已释放。测试会话归属无法确认时停止清理并交给用户核对。目标机重启会断开隧道；本任务不为了验证此事实而重启机器。

### P05：复核管理链路并交付（A06）

- 重取 P00 的同类网络快照并比较，核对没有新增全局代理配置。
- 另外建立一次 SSH 会话，复测原先可达的 RDP TCP 端口；不替用户关闭图形会话。
- 保留用户需要的标准隧道，说明当前由谁持有、入口是什么、怎样关闭和重建。
- 将实测证据回写第 4 节；A01～A06 全部符合后才标记本任务通过。未执行或失败项必须保留真实状态。

在 P00 保留变量的同一个 Linux shell 中执行：

```bash
SSH_SHARE_NET_AFTER="$(ip -4 -br addr; ip -4 route show table all; ip -6 -br addr; ip -6 route show table all; ip rule show; readlink -f /etc/resolv.conf; sha256sum /etc/resolv.conf)"
if [ -n "$SSH_SHARE_NET_BEFORE" ] && [ "$SSH_SHARE_NET_BEFORE" = "$SSH_SHARE_NET_AFTER" ]; then
  printf 'linux_network_unchanged=true\n'
else
  printf 'linux_network_unchanged=false\n'
fi
printf '%s\n' "$SSH_SHARE_NET_AFTER" | sha256sum
```

只有输出 `true` 且与基线摘要相同才通过；不一致时检查具体差异及其来源，不自动覆盖配置。Windows 如同时做快照，固定比较字段和排序，剔除连接时长等动态字段，注明实际检查的是 IPv4 还是 IPv6。

**本步验收：**按 A06 对照前后快照和管理服务。若需要实际浏览器/桌面验收，另交给用户操作并注明人工证据，不能将 TCP 检查写成 GUI 通过。

### 日常使用与撤销

curl 和 Git 沿用 P03 的单次参数，不写 `git config --global`，不修改 `.bashrc`，不把系统原有的本机 Mihomo `7897` 入口改掉。

后续另有软件安装授权时，APT 命令携带单次代理选项，例如更新索引：

```bash
sudo apt-get \
  -o Acquire::http::Proxy=http://127.0.0.1:17890 \
  -o Acquire::https::Proxy=http://127.0.0.1:17890 \
  update
```

此命令会修改本地软件包索引，不属于本页的无系统索引变更测试；只在后续任务需要且已经批准时执行。索引传输成功不等于签名验证通过，`update` 也不等于系统升级。

等待代理下载结束后，在**专门建立隧道的 Windows 窗口**按 `Ctrl+C` 即可关闭。独立的 SSH 操作窗口与远程桌面不需要随之关闭。窗口/进程结束、Windows 休眠、链路中断或 Linux 重启都可能使隧道不可用；恢复后先检查端口，再执行 P02/P03，不重复部署系统网络。

不保证所有应用、所有协议或 ping 都经过 HTTP 代理。Windows 端客户端须保持运行且代理可用，使用量计入其当前节点/订阅。

### 人工交接与记录模板

```text
当前步骤：Pxx
当前状态：WAITING_USER
已取得证据：实际检查结果，不含凭据。
请用户做的一件事：输入认证、核对指纹、保持窗口运行或明确一项决策。
需要返回：不含凭据的结果或确认。
继续位置：Pxx 的具体动作。
等待期间不做：未授权的网络、代理客户端或系统配置变更。
```

下面只是空模板，不能当作成功记录：

```yaml
task_id: SSH-PROXY-SHARE
status: NOT_STARTED
date: null
target: null
windows_proxy: null
linux_entry: null
tunnel_owner: null
authorization: null
steps: []
acceptance: []
network_before: null
network_after: null
temporary_artifacts_cleaned: null
retained_session: null
unverified: []
```

每个步骤和验收记录必须含编号、状态、检查时间、实际退出码/结果及证据位置。只有用户确认的信息须标注“用户确认”，不能冒充工具实测；临时会话 PID 也不能当作长期有效标识。

## 4. 历史反馈：实际验证后回写

### 4.1 本次执行：2026-10-28

状态：`PASSED`，仅表示本页限定的临时命令行代理共享通过，不代表整机联网或 LinuxCNC 基底环境已完成。

先写入本页清单，再在目标机实测，最后按真实结果回写。本轮工具输出可确认的总测试时间窗为 **2026-10-28 12:26:53～12:35:18，UTC+08:00**。下表记录该时间窗内的工具实测，不虚构未单独采集的逐命令精确起止时间。

| 步骤 / 验收 | 状态 | 实际操作与证据摘要 |
| --- | --- | --- |
| P00 | `PASSED` | 用户批准新建笔记、临时代理共享实操和回写；目标 `admin@192.168.1.31`，通过已有可信主机记录与交互认证连接；Linux 管理地址为 eth2 的 `192.168.1.31/24`，未配置默认外网路由 |
| P01 / A01 | `PASSED` | Windows 代理为 `127.0.0.1:7890`，监听进程为 `FlClashCore`；经代理访问 GitHub，退出 0、最终 HTTP 200；最后又按文档中的 CMD 命令原样复验成功 |
| P02 / A02 | `PASSED` | 检查发现用户已经运行标准 `17890 → Windows 7890` 隧道，命令与当前目标吻合；Linux 入口只监听 `127.0.0.1:17890`，本轮复用，没有关闭或重复创建它 |
| P03 / A03 | `PASSED` | Linux 经 `17890` 请求 GitHub：HTTP 200、curl 退出 0；Git 查询退出 0，返回 `b723e823854f44e9634928964910b78a48af9407 refs/tags/v2.9.8`；这是标签对象引用，不是新一轮源码编译结果 |
| P03 / A04 | `PASSED` | `/usr/lib/apt/apt-helper` 经 `17890` 分别下载 `http://ports.ubuntu.com/ubuntu-ports/dists/jammy/InRelease` 和对应 HTTPS URL；两次下载退出 0，均为 270087 字节、均有 PGP 签名文件头，整体测试退出 0；未执行 `apt-get update` 或软件安装 |
| P04 / A05 | `PASSED` | 独立 `17891` 测试隧道仅绑定回环地址；第一次请求 HTTP 200、退出 0；主动关闭后确认端口释放；重建后第二次请求 HTTP 200、退出 0，再次关闭后端口释放；两轮主动中断的 Windows SSH 进程退出 1，符合人工关闭预期，用户 `17890` 隧道未受影响 |
| P05 / A06 | `PASSED` | Linux 网络快照前后一致；Windows IPv4 地址、路由、DNS 快照前后一致；新建独立 SSH 执行 `id -un` 返回 `admin`、退出 0；RDP `3389/TCP` 测试前后均可连接；标准入口交付前再测 HTTP 200、退出 0 |

APT 测试文件 SHA-256 均为：

```text
c14060cd8c6d625874dfcb9523a35a395bf4865c28b6b6a82569ef326fe92dc6
```

两份临时下载位于本次专用目录 `/tmp/ssh-proxy-share.IREPn6`，测试后自动清理；再次执行存在性检查确认目录已经不存在，检查退出 0。这些文件是可重新下载的测试材料，不包含用户配置或凭据。

前后网络摘要：

| 对象 | 前后相同的 SHA-256 | 摘要内容 |
| --- | --- | --- |
| Linux | `206c5a8150a6de1d025dfd6a4e8a47871e7c414af9b3e597a7a3abfc86567e24` | P00/P05 所列 IPv4/IPv6 地址、路由、IPv4 策略规则、resolv.conf 目标和内容摘要，保持原输出顺序 |
| Windows | `543b7c239c0d3b23e8d5ca756d24318c608e824aac4fa2073da4695a580150e0` | IPv4 地址、路由和 DNS 的稳定字段，排序后序列化为紧凑 JSON；未声称比较 Windows IPv6 |

Linux 的 DNS 文件内容摘要前后均为 `79854fb1decd49ab3410a332111b07c2bfbe67afecc69ed22148a96e95551b80`。摘要用于本次前后比较，不是未来机器必须达到的固定值。

Windows 摘要字段定义：地址取 `InterfaceIndex/InterfaceAlias/IPAddress/PrefixLength`，按接口索引、地址排序；路由取 `InterfaceIndex/DestinationPrefix/NextHop/RouteMetric`，按接口索引、目标前缀、下一跳排序；DNS 取 `InterfaceIndex/ServerAddresses`，按接口索引排序；依次以 `addresses/routes/dns` 构建对象，`ConvertTo-Json -Depth 6 -Compress` 后按 UTF-8 字节计算 SHA-256，不附加换行。

本次实际记录摘要（不是前面的空模板）：

```yaml
task_id: SSH-PROXY-SHARE
status: PASSED
started_at: "2026-10-28T12:26:53+08:00"
finished_at: "2026-10-28T12:35:18+08:00"
target: "admin@192.168.1.31:22"
windows_proxy: "http://127.0.0.1:7890"
linux_entry: "http://127.0.0.1:17890"
tunnel_owner: user_existing_session
authorization: "用户批准临时隧道验证、临时下载文件及文档回写；未授权扩大成全局联网"
steps_passed: [P00, P01, P02, P03, P04, P05]
acceptance_passed: [A01, A02, A03, A04, A05, A06]
evidence: "本节 4.1 实测表及对应本轮工具输出；单项退出码和实际值见表"
network_before_after_equal:
  linux_snapshot: true
  windows_ipv4_snapshot: true
temporary_artifacts_cleaned: true
retained_session: "用户原有 17890 隧道；Windows 窗口需保持运行"
test_sessions_closed: true
unverified:
  - "Windows IPv6 配置逐项比较"
  - "RDP 图形桌面重新登录与浏览器联网"
  - "每个请求是否都使用机场节点而非规则直连"
  - "完整 APT 源签名检查、索引更新和软件安装"
  - "整机重启或 Windows 休眠后的恢复"
```

交付时本次测试隧道及 AI 的操作会话均已关闭；用户原有标准隧道保持运行。停止方式仍是在用户专门的隧道窗口按 `Ctrl+C`；下次需要时按 P02 重建并按 P03 复验，不需要恢复网口配置。

### 4.2 经验反馈

| 现象或反馈 | 实测结论 | 后续 AI 的执行规则 |
| --- | --- | --- |
| 用户已经建立了 `17890` 隧道 | 标准入口已经可用，不需要重新部署代理或开第二个同端口隧道 | 先检查，再复用；生命周期测试用独立端口，不打断用户窗口 |
| Linux 没有默认外网路由 | curl、Git 和 APT 显式通过回环代理仍成功 | 不为修复这些下载而擅自修改网关、DNS 或 EtherCAT 网口 |
| 远程桌面 Chromium 提示域名解析失败 | 本任务没有让浏览器或整机自动联网；本轮也未执行浏览器验收 | 这是范围边界，不应把命令行代理扩展成未经批准的 TUN/ICS |
| 只看到 SSH 密码提示或本地服务运行 | 不足以证明隧道与真实请求已成功 | 必须核对回环监听、HTTP 最终码、Git 返回和真实退出码 |
| APT 经代理下载成功 | 只证明 HTTP/HTTPS 传输，未运行完整源签名或安装流程 | 保留后续任务的签名和依赖验收，不把传输测试写成系统安装通过 |
| 用户关心永久网口改变 | 本轮快照前后一致，未写网络/永久代理配置 | 清楚区分临时监听、登录记录、下载临时文件与持久网络设置 |

### 4.3 后续 AI 应保留的边界

- 本任务不安装或切换实时内核，不启动 EtherCAT 主站，不绑定网口，不操作伺服。
- 不开启 ICS/TUN，不把用户需要的临时命令行代理扩大成整机联网。
- 不改目标机已部署的 Mihomo 服务或端口，不重写订阅。
- 仓库存在用户其他修改时保持原样；仅修改本页和对应目录入口。

## 参考

- [OpenSSH：反向端口转发与会话参数](https://man.openbsd.org/ssh)
- [OpenSSH：ExitOnForwardFailure 和保活选项](https://man.openbsd.org/ssh_config)
- [curl：代理与最终 HTTP 状态](https://curl.se/docs/manpage.html)
- [Git：单次配置选项](https://git-scm.com/docs/git)
- [Ubuntu 22.04：APT 配置和命令行覆盖](https://manpages.ubuntu.com/manpages/jammy/man5/apt.conf.5.html)
