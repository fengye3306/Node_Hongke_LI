# 本机 EtherCAT 打包配方

本目录只保存针对 Ubuntu Jammy ARM64 的打包输入，不是 EtherCAT 主站源码。

- 主站源码：IgH 官方 `1.6.13`，提交 `61cc654f5b721ddd54df0f58bdd34106d91c5359`。
- 打包模板来源：`https://github.com/linuxcnc-ethercat/ethercat`，提交 `4f9aa6f33c6706ff743b07e978c2ad306599d30f` 中的 `debian/`。
- 本机仅启用 `ec_master`、`ec_generic`，不替换现有网卡驱动。
- ARM64 使用 `--disable-cycles --enable-hrtimer`，不启用依赖 `cpu_khz` 的计数路径；这不改变已验收的内核配置。
- 安装时不自动启动服务；先完成物理口和隔离检查，再显式配置/启动。
- 运行库使用 Debian 标准 ARM64 多架构目录，内核模块交给既有 DKMS 管理。

模板与源码必须分别核对；不能因为使用了打包模板，就将模板来源的开发预览版核心替换进正式主站。构建、安装和运行验收状态以 installation.md 的实际记录为准。

## 本案例已经验证的构建与部署顺序

本机已安装，无须重跑。以下供新的已授权执行核对步骤；目标机、架构、当前内核及其头文件必须先按 installation.md 检查，不能直接复用本机硬件地址。

1. 检出上面的官方固定 tag/提交，将本目录 `debian/` 上传到该源码根目录，检查源码与打包模板的来源分别正确。
2. 以普通用户、系统 PATH、无 Conda 的 Python/库环境执行 `DEB_BUILD_OPTIONS=parallel=4 dpkg-buildpackage -b -uc -us`。实际生成版本 `1.6.13-0jammy2`；不要安装旧试包 jammy1。
3. 在独立临时构建目录预编译与实际 DKMS 配方相同的目标内核模块，检查编译、MODPOST、架构、vermagic；预编译成功不能替代后续实际 DKMS 安装检查。
4. 审查四个精确本地包的内容/安装脚本并记录 SHA-256，以 `apt-get -s --no-install-recommends install` 模拟四包，确认不升级/删除其他包、不拉通用内核。
5. 得到安装授权后以 APT 安装精确四包，保留日志，检查包依赖、`dkms status`、`modinfo`、CLI 和用户库。安装后服务应尚未启动。
6. 按 P10 核对物理口和链路安全隔离，部署逐机核对的配置与启动依赖，再显式 enable/start；实际检查 attached MAC、设备权限、零从站查询成功以及管理链路未变。
7. 继续 P11 动态加载与 P12 重启/最终配置实时性/适用 GUI 复验，不将以上构建或服务状态当作工业设备最终验收。

本机四包为 ethercat-master/ethercat-dkms/libethercat/libethercat-dev，均为 `1.6.13-0jammy2`。只部署 `ec_master`、`ec_generic`；上游构建同时产生的示例模块不在 DKMS 安装清单中。
