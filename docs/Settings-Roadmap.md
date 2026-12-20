# VPsing 设置补全路线图

## 目标与边界

VPsing 是 Android 上的日常代理客户端，设置应让用户能解决连接、订阅、节点和诊断问题，不应把代理内核的全部参数直接暴露出来。每个设置都必须有明确的生效时机：立即生效、重载服务、重新连接或重启应用；不能出现仅保存、不生效的开关。

本路线图以 `example/sing-box-for-android` 为参考，但不照搬其多用途工具定位。当前 VPsing 已收敛为 vp_core 单内核，并实现主题、代理模式、测速方式/地址、订阅自动更新、规则库更新、手动应用更新、断线后自动重连、启动后自动连接、分应用代理、DNS/TUN 基础覆写、日志查看与诊断导出。vp_core 暂不支持的高级项会保留入口但置灰，详见下方“当前进度总览”和“T2 实施状态”。

小白向只约束默认值、文案和导航层级，不限制能力范围。vp_core 当前支持或后续规划的能力均应进入实现范围；高风险或低频项放入“高级网络”或“开发者设置”，默认关闭并提供恢复默认值。

## 优先级定义

| 级别 | 含义 | 进入条件 |
| --- | --- | --- |
| T0 | 连接成功率、故障定位和已有占位功能的闭环 | 必须有 Android/内核实现、持久化、UI、重载语义和测试 |
| T1 | 高频的个性化控制，能明显扩大日常可用场景 | T0 稳定，且不增加 Root/Shizuku 等前置条件 |
| T2 | 面向熟悉网络概念的高级选项 | 独立高级页、可恢复默认值、对错误配置有防护 |
| T3 | 特权、企业或非 VPsing 主定位的能力 | 仅在明确的用户需求和完整维护方案下立项 |

### 当前进度总览（2026-11-18）

| 层级 | 状态 | 说明 |
| --- | --- | --- |
| T0 | 基本完成 | 自动重连（30 秒上限、网络恢复立即重试）、启动后自动连接、电池优化引导、诊断快照、日志查看/复制/清空/暂停滚动/分享均已落地；连接相关设置已标明生效时机，其他常用设置仍需逐项盘点。 |
| T1 | 基本完成 | 分应用代理、系统 HTTP 代理、通知实时速率、订阅仅 Wi-Fi/失败重试/失败原因、启动后自动连接、备份恢复前预览均已落地；VPN bypass 不展示。 |
| T2 | 主要用户能力已接入，平台能力仍受限 | 自动选优、日志级别、DNS 上游策略与缓存开关/独立缓存、可映射结构化路由及 loopback 维护 API 已接入；DNS 客户端子网和部分 TUN 能力仍不可用。详见“T2 实施状态”。 |
| T3 | 特权与专家能力仍为规划 | Root 重定向、本地代理服务、原始配置编辑、内存限制、Shizuku 无用户设置实现；Clash API 仅供应用内部 loopback 维护；协议导入已覆盖支持子集。 |

## T0：可靠性与诊断闭环

| 设置项 | 用户可见行为 | 实现要点 | 参考来源 |
| --- | --- | --- | --- |
| 设置生效模型 | 每个条目明确显示“立即生效 / 重新连接后生效”，变更后只执行一次对应动作 | 为 `AppSettings` 增加带类型的设置项；`AppState` 统一处理 reload/reconnect，避免 UI 直接散写 MMKV | 参考项目在每项设置后显式触发 Reload 或 Restart |
| 断线后自动重连 | VPN 异常停止后按退避策略重新连接；用户主动断开绝不重连 | 区分 `startedByUser`、主动停止、权限拒绝和内核错误；初始 2 秒、上限 30 秒、网络恢复后立即尝试 | 参考项目持久化 `startedByUser`，服务状态与启动意图分离 |
| 日志查看与导出 | 设置中进入只读日志页，可暂停滚动、复制、清除和分享脱敏日志 | `KernelService.logStream` 提供日志流，限制内存条数，导出前遮盖订阅 URL、token 和本地路径 | 参考项目的日志页、复制/分享日志能力 |
| 后台运行与电池优化引导 | 设置显示电池优化状态，按需打开系统“忽略电池优化”页面 | 仅引导，不能声称保证后台常驻；在 Android 原生侧查询状态并处理机型差异 | `ServiceSettingsScreen` 的 Background Permission |
| 连接诊断快照 | 一次性展示 VPN 状态、内核版本、当前模式、活动订阅、节点、出口 IP、最近错误和规则库时间 | 复用已有诊断信息；新增“复制诊断信息”，不包含订阅地址和节点密钥 | 参考项目 Core/Log 的故障定位路径 |

