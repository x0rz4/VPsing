<p align="center">
  <img src="assets/logo.png" width="112" alt="VPsing logo">
</p>

<h1 align="center">VPsing</h1>

<p align="center">
  <strong>一个安静、易上手的 Android vp_core 客户端</strong><br>
  <strong>A quiet, approachable Android client powered by vp_core.</strong>
</p>

<p align="center">
  <a href="https://github.com/x0rz4/VPsing/releases"><img src="https://img.shields.io/github/v/release/x0rz4/VPsing?display_name=tag&sort=semver" alt="Release"></a>
  <a href="https://github.com/x0rz4/VPsing"><img src="https://img.shields.io/badge/platform-Android-3DDC84" alt="Platform Android"></a>
  <a href="#mit"><img src="https://img.shields.io/badge/license-MIT-4E8CFF" alt="MIT License"></a>
</p>

<p align="center">
  <a href="#中文">中文</a> · <a href="#english">English</a>
</p>

<p align="center">
  <a href="https://x0rz4.github.io/VPsing/"><strong>在线界面预览 / Live Preview</strong></a>
</p>

---

<a id="中文"></a>

## 中文

VPsing 面向希望快速、稳定使用代理的 Android 用户。导入订阅后即可选择节点并连接；常用项保持简洁，网络覆写、DNS 与 TUN 参数集中在独立的高级页面中，默认不改变订阅提供的配置。

> 当前优先支持 Android。请只导入你信任的订阅或配置文件，并了解所在地适用的法律与服务条款。

### 界面预览 / Interface Gallery

<p align="center">
  <img src="docs/proxy-client-ui-design/主界面（深色）.png" width="30%" alt="VPsing 深色主界面 / Dark home screen">
  <img src="docs/proxy-client-ui-design/主界面（浅色）.png" width="30%" alt="VPsing 浅色主界面 / Light home screen">
  <img src="docs/proxy-client-ui-design/节点抽屉（列表视图）.png" width="30%" alt="VPsing 节点列表 / Node list">
</p>
<p align="center">
  <img src="docs/proxy-client-ui-design/节点抽屉（卡片视图）.png" width="30%" alt="VPsing 节点卡片 / Node cards">
  <img src="docs/proxy-client-ui-design/订阅抽屉.png" width="30%" alt="VPsing 订阅管理 / Subscription management">
</p>

