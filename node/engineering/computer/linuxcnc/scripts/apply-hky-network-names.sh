#!/bin/bash
# 仅用于已核对的 hky 实例；其他主机须重新识别物理路径并审查方案。
# 不热改名、不应用网络、不重启；重启由执行者在检查输出后另行执行。
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C

[[ $EUID -eq 0 ]] || { echo '需要已授权的 root 权限。' >&2; exit 1; }
lcnc_configs=$(readlink -f "${1:?请提供 hky-network 配置目录}")
lcnc_kernel=5.10.160-rt89-rockchip-rk3588-lcnc1
[[ $(hostname) == hky && $(uname -r) == "$lcnc_kernel" ]]
[[ $(cat /sys/kernel/realtime) == 1 ]]
[[ -d /sys/devices/platform/fe190000.pcie/pci0004:40/0004:40:00.0/0004:41:00.0 ]]
[[ -d /sys/devices/platform/fe1c0000.ethernet ]]
[[ -d /home/admin/linuxcnc-base-env ]]

# 不覆盖其他执行者新增的命名或专用口配置；发现变化时停止重新审查。
for lcnc_target in \
    /etc/systemd/network/10-lcnc-management.link \
    /etc/systemd/network/10-lcnc-ethercat.link \
    /etc/NetworkManager/conf.d/90-lcnc-ethercat-unmanaged.conf; do
    [[ ! -e "$lcnc_target" && ! -L "$lcnc_target" ]]
done
/usr/bin/python3 - <<'PY'
from pathlib import Path
import yaml

expected = {"network": {"version": 2, "renderer": "NetworkManager", "ethernets": {
    "eth1": {"dhcp4": True},
    "eth2": {"dhcp4": False, "addresses": ["192.168.1.31/24"]},
}}}
actual = yaml.safe_load(Path("/etc/netplan/orangepi-default.yaml").read_text())
assert actual == expected, "现有 Netplan 已变化，停止覆盖并重新审查"
for directory in ("/etc/netplan", "/run/netplan", "/lib/netplan"):
    others = [p for p in Path(directory).glob("*.yaml")
              if str(p) != "/etc/netplan/orangepi-default.yaml"]
    assert not others, f"发现额外 Netplan 文件，先审查：{others}"
PY

lcnc_run=$(mktemp -d /home/admin/linuxcnc-base-env/network-naming-20261028-XXXXXX)
exec > >(tee "$lcnc_run/deploy.log") 2>&1
echo "操作记录目录：$lcnc_run"
date -Is
uname -r
cat /proc/sys/kernel/random/boot_id
ip -br addr

# 隔离生成只验证配置，不修改活动网络。
install -d -m 0755 "$lcnc_run/stage/etc/netplan"
install -m 0600 "$lcnc_configs/orangepi-default.yaml" \
    "$lcnc_run/stage/etc/netplan/orangepi-default.yaml"
netplan generate --root-dir "$lcnc_run/stage"
/usr/bin/python3 - "$lcnc_run/stage" <<'PY'
import configparser
from pathlib import Path
import sys

profiles = list(Path(sys.argv[1]).glob("run/NetworkManager/system-connections/*.nmconnection"))
assert len(profiles) == 1, profiles
profile = configparser.ConfigParser(interpolation=None)
profile.read(profiles[0])
assert profile["connection"]["interface-name"] == "mgmt0"
assert profile["ipv4"]["method"] == "manual"
assert profile["ipv4"]["address1"].rstrip(";") == "192.168.1.31/24"
assert not profile["ipv4"].get("gateway")
assert not profile["ipv4"].get("dns")
assert profile["ipv6"]["method"] in ("ignore", "disabled")
print("隔离 Netplan 检查通过：mgmt0，192.168.1.31/24，无网关/DNS")
PY

# 保存本轮正在使用的 RT 启动文件，不把旧非 RT 备份误当成本轮备份。
install -d -m 0700 "$lcnc_run/backup"
cp -a /etc/netplan/orangepi-default.yaml "$lcnc_run/backup/"
cp -a "/boot/initrd.img-$lcnc_kernel" /boot/uInitrd "$lcnc_run/backup/"
cmp /etc/netplan/orangepi-default.yaml "$lcnc_run/backup/orangepi-default.yaml"
cmp "/boot/initrd.img-$lcnc_kernel" "$lcnc_run/backup/initrd.img-$lcnc_kernel"
cmp /boot/uInitrd "$lcnc_run/backup/uInitrd"
sha256sum /boot/Image /boot/dtb/rockchip/rk3588-orangepi-5-plus.dtb \
    | tee "$lcnc_run/boot-invariants.sha256"

# 只更新持久文件，不执行 netplan apply、udev trigger 或 NM restart。
install -d -m 0755 /etc/systemd/network /etc/NetworkManager/conf.d
install -m 0644 "$lcnc_configs/10-lcnc-management.link" /etc/systemd/network/
install -m 0644 "$lcnc_configs/10-lcnc-ethercat.link" /etc/systemd/network/
install -m 0644 "$lcnc_configs/90-lcnc-ethercat-unmanaged.conf" /etc/NetworkManager/conf.d/
install -m 0600 "$lcnc_configs/orangepi-default.yaml" /etc/netplan/orangepi-default.yaml
netplan generate
NetworkManager --print-config | grep -A2 '^\[device-lcnc-ethercat\]'

# 板卡从 initramfs 开始命名，必须更新本次实际启动的 uInitrd。
update-initramfs -u -k "$lcnc_kernel"
unmkinitramfs "/boot/initrd.img-$lcnc_kernel" "$lcnc_run/initramfs-check"
for lcnc_link in 10-lcnc-management.link 10-lcnc-ethercat.link; do
    mapfile -t lcnc_found < <(find "$lcnc_run/initramfs-check" -type f -name "$lcnc_link")
    [[ ${#lcnc_found[@]} -eq 1 ]]
    cmp "/etc/systemd/network/$lcnc_link" "${lcnc_found[0]}"
done
tail -c +65 /boot/uInitrd | cmp - "/boot/initrd.img-$lcnc_kernel"
sha256sum -c "$lcnc_run/boot-invariants.sha256"
sha256sum /boot/uInitrd "/boot/initrd.img-$lcnc_kernel" \
    | tee "$lcnc_run/boot-after.sha256"
sync
echo '持久配置及启动文件检查通过；当前连接未热改，尚需重启验收。'
echo "操作记录目录：$lcnc_run"