T0 验收：飞行模式恢复、进程被系统回收、VPN 权限拒绝、内核启动失败和规则库更新失败均有可解释反馈；日志与诊断足以让用户提交有效问题报告。

## T1：高频控制

| 设置项 | 用户可见行为 | 实现要点 | 参考来源 |
| --- | --- | --- | --- |
| 启动后自动连接 | 应用启动完成、内核初始化和活动订阅就绪后，如用户开启该选项，自动连接上一次活动订阅/节点；默认关闭 | 不使用 `RECEIVE_BOOT_COMPLETED` 或 `BootReceiver`；无订阅、用户上次主动断开或 VPN 权限缺失时不强行连接 | 复用应用启动状态与用户连接意图 |
| 分应用代理 | 关闭、白名单、黑名单三种模式；应用选择页按名称搜索、显示包名，默认隐藏系统应用 | Android `VpnService.Builder` 的 include/exclude 包名由 VPsing 宿主实现；需要原生列举已安装应用及 Android 11+ 可见性策略，保存后重连 VPN | 参考项目 `ProfileOverrideScreen`；Android VPN 侧 `addAllowedApplication`/`addDisallowedApplication` |
| VPN 绕过开关 | 候选能力，不在当前版本展示 | 当前 vp_core 宿主未启用 `builder.allowBypass()`；仅在明确需求和完整测试后进入排期 | 参考项目 Service 的 Allow Bypass |
| 通知样式 | 显示或隐藏通知中的实时上/下行速率；保持系统前台服务通知 | 需要扩展 vp_core 宿主的 Android 前台通知，处理 Android 13 通知权限；该项不控制 VPN 是否有通知 | 参考项目 Dynamic Notification |
| 系统 HTTP 代理 | 对支持 Android 系统 HTTP Proxy 的 TUN 配置提供开关；默认跟随订阅配置 | TUN `platform.http_proxy` 带本地 server/port 时，vp_core 宿主调用 `setHttpProxy`；保存后重连 VPN；不兼容的订阅配置明确提示 | vp_core 宿主与 `VpnService.openTun` |
| 订阅更新策略 | 保留已有开关和时长，补充“仅 Wi-Fi”“失败重试”和“上次失败原因” | 使用 Android 网络能力判断；订阅更新不得阻塞首屏或 VPN 启动 | 参考项目的订阅自动更新概念，结合 VPsing 现有实现 |
| 设置备份与恢复 | 导出不含订阅凭据的应用偏好；恢复前预览并确认 | 使用版本化 JSON；订阅 URL、节点配置、安装包缓存默认不导出 | 参考项目对分应用列表的导入/导出思路 |

T1 验收：分应用白名单/黑名单在重连后由 Android `VpnService` 实际生效；启动后自动连接不会违背用户主动断开的意图；每项有系统权限失败提示。

## T2：高级网络与维护

| 设置项 | 用户可见行为 | 实现要点 | 参考来源 |
| --- | --- | --- | --- |
| DNS 策略 | 默认、使用订阅、手动 DNS 三档；手动模式仅提供 DoH/DoT 地址 | 通过 `VpCoreKernelService` 写入 Clash `dns` 段；先做纯 Dart 校验，再由 `VPCore.checkConfig` 校验，失败不覆盖当前可用配置 | 参考项目将 Core/Profile Override 与主设置分离 |
| DNS 完整策略 | FakeIP、nameserver-policy、default-nameserver、fallback 和近似 IPv6 策略 | 上游策略由 vp_core DNS schema 与运行时 resolver 消费；缓存/独立缓存、客户端子网和 DNS 响应规则仍不可映射 | vp_core `vp-config` DNS schema |
| TUN 网络参数 | MTU、协议栈、自动/严格路由、嗅探、覆盖目标、IPv4/IPv6 地址与路由排除 | 当前 MTU/地址/排除路由生效；协议栈/嗅探/自动严格路由需扩展 vp_core 与 Android 宿主，见能力对齐文档 | vp_core 配置与 Android `VpnService.openTun` |
| 路由策略 | 默认出口、IPv4/IPv6、域名/IP/端口、QUIC 和私网规则；规则集更新周期 | 域名、IP、端口及可映射规则已编译到 Clash 规则；Android 进程、包名、Wi-Fi 与网络类型缺少内核上下文，保持禁用 | vp_core `vp-router` 规则模型 |
| 自动选优参数 | `urltest` 测试 URL、间隔、容差和自动组默认节点 | 已持久化并写入运行配置；修改后重载服务，手动测速仍保持独立逻辑 | vp_core 配置模型与 VPsing 当前 urltest 配置 |
| 日志级别与缓存维护 | trace/debug/info/warn/error；读取内存、活动连接、规则、规则集；刷新 DNS/FakeIP 缓存 | 日志级别保存后重载；维护 API 使用 loopback 与 secret；缓存刷新前二次确认 | vp_core logger 与 Clash API |
| 连接配置覆写 | 对活动订阅添加本地覆写而不修改订阅原文，例如 DNS、路由、TUN 参数 | 采用“订阅原配置 + Clash 覆写补丁”生成 vp_core 运行时配置；切换订阅和更新订阅后重放覆写 | 参考项目 `ProfileOverrideScreen` |
| 更新通道 | 手动检查的稳定版/Beta 版选择；默认稳定版 | GitHub API 分别读取 release/latest 与 prerelease；沿用现有“无自动检查、无自动更新”原则 | 参考项目 Update Track，但去除自动检查/自动安装 |
| 内核维护 | 显示内核版本、内存、活动连接、只读规则和规则集；刷新 DNS/FakeIP 运行时缓存 | 通过已鉴权 loopback API；缓存刷新需确认；不暴露局域网接口 | vp_core Clash API |

