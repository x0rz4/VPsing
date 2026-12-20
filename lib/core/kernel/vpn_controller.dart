enum VpnControllerState { stopped, starting, started, stopping, error }

/// Monotonic elapsed time measured by the process owning the tunnel, even
/// when Android has recreated the Flutter activity since connection.
abstract interface class TunnelClock {
  Duration? get tunnelElapsed;
}

/// 启动 Android VpnService 所需的宿主参数。内核服务只负责算出来，
/// 具体由 Kotlin 侧消费。
class VpnLaunchOptions {
  const VpnLaunchOptions({
    required this.configPath,
    required this.apiPort,
    required this.apiSecret,
    required this.mixedPort,
    this.mtu = 1400,
    this.addresses = const ['172.19.0.1/30'],
    this.routes = const ['0.0.0.0/0'],
    this.excludedRoutes = const [],
    this.dnsServers = const ['172.19.0.2'],
    this.ipv6 = false,
    this.perAppMode = 'disabled',
    this.perAppPackages = const [],
    this.systemHttpProxyEnabled = false,
    this.dynamicNotification = true,
    this.profileName = '',
    this.logLevel = 'info',
  });

  final String configPath;
  final int apiPort;
  final String apiSecret;
  final int mixedPort;
  final int mtu;
  final List<String> addresses;
  final List<String> routes;
  final List<String> excludedRoutes;
  final List<String> dnsServers;
  final bool ipv6;

  /// disabled / include / exclude
  final String perAppMode;
  final List<String> perAppPackages;
  final bool systemHttpProxyEnabled;
  final bool dynamicNotification;
  final String profileName;
  final String logLevel;
}

/// VpnService 宿主控制器。Android 实现走 MethodChannel，测试用 fake。
abstract class VpnController {
  VpnControllerState get state;

  Stream<VpnControllerState> get stateStream;

  /// 返回 null 表示配置合法，非 null 为错误文本。
  Future<String?> validate(String configJson);

  /// 返回当前 VPN-owned 内核的控制器端口；VPN 未运行时返回 null。
  Future<({int apiPort, int mixedPort})?> refreshCore();

  Future<void> start(VpnLaunchOptions options);

  Future<void> stop();

  Future<void> dispose();
}