点击 [在线界面预览](https://x0rz4.github.io/VPsing/) 可体验设计稿中的连接、节点、订阅和设置交互。该预览是前端演示，不会创建 VPN 连接或处理真实订阅。界面预览不代表实际安装后的真实功能

### 功能

- 订阅链接与本地配置导入，节点选择与规则/全局/直连模式切换。
- 智能、直连 TCP 与内核测速方式；支持全节点测速与可用节点的独立 TCP 测速。
- 自动重连与“启动后自动连接”，始终尊重用户主动断开。
- 分应用代理白名单/黑名单、系统 HTTP 代理、通知栏实时速率与电池优化引导。
- 订阅自动更新策略：更新间隔、仅 Wi-Fi、失败重试与最近失败原因。
- DNS 覆写：保留订阅配置或设置 DoH/DoT 与 FakeIP，支持上游策略、bootstrap 与 fallback；IPv6 选项只控制 AAAA 查询，是近似策略。
- TUN 覆写：支持 MTU、接口地址与排除路由；协议栈、嗅探和自动/严格路由受 vp_core 当前能力限制。
- 连接诊断与脱敏日志导出；内核维护可读取内存、只读规则、规则集与活动连接，并经确认刷新 DNS/FakeIP 缓存；控制器仅监听 loopback 且使用随机 secret。
- 自动选优 URL、间隔、容差和原生日志级别可配置，保存后重载生效。
- 可映射的域名/IP/端口路由及 XHTTP、HTTPUpgrade、ShadowTLS、Juicity、OpenVPN TCP 配置导入。

### 安装

1. 前往 [Releases](https://github.com/x0rz4/VPsing/releases) 下载最新 APK，或从源码自行构建。
2. 大多数手机选择 `arm64-v8a`；不确定设备 ABI 时选择 `universal`。
3. 在 Android 系统安装页确认安装，并在首次连接时授予 VPN 权限。

### 快速开始

1. 打开右上角的订阅管理，导入订阅链接或本地配置文件。
2. 在节点面板选择节点和代理模式。
3. 点击主界面的连接按钮，确认 Android VPN 授权。
4. 需要排查问题时，进入 `设置 → 诊断` 查看、复制或分享已脱敏的日志与连接快照。

### 高级网络设置

高级网络中的改动会先做纯 Dart 校验，再由 vp_core 校验运行配置。校验失败时不会覆盖当前使用中的配置。

> VPsing 已收敛为 vp_core 单内核。DNS IPv6 策略属于 AAAA 查询近似映射；DNS 缓存控制/客户端子网、TUN `stack`/嗅探/自动严格路由，以及 Android 无法提供上下文的进程名、包名、SSID 和网络类型路由仍会禁用并说明原因。

- **DNS**：默认使用订阅配置；启用覆写后可选择 VPsing 默认 DNS 或手动 DoH/DoT，并支持 FakeIP。
- **TUN 参数**：默认完整保留订阅值；开启自定义后，保存会在已连接时短暂重载 VPN，未连接时在下次连接生效。
- **分应用代理**：依赖 Android 的应用可见性权限；请在目标分发渠道发布前确认相关政策。

### 免责声明与合规

VPsing 是开源客户端软件，不运营、不出售、也不提供任何代理节点、订阅链接、网络流量、账号或绕过限制的服务。应用中的连接目标、订阅内容、节点可用性和由此产生的数据处理，均由用户自行选择的第三方服务或配置决定，与本项目维护者无关。

使用者应在安装、导入配置和建立连接前，自行确认并持续遵守所在地及连接目标所在地适用的法律法规、网络与电信监管要求、出口管制规则，以及网络、订阅和内容服务提供方的条款。尤其在对网络连接、跨境数据传输或加密通信有特别规定的司法辖区，使用者应自行取得所需授权。请勿将本项目用于任何违法、侵权、规避监管、未获授权访问或违反第三方服务条款的活动。

本项目按“现状”和“可用”基础提供，不保证任何配置的安全性、合法性、持续可用性、速度、隐私效果或对特定用途的适用性。使用者应自行评估风险、保护设备和配置中的敏感信息，并对使用行为及其后果负责。在适用法律允许的最大范围内，项目维护者不对因使用、无法使用或依赖本项目及其第三方配置而产生的损失承担责任；本声明不排除任何依法不得排除或限制的责任。

本说明不是法律意见。对具体合规问题，请咨询有资质的法律或合规专业人士。

### 开发

环境要求：Flutter SDK（Dart `^3.11.5`）、Android SDK 和 JDK 17。

云端 Linux 打包时，将 Flutter、JDK、Android SDK 和 NDK r28c 加入构建环境。先给 Rust 1.100.0 安装对应的 Android 编译目标和 cargo-ndk。以下命令默认生成 arm64 APK。脚本在独立目录拉取固定版本的内核、应用本仓库的补丁，执行 Rust 测试、Flutter 分析与测试，并检查打包后 APK 中的 JNI 接口。

```bash
rustup target add --toolchain 1.100.0 aarch64-linux-android
cargo +1.100.0 install cargo-ndk --version 3.5.4 --locked
bash tool/build_cloud_android.sh
```

通用包还需安装 `armv7-linux-androideabi` 和 `x86_64-linux-android` 两个目标，然后执行 `bash tool/build_cloud_android.sh universal`。如需排查旧包，可在云端设置 `ANDROID_NDK_HOME` 后执行 `tool/verify_vpcore.sh /path/to/app.apk arm64-v8a`，查看是否缺少当前客户端需要的接口。

单独编译三种架构的内核时，使用以下命令。

```bash
tool/fetch_vpcore.sh
tool/build_vpcore.sh
```

`build_vpcore.sh` 需要 Rust 1.100.0（上游 `rust-toolchain.toml` 钉版）、Android NDK r28+ 与
`cargo-ndk`，产物写入 `android/app/src/main/jniLibs`。当前 pinned 内核为 vp_core v1.7.11
（`6546b753b39da4283ce4bde178cb8ada7fc4fbf6`）；升级上游后需重新执行脚本并重新打包。

```powershell
flutter pub get
flutter analyze
flutter test
```

推送 `v*` 标签会触发 GitHub Actions：运行分析与测试后，构建 ABI 拆分 APK 和 universal APK，并创建 GitHub Release。

### 路线图

- 已完成：vp_core 单内核、连接可靠性、自动选优与日志调优、DNS 上游策略、可映射结构化路由、新协议导入转换、loopback 内核诊断维护、订阅与节点管理、分应用代理与设置备份。
- 仍受限：DNS 缓存/客户端子网/响应规则、TUN 协议栈与嗅探，以及 Android 无法提供的进程/包名/Wi-Fi/网络路由上下文。
- 规划中：Root 重定向、本地代理服务、原始配置编辑与 Shizuku 支持。

详情见 [设置路线图](docs/Settings-Roadmap.md)。

---

<a id="english"></a>

## English

VPsing is an Android client powered by vp_core for people who want a reliable proxy experience without starting from a wall of network options. Import a subscription, choose a node, and connect. Advanced overrides for DNS and TUN live on their own pages and preserve the subscription configuration by default.

> Android is the current priority. Only import subscriptions and configuration files you trust, and comply with applicable laws and service terms.

### Preview

The [live interface preview](https://x0rz4.github.io/VPsing/) demonstrates the connection, node, subscription, and settings interactions shown in the gallery above. It is a front-end demonstration only: it does not create VPN connections or process real subscriptions.

### Highlights

- Import subscription links and local configuration files; select nodes and switch between rule, global, and direct modes.
- Smart, direct TCP, and core-backed latency modes, with full-group testing and independent TCP tests for eligible nodes.
- Auto reconnect and optional connect-on-launch behavior that always respects a manual disconnect.
- Per-app include/exclude lists, system HTTP proxy support, live notification rates, and battery-optimization guidance.
- Subscription refresh controls for interval, Wi-Fi-only updates, retries, and the latest failure reason.
- DNS overrides: preserve subscription policy or configure DoH/DoT, FakeIP, nameserver policy, bootstrap, and fallback. IPv6 selection approximates AAAA lookup only.
- TUN overrides for MTU, interface addresses, and excluded routes. Stack, sniffing, and auto/strict routing depend on current vp_core capabilities.
- Connection diagnostics, sanitized log export, and settings backup/restore.

### Install

1. Download the newest APK from [Releases](https://github.com/x0rz4/VPsing/releases), or build from source.
2. Choose `arm64-v8a` for most phones, or `universal` when the device ABI is unknown.
3. Confirm installation in Android and grant VPN permission on the first connection.

### Getting Started

1. Open Subscription Management from the upper-right corner and import a subscription link or local configuration file.
2. Open the node panel to choose a node and proxy mode.
3. Tap the connection control on the home screen and approve Android VPN permission.
4. For troubleshooting, open `Settings → Diagnostics` to inspect, copy, or share a sanitized log and connection snapshot.

### Advanced Network Settings

Changes in Advanced Network are validated in pure Dart and then by vp_core before they replace the active configuration. A failed validation never replaces the active configuration.

> VPsing uses vp_core as its only Android kernel. IPv6 DNS is an approximation. DNS cache/client subnet, TUN stack/sniffing/auto-strict routing, and Android-inaccessible process/package/network route matches remain unavailable.

- **DNS** keeps the subscription by default. When overridden, choose the VPsing preset or a manual DoH/DoT endpoint; FakeIP is supported.
- **TUN settings** preserve all subscription values until custom overrides are enabled. Saving while connected briefly reloads the VPN; otherwise, changes apply on the next connection.
- **Per-app proxy** relies on Android package visibility. Review the target store policy before distribution.

### Disclaimer and Compliance

VPsing is open-source client software. It does not operate, sell, or provide proxy nodes, subscription links, network traffic, accounts, or any service intended to bypass restrictions. Connection targets, subscription content, node availability, and any resulting data processing are determined by third-party services or configurations selected by the user, not by this project or its maintainers.

Before installing the app, importing a configuration, or connecting, users are responsible for determining and continuously complying with the laws and regulations of their location and the connection destination, including network and telecommunications rules, export-control requirements, and the terms of network, subscription, and content providers. This is especially important in jurisdictions with specific requirements for network connections, cross-border data transfers, or encrypted communications. Do not use VPsing for unlawful, infringing, regulatory-evasion, unauthorized-access, or third-party-terms-violating activity.

The project is provided on an "as is" and "as available" basis. It makes no warranty that any configuration is secure, lawful, continuously available, fast, private, or fit for a particular purpose. Users must assess their own risks, protect devices and sensitive configuration data, and remain responsible for their use and its consequences. To the maximum extent permitted by applicable law, the maintainers are not liable for loss arising from use of, inability to use, or reliance on this project or third-party configurations; nothing here excludes liability that cannot lawfully be excluded or limited.

This notice is not legal advice. Seek qualified legal or compliance advice for a specific situation.

### Development

Requirements: Flutter SDK (Dart `^3.11.5`), Android SDK, and JDK 17.

```powershell
flutter pub get
flutter analyze
flutter test
```

Pushing a `v*` tag triggers GitHub Actions. The workflow runs analysis and tests, builds split and universal APKs, and creates a GitHub Release.

### Roadmap

- Done: vp_core-only Android kernel, connection resilience, diagnostics, URL-test and log tuning, DNS upstream policies, mapped structured routes, supported protocol conversions, authenticated kernel maintenance, subscriptions and nodes, per-app proxy, and settings backup.
- Remaining limitations: DNS cache/client subnet/response rules, TUN stack/sniffing, Android-inaccessible process/package/Wi-Fi/network route context, and exact IPv4/IPv6 preference.
- Planned: Root redirect, local proxy service mode, raw configuration editing, and Shizuku support.

See the [Settings Roadmap](docs/Settings-Roadmap.md) for detail.

## 致谢

本项目的上游基础：[FLsing](https://github.com/WEP-56/FLsing)，感谢原作者的开源工作。

本项目的 Android 代理内核：[vp_core](https://github.com/mateo-ki/vp_core)
使用 pinned v1.7.11 源码与适配后的本地补丁队列构建。

## MIT

MIT License，见 [LICENSE](LICENSE)。上游 FLsing 同样以 MIT 许可发布，本项目的修改与分发遵循相同许可。
