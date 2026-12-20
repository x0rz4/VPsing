# vp_core 能力对齐与后续内核/插件修改指南

## 1. 背景

VPsing 已从“vp_core 默认 + sing-box 回退”收敛为 **Android + vp_core 单内核**：

- 已删除 `flutter_sing_box` 依赖、`SingBoxService`、`SingBoxKernelService` 和 `libbox` 原生库。
- 保留 sing-box 作为**输入格式**的解析与转换能力：分享链接、sing-box JSON 仍会转换为 vp_core 使用的 Clash schema。
- vp_core 使用 pinned v1.7.11 源码；Android 启动时由 VpnService 建立并注入 TUN fd，旧 managed-TUN 补丁 0004 已被上游接口取代。
- 高级网络页通过 `KernelCapabilities` 决定哪些项可编辑。

本文档记录：当前禁用项、后续需要修改的内核/宿主位置、启用顺序和验收标准。

## 2. 当前运行时分工

| 层 | 责任 | 主要文件 |
| --- | --- | --- |
| 输入解析 | 分享链接 → sing-box outbound JSON | `lib/data/services/subscription_parser.dart` |
| 格式转换 | sing-box JSON → vp_core Clash schema | `lib/data/services/kernel/singbox_to_clash.dart` |
| 配置构建 | 订阅配置 + 本地覆写 → 运行时配置 | `lib/data/services/kernel/clash_config_builder.dart`、`vp_core_kernel_service.dart` |
| 能力矩阵 | 描述 vp_core 当前支持边界 | `lib/core/kernel/kernel_capabilities.dart` |
| 校验 | 纯 Dart 校验 + 原生 `VPCore.checkConfig` | `advanced_network_settings_validator.dart`、`VpnController.validate` |
| UI | 按能力矩阵启用/禁用设置 | `advanced_network_page.dart`、`route_settings_page.dart` |

## 3. 当前保留但禁用的能力

| 能力 | 当前处理 | 原因 |
| --- | --- | --- |
| DNS 客户端子网 | 输入框禁用 | vp_core Clash DNS schema 未消费该字段 |
| DNS 缓存/独立缓存 | 已接入（补丁 0021） | `dns.cache-enabled` / `dns.disable-cache` / `dns.independent-cache` 由内核消费 |
| DNS 规则分流/响应规则 | 暂无编辑入口 | vp_core schema 未支持 |
| TUN 协议栈 | 下拉框禁用 | Android 宿主未暴露 stack 选择 |
| TUN 嗅探/覆盖目标 | 开关禁用 | vp_core 当前 TUN 链路未消费 |
| TUN 自动/严格路由 | 开关禁用 | 由 Android `VpnService.Builder` 决定，当前不可覆写 |
| 进程名、进程路径 | Android 暂不支持 | 固定版本的进程查询在 Android 返回空 |

已保存的禁用项不会丢失；恢复默认会清除对应覆写值。

## 3.1 vp_core 能力接入状态

