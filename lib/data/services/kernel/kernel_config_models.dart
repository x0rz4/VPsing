import 'dart:io';
import 'dart:typed_data';

import '../route_settings.dart';

/// vp_core 运行配置的输入模型与转换结果。
///
/// 运行配置统一使用 Clash 兼容 schema 的 JSON：vp_core 的 validate/start
/// 同时接受 YAML 与 JSON，用 JSON 可以避免在 Dart 侧重造 YAML 序列化器。
class KernelRuntimeOptions {
  const KernelRuntimeOptions({
    required this.apiPort,
    required this.apiSecret,
    this.mixedPort = 7890,
    this.mode = 'rule',
    this.logLevel = 'info',
    this.testUrl = 'https://www.gstatic.com/generate_204',
    this.urlTestInterval = 300,
    this.urlTestTolerance = 50,
    this.ipv6 = false,
    this.tunMtu = 1400,
    this.tunAddress = '172.19.0.1',
    this.tunPrefix = 30,
    this.fakeIpRange = '198.18.0.0/16',
    this.nameservers = const ['https://doh.pub/dns-query', '223.5.5.5'],
    this.fakeIpEnabled = true,
    this.dnsCacheEnabled = true,
    this.dnsIndependentCache = true,
    this.dnsHosts = const {},
    this.fakeIpFilter = const [],
    this.dnsUpstreamOverrides,
    this.route = const RouteOverrideSettings(),
    this.defaultOutboundGroup,
    this.defaultOutboundNode,
    this.memoryBudgetBytes = 96 * 1024 * 1024,
    this.dnsConcurrency = 64,
  });

  /// 回路控制器端口，只监听 127.0.0.1。
  final int apiPort;

  /// 回路控制器密钥，必须非空；vp_core 的 `secret` 为空时等于无鉴权。
  final String apiSecret;

  /// 系统 HTTP 代理使用的 mixed 入站端口。
  final int mixedPort;

  /// rule / global / direct。
  final String mode;

  final String logLevel;
  final String testUrl;
  final int urlTestInterval;
  final int urlTestTolerance;
  final bool ipv6;
  final int tunMtu;
  final String tunAddress;
  final int tunPrefix;

  String get tunNetmask {
    final size = InternetAddress(tunAddress).rawAddress.length;
    final bytes = Uint8List(size);
    for (var i = 0; i < size; i++) {
      final bits = (tunPrefix - i * 8).clamp(0, 8).toInt();
      bytes[i] = (0xff << (8 - bits)) & 0xff;
    }
    return InternetAddress.fromRawAddress(bytes).address;
  }

  final Map<String, List<String>> dnsHosts;
  final List<String> fakeIpFilter;
  final String fakeIpRange;
  final List<String> nameservers;
  final bool fakeIpEnabled;

  /// DNS 缓存开关（`dns.cache-enabled`）；关闭后内核不读也不写缓存。
  final bool dnsCacheEnabled;

  /// Clash `dns.independent-cache`：每个 nameserver-policy 子解析器各持一张
  /// 缓存表（true），或与主解析器共用一张表（false）。
  final bool dnsIndependentCache;
  final RouteOverrideSettings route;

  /// Null keeps the subscription upstream policy. An empty map clears it.
  final Map<String, dynamic>? dnsUpstreamOverrides;

  /// 启动时预选节点：写进 `proxy-groups` 对应组的 `default`，内核建好组就选中它，
  /// 不必等启动完成后再经控制器补一次 select（那段时间首次连接会走默认节点）。
  final String? defaultOutboundGroup;
  final String? defaultOutboundNode;

  /// 连接资源总预算（字节）：TCP 转发缓冲 / UDP 数据报缓冲 / DNS 查询共享。
  /// 0 = 不限制（不推荐，移动端内存有限）。
  final int memoryBudgetBytes;

  /// DNS 查询并发上限。0 = 使用内核默认值。
  final int dnsConcurrency;

  /// 在构建配置前尽早失败，避免把非法值写进运行时配置。
  void validate() {
    if (apiPort < 1 || apiPort > 65535) {
      throw const ClashConfigException('控制器端口必须在 1..65535');
    }
    if (mixedPort < 1 || mixedPort > 65535) {
      throw const ClashConfigException('mixed 端口必须在 1..65535');
    }
    if (apiSecret.trim().isEmpty) {
      throw const ClashConfigException('控制器密钥不能为空');
    }
    if (!const {'rule', 'global', 'direct'}.contains(mode)) {
      throw ClashConfigException('不支持的模式：$mode');
    }
    if (!const {'trace', 'debug', 'info', 'warn', 'error'}.contains(logLevel)) {
      throw ClashConfigException('不支持的日志级别：$logLevel');
    }
    if (urlTestInterval < 30 || urlTestInterval > 3600) {
      throw const ClashConfigException('自动选优间隔必须在 30..3600 秒');
    }
    if (urlTestTolerance < 0 || urlTestTolerance > 1000) {
      throw const ClashConfigException('自动选优容差必须在 0..1000 毫秒');
    }
    if (tunMtu < 1280 || tunMtu > 9000) {
      throw const ClashConfigException('TUN MTU 必须在 1280..9000');
    }
    final address = InternetAddress.tryParse(tunAddress);
    if (address == null) throw const ClashConfigException('TUN 接口地址无效');
    final maxPrefix = address.rawAddress.length * 8;
    if (tunPrefix < 0 || tunPrefix > maxPrefix) {
      throw ClashConfigException('TUN 地址前缀必须在 0..$maxPrefix');
    }
    if (nameservers.isEmpty) {
      throw const ClashConfigException('至少需要一个 DNS 上游');
    }
    if (memoryBudgetBytes < 0) {
      throw const ClashConfigException('连接内存预算不能为负数');
    }
    if (dnsConcurrency < 0 || dnsConcurrency > 4096) {
      throw const ClashConfigException('DNS 并发上限必须在 0..4096');
    }
  }
}

class ClashConversionResult {
  const ClashConversionResult({
    required this.config,
    this.warnings = const [],
    this.unsupported = const [],
  });

  final Map<String, dynamic> config;

  /// 可自动降级或忽略的差异，例如丢弃 sniff 规则。
  final List<String> warnings;

  /// 无法映射、需要用户感知的字段，例如 logical 规则。
  final List<String> unsupported;
}

class ClashConfigException implements Exception {
  const ClashConfigException(this.message);

  final String message;

  @override
  String toString() => message;
}
