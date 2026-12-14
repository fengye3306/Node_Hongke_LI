# Linux装机

新装 Linux 主机后，通过以下配置完成日常使用环境的初始化。

## 1. 初步连接 SSH

以下以 Ubuntu/Debian、systemd 和 NetworkManager 为例，介绍 Windows 通过网线连接 Linux 主机、设置固定 IP 并使用 SSH 登录的流程。

首次配置在 Linux 主机本机终端执行；安装软件时需能访问软件源。示例 IP、网卡名和用户名按实际环境替换。

### 1.1 Windows 设置固定 IP

按 `Win + R`，输入：

```text
ncpa.cpl
```

找到连接 Linux 主机的以太网网卡，进入“属性 → Internet 协议版本 4（TCP/IPv4）→ 属性”，填写：

| 设置项 | 值 |
| --- | --- |
| IP 地址 | `192.168.1.10` |
| 子网掩码 | `255.255.255.0` |
| 默认网关 | 留空 |
| 首选、备用 DNS | 留空 |

两端直连网卡使用同一网段；其他网卡、Wi-Fi 使用不同网段。

### 1.2 Linux 设置永久固定 IP

在 Linux 本机终端查看网卡名称，找到插入网线的以太网接口，并确认由 NetworkManager 管理（状态不是 `unmanaged`）：

```bash
nmcli device status
```

将下面的 `enp1s0` 替换为实际网卡名，在同一终端执行。首次创建 `wired-direct` 连接配置，只需执行一次：

```bash
NET_IFACE="enp1s0"

sudo nmcli connection add type ethernet \
  con-name wired-direct \
  ifname "$NET_IFACE" \
  ipv4.method manual \
  ipv4.addresses 192.168.1.31/24 \
  ipv4.never-default yes \
  ipv6.method link-local \
  ipv6.never-default yes \
  connection.autoconnect yes \
  connection.autoconnect-priority 100
```

启用配置并查看 IP：

```bash
sudo nmcli connection up wired-direct
ip -4 -br addr show "$NET_IFACE"
```

确认该网卡显示 `192.168.1.31/24`。配置会保存到磁盘，重启后自动连接；直连网卡不设置网关和 DNS，其他网卡保留原配置。

### 1.3 Linux 安装并启用 SSH

在 Linux 执行：

```bash
sudo apt update
sudo apt install -y openssh-server
sudo systemctl enable --now ssh
sudo systemctl is-active ssh
```

最后一条命令显示 `active`，表示 SSH 服务已启动，并已设置开机自启。

### 1.4 Windows 登录 Linux

在 Linux 查看当前用户名：

```bash
whoami
```

在 Windows 的 CMD 或 PowerShell 执行，将 `user` 替换为上面查询到的用户名：

```powershell
ssh user@192.168.1.31
```

首次连接核对主机指纹后输入 `yes`，再输入对应 Linux 用户的登录密码。输入密码时屏幕不显示字符，输入完成后按回车。

后续登录仍使用上面这一条命令，两端固定 IP 在重启后继续生效。