T2 验收：任一无效 DNS/TUN/路由覆写都不会让已连接服务失去可恢复路径；DNS、策略组、日志及路由均有配置构建测试；维护 API 带 secret 且仅连接后可用，FakeIP 刷新需确认。

### T2 实施状态（2026-11-18，vp_core 单内核）

VPsing 已移除 sing-box 运行时、`flutter_sing_box` 依赖和 `libbox` 原生库；订阅中的分享链接与 sing-box JSON 仍会转换为 vp_core 可消费的 Clash schema。高级网络页按 `KernelCapabilities` 决定可编辑项。

- 已实现 DNS 三档策略、DoH/DoT 手动服务器、FakeIP。
- 已实现 TUN MTU、接口地址和排除路由。
- 已实现从订阅 sing-box 规则转换为 Clash 字符串规则。
- 高级设置保存前先做纯 Dart 校验，再由原生 `VPCore.checkConfig` 校验运行配置；失败不会覆盖当前配置。
- 已实现手动应用更新通道：关于页可选稳定版/Beta，默认稳定版；仍只在用户操作时检查，不自动下载或安装。
- 已接入 `nameserver-policy`、`default-nameserver`、`fallback` 和 IPv6 AAAA 近似策略；已接入 url-test 测试地址、间隔、容差与日志级别，并在重载时应用。
- 已映射域名、IP、端口等结构化路由；Android 无法提供的进程/包名/Wi-Fi/网络类型条件继续禁用。TUN 协议栈、嗅探、自动/严格路由、DNS 客户端子网和响应规则仍不可用。
- DNS 缓存开关与独立缓存已接入（补丁 0021）：`dns.cache-enabled` 关闭后内核不读不写缓存，`dns.independent-cache: false` 时 policy 子解析器与主解析器共用同一张缓存表。
- 设置生效时机分级（Issue #10 #15）：DNS 与分流规则走内核 `PUT /configs` 热重载，不中断连接；只有 MTU、接口地址、排除路由、分应用代理、系统代理这些 `VpnService.Builder` 入参才需要重连。
- 诊断页新增「检查内核健康状态」：按需探测一次（内核/TUN/控制器/DNS/出口节点/最近转发），不做周期探测、不依赖外部测试网址。诊断报告新增 `Kernel version` / `Kernel commit` / `Kernel build` / `Architecture`。
- 维护入口可读取内存、规则、规则集和连接信息，并在二次确认后刷新 DNS/FakeIP 缓存；API 仅 loopback + secret。
- 导入转换覆盖 XHTTP、HTTPUpgrade、ShadowTLS v3、Juicity 和 OpenVPN TCP 支持子集。

#### vp_core 能力支持矩阵

