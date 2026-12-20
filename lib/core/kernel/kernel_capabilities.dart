/// 代理内核能力矩阵。UI 与诊断只读取这里，避免在页面里散落硬编码判断。
class KernelCapabilities {
  const KernelCapabilities({
    required this.dnsClientSubnet,
    required this.dnsCacheControl,
    required this.dnsStrategy,
    required this.dnsStrategyApproximate,
    required this.dnsPolicy,
    required this.dnsRules,
    required this.dnsResponseRules,
    required this.tunStack,
    required this.structuredRoute,
    required this.compositeRouteMatch,
    required this.routePackageRules,
    required this.routeWifiRules,
    required this.routeNetworkTypeRules,
    required this.autoSelectTuning,
    required this.logLevel,
    required this.maintenanceApi,
  });

  /// 当前 vp_core v1.7.10 的能力边界。
  static const vpCore = KernelCapabilities(
    dnsClientSubnet: false,
    // 补丁 0021 起内核消费 dns.cache-enabled / dns.independent-cache。
    dnsCacheControl: true,
    dnsStrategy: true,
    dnsStrategyApproximate: true,
    dnsPolicy: true,
    dnsRules: false,
    dnsResponseRules: false,
    tunStack: false,
    structuredRoute: true,
    compositeRouteMatch: true,
    routePackageRules: false,
    routeWifiRules: false,
    routeNetworkTypeRules: false,
    autoSelectTuning: true,
    logLevel: true,
    maintenanceApi: true,
  );

  final bool dnsClientSubnet;
  final bool dnsCacheControl;
  final bool dnsStrategy;

  /// vp_core 只能通过 dns.ipv6/顶层 ipv6 近似表达解析策略。
  final bool dnsStrategyApproximate;
  final bool dnsPolicy;
  final bool dnsRules;
  final bool dnsResponseRules;
  final bool tunStack;
  final bool structuredRoute;
  final bool compositeRouteMatch;
  final bool routePackageRules;
  final bool routeWifiRules;
  final bool routeNetworkTypeRules;
  final bool autoSelectTuning;
  final bool logLevel;
  final bool maintenanceApi;

  /// 供设置页和文档复用的未支持项说明。
  List<String> get unsupportedAdvancedLabels => [
    if (!dnsClientSubnet) 'DNS 客户端子网',
    if (!dnsCacheControl) 'DNS 缓存开关',
    if (!dnsPolicy) 'DNS nameserver-policy',
    if (!dnsRules) '通用 DNS 规则（域名分流已支持）',
    if (!dnsResponseRules) '通用 DNS 响应规则',
    if (!tunStack) 'TUN 协议栈切换',
    if (!routePackageRules) '包名匹配',
    if (!routeWifiRules) 'Wi-Fi SSID 匹配',
    if (!routeNetworkTypeRules) '网络类型匹配',
  ];
}
