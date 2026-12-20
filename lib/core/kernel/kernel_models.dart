/// 应用自有的内核事件模型。
///
/// 字段与旧插件保持一致，先让 UI/AppState 不再依赖插件；后续 vp_core
/// 后端只需产出同样的模型。
enum ProxyState { starting, started, stopping, stopped, unknown }

class ClientGroupItem {
  const ClientGroupItem({
    required this.tag,
    required this.type,
    required this.urlTestDelay,
  });

  final String tag;
  final String type;
  final int urlTestDelay;
}

class ClientGroup {
  const ClientGroup({
    required this.tag,
    required this.type,
    this.selectable = false,
    this.selected = '',
    this.isExpand = false,
    this.items,
  });

  final String tag;
  final String type;
  final bool selectable;
  final String selected;
  final bool isExpand;
  final List<ClientGroupItem>? items;
}

class ClientLog {
  const ClientLog({required this.level, required this.message});

  /// 0=panic, 1=fatal, 2=error, 3=warn, 4=info, 5=debug, 6=trace
  final int level;
  final String message;
}

class ClientClashMode {
  const ClientClashMode({required this.modes, required this.currentMode});

  final List<String> modes;
  final String currentMode;
}

class ConfiguredNodeGroup {
  const ConfiguredNodeGroup({
    required this.tag,
    required this.selected,
    required this.nodes,
    this.autoGroups = const {},
  });

  final String tag;
  final String selected;
  final List<ConfiguredNode> nodes;
  final Set<String> autoGroups;
}

class ConfiguredNode {
  const ConfiguredNode({
    required this.tag,
    required this.type,
    this.transport = '',
    this.server,
    this.serverPort,
  });

  final String tag;
  final String type;
  final String transport;
  final String? server;
  final int? serverPort;
}

/// 内核构建信息：只有版本号看不出是否打了本地补丁队列。
class KernelBuildInfo {
  const KernelBuildInfo({
    required this.version,
    required this.commit,
    required this.build,
    this.patchLevel = 'unknown',
    this.patchFingerprint = 'unknown',
    this.appCommit = 'unknown',
  });

  final String version;

  /// 构建提交（12 位短哈希）；无法确定时为 `unknown`。
  final String commit;

  /// release / debug。
  final String build;
  final String patchLevel;
  final String patchFingerprint;
  final String appCommit;

  /// 兼容旧版三段信息和包含补丁级别、指纹及客户端提交的六段信息。
  static KernelBuildInfo? parse(String? raw) {
    if (raw == null) return null;
    final parts = raw.split('|');
    if (parts.length != 3 && parts.length != 6) return null;
    final version = parts[0].trim();
    if (version.isEmpty) return null;
    return KernelBuildInfo(
      version: version,
      patchLevel: parts.length == 6 ? parts[3].trim() : 'unknown',
      patchFingerprint: parts.length == 6 ? parts[4].trim() : 'unknown',
      appCommit: parts.length == 6 ? parts[5].trim() : 'unknown',
      commit: parts[1].trim().isEmpty ? 'unknown' : parts[1].trim(),
      build: parts[2].trim().isEmpty ? 'unknown' : parts[2].trim(),
    );
  }
}

/// 轻量健康状态：一次探测拿到"内核/TUN/控制器/DNS/出口节点/最近转发"，
/// 用来判断"显示已连接但数据面已经不动了"，不做持续探测也不依赖外部网址。
class KernelHealthStatus {
  const KernelHealthStatus({
    required this.kernelRunning,
    required this.tunRunning,
    this.tunError,
    this.tunFailures = 0,
    required this.dnsRunning,
    this.tunDnsRunning = false,
    this.standaloneDnsRunning = false,
    this.dnsError,
    this.mode = '',
    this.exitOutbound,
    this.activeConnections = 0,
    this.lastForwardMs = 0,
    this.idleSeconds,
    this.restartRequiredFields = const [],
  });

  /// 控制器是否可用（能读到 /configs 就算活着）。
  final bool kernelRunning;
  final bool tunRunning;
  final String? tunError;
  final int tunFailures;
  final bool dnsRunning;
  final bool tunDnsRunning;
  final bool standaloneDnsRunning;
  final String? dnsError;
  final String mode;

  /// 当前模式的默认出口节点。
  final String? exitOutbound;

  final int activeConnections;

  /// 最近一次成功转发数据的时刻（Unix 毫秒，0 = 还没转发过）。
  final int lastForwardMs;

  /// 最近一次转发距今的秒数；还没有流量时为 null。
  final int? idleSeconds;

  /// 热重载后内核报告需要重启才能生效的字段。
  final List<String> restartRequiredFields;

  bool get healthy => kernelRunning && tunRunning && tunError == null;
}

/// 设置变更的重载级别：能做到多轻就多轻，避免改个日志级别也重建整个 VPN。
enum KernelReloadScope {
  /// 只改控制器内存里的运行态：分流模式、日志级别等，完全不重建。
  controllerOnly,

  /// 配置热重载（`PUT /configs`）：分流规则、DNS 上游/缓存/策略、测速参数。
  /// 内核自己重建出站/规则/DNS，现有连接不中断，TUN 不动。
  hotReload,

  /// 必须重建 TUN / VPN：MTU、接口地址、分应用代理、系统代理、VPN 路由。
  rebuildTunnel,
}