| 能力 | 当前支持 | 保留但禁用 |
| --- | --- | --- |
| DNS | 订阅/VPsing 默认/手动 DoH/DoT、FakeIP、双栈倾向、缓存开关与独立缓存 | 客户端子网、规则分流、响应规则、默认解析器 |
| TUN | MTU、首个地址、排除路由；实际路由与 DNS 由 Android `VpnService.Builder` 决定 | 协议栈 `stack`、嗅探、覆盖目标、自动/严格路由开关 |
| 路由 | 从订阅 sing-box 规则转换为 Clash 字符串规则 | 结构化路由覆写、逻辑 OR、多字段 AND、`wifi_ssid`/`network_type`/`package_name`/`ip_version`/端口范围等复合条件 |

后续内核/宿主对齐位置和验收标准见 [vp_core-capability-alignment.md](vp_core-capability-alignment.md)。

### 上游内核同步（vp_core v1.7.8，2026-11-18）

- pinned commit 从 `4b4fafdcbfa351cdc3e29c89278efbf68cd469e6` 更新到 `caa94d86e3160566173e1039ce41b9290edf49ce`（tag `v1.7.8`）；`tool/fetch_vpcore.sh`、`.github/workflows/ci.yml` 和 `.github/workflows/release.yml` 已同步。
- 本地补丁 `tool/patches/0001-router-global-outbound.patch` 在新基线仍可干净应用，继续修正全局模式出站优先 `GLOBAL`/`PROXY` 与 select 组的选择。
- 上游新增 XHTTP/HTTPUpgrade/ShadowTLS 外层传输、Juicity 与 OpenVPN 原生客户端，并修复 SS2022/vless/Snell/Hy2/Tuic 与 sing 系互通以及单连接/UDP 流量记账。
- `crates/vp-ffi`、`crates/vp-app/src/api` 与 `mobile/android` 在升级区间无文件变更，vendored `VPCore.kt` 仅更新来源注释；JNI 接口与 Kotlin 调用签名保持不变。
- 影响范围：新协议仅存在于内核，VPsing 设置页尚未暴露；流量统计修复提升诊断准确性。客户端 Dart 代码无需改动，`flutter analyze`、`flutter test`、Rust `cargo test --workspace --locked` 与三 ABI 构建均通过。

### 上游内核同步（vp_core v1.7.11，2026-12-19）

- pinned commit 更新为 `6546b753b39da4283ce4bde178cb8ada7fc4fbf6`（tag `v1.7.11`）；fetch、CI、Release 和 vendored Kotlin wrapper 使用同一版本。
- v1.7.11 新增 Android 出站 socket protect/网络切换通知、DNS/hosts 热重载与 restart-required 报告，并修复 MASQUE 与 SS/SS2022 UDP 等问题；保留 v1.7.10 的批量测速接口。
- Android TUN 由 VPN Service 建立并在启动内核时传入 fd；停 VPN 时先停止内核，再关闭宿主持有的 PFD。断开后内核/API 停止，内核节点测速要求 VPN 已连接。
- 原本地 managed-TUN 补丁 0004 与上游新接口重复，不再应用；其余本地补丁需在 v1.7.11 检查适用性。

维护页另提供经 secret 鉴权的内存、活动连接、规则只读快照和 DNS/FakeIP 缓存刷新；控制器仅绑定 loopback。

## T3：特权与专家能力

> sing-box 运行时已移除；以下条目需通过 vp_core/Android 宿主实现。原插件模型仅作历史参考。

| 项目 | 用户可见行为 | 实现要点 |
| --- | --- | --- |
| Root 自动重定向 | 在已授权 Root 设备上启用透明重定向 | 需要 vp_core/Android 宿主提供重定向能力；必须检测 Root、显示风险、提供停止服务后的回滚 |
| 本地代理服务模式 | VPN 与本地 SOCKS/HTTP 代理服务之间切换 | 需要 vp_core 支持本地服务模式；VPsing 需要补齐 Android manifest、端口冲突检测、局域网暴露确认和服务状态 UI |
| 出站传输调优 | UDP over TCP/stream、MUX、QUIC 拥塞控制、0-RTT、MTU discovery、TLS/SNI/ALPN 等 | 对协议和订阅配置有强依赖；只对匹配的节点类型显示，保留订阅默认与逐项重置 |
| 实验性 Clash API / 外部控制器 | 外部面板或工具控制当前实例仍未开放 | 应用内部仅使用 loopback 与随机 secret 提供只读诊断和维护 API；外部访问尚未开放 |
| 原始配置编辑器 | 对完整 vp_core Clash 配置做查看、编辑、验证、差异与回滚 | 这是全部未结构化配置字段的最终入口；保存前运行 `VPCore.checkConfig` 等价校验，失败时保持上一份运行时配置 |
| 内存限制开关 | 调整内核进程的内存限制策略 | 需要 Android 宿主提供进程级限制；默认不展示，须说明耗电和系统稳定性风险 |
| Shizuku/特权安装 | 在明确授权后提供更高权限的系统操作 | 需独立权限、可用性检测和完整安全审计；不改变当前手动更新的默认流程 |