参考：[NetworkManager 静态 IP 配置](https://www.networkmanager.dev/docs/api/latest/nmcli-examples.html)、[Ubuntu OpenSSH Server](https://ubuntu.com/server/docs/how-to/security/openssh-server/)。

## 2. 配置远程桌面

沿用上一节的 Ubuntu/Debian 环境，目标 Linux 已有图形桌面，固定 IP 为 `192.168.1.31`，Windows 已能通过 SSH 登录。

在 Linux 安装 xrdp 后，Windows 可使用自带的“远程桌面连接”登录。以下 Linux 命令直接粘贴到从 Windows 登录目标主机的 SSH 终端中执行。

### 2.1 安装远程桌面服务

安装 xrdp、Xorg 会话组件及相关依赖，并为服务账号配置证书读取权限：

```bash
sudo apt install -y xrdp xorgxrdp dbus-x11 ssl-cert &&
sudo usermod -aG ssl-cert xrdp
```

### 2.2 配置 Xorg 虚拟显卡

本教程使用 `xrdpdev` 虚拟显卡提供远程桌面。在远程 Xorg 配置中禁用本地 GPU 的自动加入，避免远程会话加载本地显卡并尝试访问本地控制台。

先备份 `/etc/X11/xrdp/xorg.conf`，再加入 `AutoAddGPU "off"` 和 `GPUDevice ""`：

```bash
sudo cp -a /etc/X11/xrdp/xorg.conf "/etc/X11/xrdp/xorg.conf.bak.$(date +%Y%m%d-%H%M%S)" &&
sudo sed -i \
  -e '/^[[:space:]]*Option[[:space:]]*"AutoAddGPU"/d' \
  -e '/^[[:space:]]*GPUDevice[[:space:]]/d' \
  -e '/^[[:space:]]*Option[[:space:]]*"AutoAddDevices"/a\    Option "AutoAddGPU" "off"' \
  -e '/^[[:space:]]*Device[[:space:]]*"Video Card (xrdpdev)"/a\    GPUDevice ""' \
  /etc/X11/xrdp/xorg.conf
```

以上命令适用于软件包默认的 `xrdpdev` 配置，其中应有 `Option "AutoAddDevices" "off"` 和 `Device "Video Card (xrdpdev)"` 两行，分别作为插入位置。执行后，`ServerFlags` 段包含 `Option "AutoAddGPU" "off"`，`Screen` 段包含 `GPUDevice ""`。完成后继续下一节，统一启动服务。

### 2.3 配置日志与开机自启

备份配置，将日志路径设置为 `/var/log/xrdp.log`，并创建服务的自定义配置目录：

```bash
sudo cp -a /etc/xrdp/xrdp.ini "/etc/xrdp/xrdp.ini.bak.$(date +%Y%m%d-%H%M%S)" &&
sudo sed -i 's|^[[:space:]]*LogFile[[:space:]]*=.*|LogFile=/var/log/xrdp.log|' /etc/xrdp/xrdp.ini &&
sudo install -d -m 0755 /etc/systemd/system/xrdp.service.d
```

添加启动前初始化：每次 xrdp 启动前自动创建日志文件并设置权限，已有日志内容会保留。即使 `/var/log` 使用 zram 等易失存储、日志文件在重启后丢失，也能在服务启动时重新创建。

```bash
sudo tee /etc/systemd/system/xrdp.service.d/20-log-file.conf >/dev/null <<'EOF'
[Unit]
RequiresMountsFor=/var/log

[Service]
ExecStartPre=+/usr/bin/touch /var/log/xrdp.log
ExecStartPre=+/usr/bin/chown xrdp:adm /var/log/xrdp.log
ExecStartPre=+/usr/bin/chmod 0640 /var/log/xrdp.log
EOF
```

重新加载服务配置，设置开机自启并启动服务：

```bash
sudo systemctl daemon-reload &&
sudo systemctl enable xrdp &&
sudo systemctl restart xrdp-sesman xrdp
```

### 2.4 放行远程桌面端口

xrdp 默认使用 TCP `3389`。如果系统安装了 UFW，执行以下命令，为当前 Windows 客户端创建放行规则：

```bash
if command -v ufw >/dev/null 2>&1; then
  sudo ufw allow from "${SSH_CONNECTION%% *}" to any port 3389 proto tcp
fi
```

`${SSH_CONNECTION%% *}` 获取当前 SSH 客户端的 IP，因此这段命令应在从 Windows 登录的 SSH 终端中执行。

### 2.5 确认服务与端口

在 SSH 终端执行：

```bash
sudo systemctl is-active xrdp xrdp-sesman
sudo ss -ltnp 'sport = :3389'
whoami
```

确认两个服务分别输出 `active`，且 `3389` 端口显示 `LISTEN`。记住 `whoami` 输出的 Linux 用户名。

在 Windows PowerShell 执行：

```powershell
Test-NetConnection 192.168.1.31 -Port 3389
```

`TcpTestSucceeded : True` 表示 Windows 能够访问目标远程桌面端口。

### 2.6 Windows 连接远程桌面

远程登录前，先将准备使用的 Linux 用户从目标主机的本地图形桌面注销，而非锁屏，以避免同名用户的图形会话冲突。SSH 可以保持连接。

Windows 按 `Win + R`，输入：

```text
mstsc /v:192.168.1.31
```

进入 xrdp 登录界面后填写：

| 项目 | 内容 |
| --- | --- |
| Session | `Xorg` |
| Username | `whoami` 查询到的 Linux 用户名 |
| Password | 对应 Linux 用户的登录密码 |

如果出现证书提示，核对连接目标及证书信息后继续。登录成功后即可操作远程桌面。

### 2.7 登录界面的会话选项

| 选项 | 作用 |
| --- | --- |
| **Xorg** | 使用 Xorg 创建远程桌面会话；本教程选择此项，所需的 `xorgxrdp` 已在前面安装 |
| Xvnc | 使用 VNC 服务端创建虚拟桌面，再通过 RDP 显示；需配置相应 VNC 服务端 |
| vnc-any | 转接到已有的 VNC 服务，需要提供其地址、端口和认证信息 |
| neutrinordp-any | 转接到另一个 RDP 服务，需相应的 NeutrinoRDP 模块支持 |

本教程的 Xorg 方式提供独立的远程桌面会话，不同步目标显示器上正在显示的本地图形会话。

### 2.8 重启后验证

确认当前能正常登录远程桌面后，保存目标主机上的工作，再在 SSH 终端执行：

```bash
sudo reboot
```

SSH 会断开。待目标主机启动完成后，在 Windows PowerShell 检查远程桌面端口：

```powershell
Test-NetConnection 192.168.1.31 -Port 3389
```

确认 `TcpTestSucceeded : True`，再打开远程桌面并使用原来的 Linux 用户登录：

```powershell
mstsc /v:192.168.1.31
```

重启后仍能成功登录，才完成开机自启与远程桌面的验证。

参考：[xrdp 官方说明](https://github.com/neutrinolabs/xrdp)、[Xorg 虚拟显卡配置](https://github.com/neutrinolabs/xorgxrdp/blob/devel/xrdpdev/xorg.conf)、[xrdp 0.9.17 日志与会话配置](https://github.com/neutrinolabs/xrdp/blob/v0.9.17/xrdp/xrdp.ini.in)、[同名用户图形会话说明](https://github.com/neutrinolabs/xrdp/discussions/2365)、[systemd 启动前命令说明](https://www.freedesktop.org/software/systemd/man/249/systemd.service.html)。