| 能力 | vp_core 证据 | 本次处理 |
| --- | --- | --- |
| url-test 间隔/容差/测试 URL | `GroupCfg` 的 `url`、`interval`、`tolerance` | 已接入，默认节点排在组成员首位 |
| 日志级别 | 配置 `log-level` 与 `VPCore.setupLogger` | 已接入，保存后重载原生过滤器 |
| DNS 解析策略近似 | `DnsConfig.ipv6` 与顶层 `ipv6` | 已接入；`preferIpv4` / `ipv4Only` 关闭 AAAA，`preferIpv6` / `ipv6Only` 开启 AAAA。开启后仍可返回 IPv4，且无优先顺序保证。 |
| DNS nameserver-policy / default-nameserver / fallback | `DnsConfig` 对应字段 | 已接入；订阅模式保留订阅字段，其他模式在 DNS 页用 JSON 覆写。`default-nameserver` 用作引导解析，填写 IP 或 IP 加端口。 |
| 域名/后缀/关键字/IP/端口/进程路由 | Clash 字符串规则与 `EXPR` CEL 规则 | 已接入域名、后缀、关键字、目标 CIDR 和端口范围。UDP 443 限制使用 `EXPR`；Android 缺少进程查询。 |
| IP 版本约束 | CEL `dst.ip` / `src.ip` | 使用不触发解析的 IPv4/IPv6 CIDR 规则，仅匹配已知目标 IP。 |
| XHTTP / HTTPUpgrade / ShadowTLS | `XhttpOpts`、`ShadowTlsCfg`、transport 字段 | 已接入 XHTTP 与 HTTPUpgrade 分享链接、Clash 配置和 ShadowTLS v3 的 SS 插件及兼容的 detour 转换 |
| Juicity | `ProxyKind::Juicity` | 已接入 `juicity://`、JSON 转换和 Clash 配置 |
| OpenVPN | `ProxyKind::OpenVpn` | 支持内核规定的 TCP Clash 配置及结构化 JSON 转换；无标准分享链接和原生 `.ovpn` 导入 |
| 内存、只读规则与连接诊断 | `GET /memory`、`GET /rules`、`GET /providers/rules`、`GET /connections` | 已接入设置页的诊断快照；控制器仅监听回环地址，使用随机 secret 鉴权 |
| DNS 与 FakeIP 缓存刷新 | `PUT /dns/flush`、`POST /cache/fakeip/flush` | 已接入；两项均需确认，刷新 FakeIP 时也清除 DNS 缓存 |
| 批量节点延迟探针 | `POST /proxies/delay`（v1.7.10 新增） | 已接入；全节点内核测速在成员均为真实出站时使用，嵌套策略组或旧内核 404 回退 `/group/{name}/delay` |

仍然不能映射的项：`wifi_ssid`、`network_type`、`package_name` 没有 vp_core CEL 上下文；DNS 客户端子网与响应规则仍缺少内核字段。保留禁用并继续在 UI 提示。

已经补齐的项（补丁 0021）：`dns.cache-enabled` / `dns.disable-cache`（缓存总开关，关闭后解析器既不读也不写缓存）、`dns.independent-cache`（false 时 nameserver-policy 子解析器与主解析器共用同一张缓存表）。`KernelCapabilities.dnsCacheControl` 已置 true，高级网络页的缓存开关不再置灰。

热重载相关的内核改动（同属 0021）：
- TUN 数据面改读 `DnsRuntimeHandle` 实时快照（上游/hosts/过滤名单/ipv6/Fake-IP 开关），DNS 热重载后 TUN 立即生效，不再需要重建。
- rule-provider 批量刷新任务的句柄登记进 `BackgroundTasks`；`commit_reload` 只停 rule-provider 那一代（`abort_rule_refresh`）再按新配置重建，避免旧规则被 swap 进新 Router。proxy-provider 的刷新任务单独登记（`register_proxy`），跨热重载存活。
- 日志级别随配置热重载同步（`vp-app::logger::set_log_level`）。
- `GET /configs` 增加 `last_forward_ms` / `idle_seconds` / `active_connections` / `exit_outbound`，供宿主做按需健康检查（不做周期探测）。

## 4. 后续修改路径

### 4.1 DNS 客户端子网、缓存、策略、规则

需要同时修改：

1. `third_party/vp_core/crates/vp-config`：扩展 DNS schema，至少支持 `client_subnet`、缓存开关、策略、规则列表和响应规则。
2. `third_party/vp_core/crates/vp-app`：确保 Clash API/配置加载能读写新增字段。
3. `lib/data/services/kernel/clash_config_builder.dart`：把 `AdvancedNetworkSettings` 的 DNS 字段写入 vp_core 配置。
4. `lib/core/kernel/kernel_capabilities.dart`：将对应布尔项改为 `true`。
5. `lib/ui/pages/advanced_network_page.dart`：能力开启后恢复控件可编辑，并移除限制提示。