## 能力覆盖清单

下表确保 vp_core 已支持或规划中的设置不会因导航层级而遗漏。除“更新自动化”外，均应按对应优先级实现。

| 能力域 | 可设置项 | 推荐层级 |
| --- | --- | --- |
| 应用与服务 | 主题、通知实时速率、后台/电池优化、启动后自动连接、自动重连、诊断与日志导出 | T0-T1 |
| VPN 平台 | 分应用白名单/黑名单、系统 HTTP 代理、VPN bypass、IPv4/IPv6 路由、路由排除、MTU、协议栈、严格路由（协议栈/严格路由当前保留但禁用） | T1-T2 |
| 订阅与规则 | 更新间隔、仅 Wi-Fi、失败重试、测速地址、订阅 User-Agent（预设/自定义列表，按订阅绑定，已实现）、自动选优间隔/容差、规则集来源/更新时间/下载出口 | T1-T2 |
| DNS | 服务器、DoH/DoT、缓存、FakeIP、客户端子网、规则分流、响应规则、默认解析器（缓存/子网/策略/规则当前保留但禁用） | T2 |
| 路由 | 默认出口、规则集、域名/IP/端口及可表达的 CEL 匹配；进程/包名/Wi-Fi/网络类型因 Android 上下文缺失保持禁用 | T2 |
| 节点与传输 | TLS/SNI/ALPN、MUX、UDP、QUIC、拥塞控制、0-RTT、协议级 MTU 发现；导入转换支持 XHTTP/HTTPUpgrade、ShadowTLS v3、Juicity 与 OpenVPN TCP 子集 | T2-T3 |
| 内核与实验性功能 | 日志级别和 loopback Clash 维护 API 已用于应用内部；外部 UI、服务模式、自动重定向、内存限制和原始配置编辑仍为规划 | T2-T3 |

## 明确不自动化的参考设置

参考项目提供“自动检查更新、自动下载/静默安装、更新源、GitHub Token”。VPsing 已确定为用户在“设置 - 关于 - 版本”主动触发检查，因此不实现自动检查和自动下载/安装开关。更新轨道、多个来源和 Token 可作为 T2/T3 的手动检查能力，但默认仍使用 GitHub 稳定版。

参考项目的“中国应用自动排除”依赖应用枚举、地区判断和 Shizuku/Root 兼容逻辑。VPsing 的分应用代理先做用户明确选择的白名单/黑名单；自动规则可在 T3 作为可审查的规则包功能，而非隐式行为。

## 建议的设置页信息架构

主页面保持紧凑，T1/T2 功能进入二级页：

1. 外观：主题。
2. 代理方式：规则、全局、直连。
3. 测速：方式、测试链接。
4. 订阅与规则库：更新策略、规则库更新。
5. 连接：自动重连、启动后自动连接、后台运行、电池优化。
6. 应用代理：分应用代理入口和当前模式摘要。
7. 高级网络：DNS、TUN 参数、配置覆写，只在 T2 出现。
8. 诊断：日志、诊断快照、内核与缓存维护。
9. 关于：版本检查、开源许可。

## 实施顺序

先完成 T0 的“设置生效模型”，再做自动重连与日志；这两项会成为后续设置的共同基础。随后做 T1 分应用代理和启动后自动连接。T2 仅在 T0/T1 的重连、诊断和配置补丁经过真机验证后开始，避免高级项把配置状态带回不可解释的分叉。

## 调研依据

- 参考项目设置入口：`example/sing-box-for-android/app/src/main/java/io/nekohasekai/sfa/compose/screen/settings/SettingsScreen.kt`。
- 参考项目应用、服务、核心和配置覆写设置：同目录的 `AppSettingsScreen.kt`、`ServiceSettingsScreen.kt`、`CoreSettingsScreen.kt`、`ProfileOverrideScreen.kt`。
- 参考项目设置数据模型：`example/sing-box-for-android/app/src/main/java/io/nekohasekai/sfa/database/Settings.kt`。
- VPsing 当前设置与占位项：`lib/ui/pages/settings_page.dart`、`lib/data/services/app_settings.dart`。
- 已移除的 sing-box 插件能力仅作历史参考；当前实现以 vp_core 与 Android 宿主为准。