验收：

- 手动 DoH/DoT、FakeIP、客户端子网、缓存开关同时生效。
- 无效 DNS 配置被 `VPCore.checkConfig` 拒绝，旧配置不被覆盖。
- 诊断报告不再出现对应限制项。

### 4.2 TUN 协议栈、嗅探、自动/严格路由

需要同时修改：

1. `third_party/vp_core/crates/vp-config`：补充 TUN `stack`、`sniff`、`sniff_override_destination`、`auto_route`、`strict_route` 等配置消费。
2. `android/app/src/main/kotlin/com/vpsing/vpsing/vpcore/VpCoreVpnService.kt`：确认 Android `VpnService.Builder` 能映射的字段；无法映射的项必须在 UI 说明“Android 平台不支持”，而不是伪装生效。
3. `lib/data/services/kernel/kernel_config_models.dart` / `vp_core_kernel_service.dart`：把设置传入 `VpnLaunchOptions` 与运行时配置。
4. `KernelCapabilities` 与高级网络页按平台/内核能力分别启用。

验收：

- 支持的字段在真机连接后由 TUN 实际生效。
- Android 无法支持的字段不显示为可编辑，或明确标注平台限制。
- 切换 stack/严格路由后重连不会导致 VPN 无法恢复。

### 4.3 结构化路由与复合匹配

需要同时修改：

1. `third_party/vp_core/crates/vp-router`：增加结构化规则模型，至少支持逻辑 OR、多字段 AND、端口范围、`wifi_ssid`、`network_type`、`package_name`、`ip_version`。
2. `third_party/vp_core/crates/vp-app/src/api`：让 Clash API/schema 接受新增规则字段。
3. `lib/data/services/kernel/singbox_to_clash.dart` / `clash_config_builder.dart`：把 `RouteOverrideSettings` 转换为 vp_core 规则。
4. `lib/core/kernel/kernel_capabilities.dart`：启用 `structuredRoute` / `compositeRouteMatch`。
5. `route_settings_page.dart`：恢复编辑、拖动和保存。

验收：

- 规则顺序、启停、删除、拖动后配置可重建。
- 无效 outbound/rule-set 引用被拒绝。
- 规则模式、全局模式、直连模式互不污染。

### 4.4 新协议与传输能力

vp_core v1.7.11 已接入 XHTTP/HTTPUpgrade 分享链接与 Clash 转换、ShadowTLS v3 SS 插件和兼容的 detour 包装、Juicity 分享链接与 JSON/Clash 转换，以及 OpenVPN TCP Clash/结构化配置导入。OpenVPN 没有标准分享链接或原生 `.ovpn` 文件导入；UDP OpenVPN 明确报告不支持。相关转换有回归测试。

## 5. 启用流程

每项能力按同一流程推进：

1. 在 `KernelCapabilities` 保持 `false`。
2. 完成 vp_core schema/API 与宿主实现。
3. 增加单元测试、配置校验测试和真机回归。
4. 将对应能力改为 `true`。
5. 移除 UI 限制提示，更新本文件和 `docs/Settings-Roadmap.md`。
6. 保留回滚开关或旧配置兼容路径。

## 6. 约束与风险

- 不要删除 `singbox_to_clash.dart`、`SubscriptionParser` 或 `ProfileFormat.singbox`：它们仍用于导入旧订阅。
- 不要直接把 sing-box 配置字段透传给 vp_core；未知字段可能被静默忽略。
- Android `VpnService.Builder` 能控制的 TUN 字段有限，不能假设桌面端 vp_core 的 TUN 行为在 Android 完全一致。
- vp_core 升级必须同步 `tool/fetch_vpcore.sh`、CI/Release pinned 引用，并重新执行补丁队列与三 ABI 构建。
- 每次内核升级后重新检查 `KernelCapabilities`，避免能力标记与真实实现漂移。
