import 'dart:io';

import 'advanced_network_settings.dart';
import 'route_settings.dart';

/// 高级网络设置的纯 Dart 校验器。
///
/// 不依赖 Flutter 插件或 sing-box；保存设置、备份恢复和迁移共用同一入口。
class AdvancedNetworkSettingsValidator {
  const AdvancedNetworkSettingsValidator();

  void validate(AdvancedNetworkSettings settings) {
    try {
      parseDnsUpstreamOverrides(settings.dnsUpstreamOverrides);
    } on FormatException catch (error) {
      throw AdvancedNetworkSettingsException(error.message);
    }
    if (settings.dnsMode == DnsOverrideMode.manual) {
      final primary = settings.dnsServer.trim();
      final transport = settings.dnsTransport.name;
      if (!primary.startsWith('$transport://') &&
          !(transport == 'udp' && !primary.contains('://'))) {
        throw const AdvancedNetworkSettingsException('主 DNS 地址与所选协议不一致');
      }
      if (settings.dnsTransport == DnsTransport.https &&
          Uri.tryParse(primary)?.path.isEmpty == true) {
        throw const AdvancedNetworkSettingsException('DoH 地址需要包含查询路径');
      }
      for (final server in [primary, ...settings.extraNameservers]) {
        checkServer(server);
      }
    }
    final upstream = settings.dnsUpstreamOverrides;
    for (final server in upstream['default-nameserver'] ?? const []) {
      checkServer(server, bootstrap: true);
    }
    for (final server in upstream['fallback'] ?? const []) {
      checkServer(server);
    }
    final policies = upstream['nameserver-policy'] as Map? ?? const {};
    for (final entry in policies.entries) {
      for (final domain in (entry.key as String).split(',')) {
        checkDomain(domain.trim(), geosite: true);
      }
      final value = entry.value;
      for (final server in value is List ? value : [value]) {
        checkServer(server);
      }
    }
    final filter = upstream['fallback-filter'] as Map? ?? const {};
    for (final domain in filter['domain'] ?? const []) {
      checkDomain(domain);
    }
    if (filter['geoip'] == true &&
        !RegExp(r'^[A-Za-z]{2}$').hasMatch(filter['geoip-code'] ?? 'CN')) {
      throw const AdvancedNetworkSettingsException('GeoIP 国家代码应为两个字母');
    }
    for (final entry in settings.dnsHosts.entries) {
      checkDomain(entry.key);
      if (entry.value.isEmpty ||
          entry.value.any(
            (ip) => InternetAddress.tryParse(ip) == null || ip.contains('%'),
          )) {
        throw const AdvancedNetworkSettingsException(
          'Hosts 映射需要有效的 IPv4 或 IPv6 地址',
        );
      }
    }
    for (final domain in settings.fakeIpFilter) {
      checkDomain(domain, geosite: true, wildcard: true);
    }
    final cidr = settings.fakeIpRange;
    final network = InternetAddress.tryParse(cidr.split('/').first);
    if (!RegExp(r'^[0-9.]+/[0-9]{1,2}$').hasMatch(cidr) ||
        !isValidNetworkCidr(cidr) ||
        network?.type != InternetAddressType.IPv4 ||
        int.parse(cidr.split('/').last) > 30) {
      throw const AdvancedNetworkSettingsException(
        'Fake-IP 地址池需要可分配地址的 IPv4 网段',
      );
    }
    final mask = (1 << (32 - int.parse(cidr.split('/').last))) - 1;
    if ((network!.rawAddress.fold<int>(0, (a, b) => a * 256 + b) & mask) != 0) {
      throw const AdvancedNetworkSettingsException('Fake-IP 地址池请填写网段起始地址');
    }
    final clientSubnet = settings.dnsClientSubnet.trim();
    if (clientSubnet.isNotEmpty && !isValidNetworkCidr(clientSubnet)) {
      throw const AdvancedNetworkSettingsException('DNS 客户端子网不是有效的 CIDR');
    }
    if (settings.tunEnabled) {
      if (settings.tunMtu < 1280 || settings.tunMtu > 9000) {
        throw const AdvancedNetworkSettingsException(
          'TUN MTU 必须在 1280 到 9000 之间',
        );
      }
      if (settings.tunAddresses.isEmpty ||
          settings.tunAddresses.any((value) => !isValidNetworkCidr(value))) {
        throw const AdvancedNetworkSettingsException('TUN 地址必须是有效的 CIDR');
      }
      if (settings.tunRouteExclusions.any(
        (value) => !isValidNetworkCidr(value),
      )) {
        throw const AdvancedNetworkSettingsException('排除路由必须是有效的 CIDR');
      }
    }
    _validateRouteSettings(settings.route);
  }

  static void checkDomain(
    String value, {
    bool geosite = false,
    bool wildcard = false,
  }) {
    if (geosite &&
        RegExp(r'^(?:rule:)?geosite:[\w.@!-]+$').hasMatch(value) &&
        (wildcard || !value.startsWith('rule:'))) {
      return;
    }
    final name = value.replaceFirst(RegExp(r'^[+*]\.'), '');
    if (name.length > 253 ||
        name
            .split('.')
            .any(
              (label) =>
                  !(wildcard && label == '*') &&
                  !RegExp(r'^[a-zA-Z0-9_][a-zA-Z0-9_-]{0,62}$').hasMatch(label),
            )) {
      throw const AdvancedNetworkSettingsException(
        '域名格式无效，请使用 example.com 或 +.example.com',
      );
    }
  }

  static void checkServer(String address, {bool bootstrap = false}) {
    if (bootstrap &&
        InternetAddress.tryParse(address) != null &&
        !address.contains('%')) {
      return;
    }
    final explicit = address.contains('://');
    final uri = Uri.tryParse(explicit ? address : 'udp://$address');
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        address.contains(RegExp(r'\s')) ||
        address.endsWith(':') ||
        (uri.hasPort && (uri.port < 1 || uri.port > 65535)) ||
        uri.hasFragment ||
        !const ['udp', 'tcp', 'https', 'tls'].contains(uri.scheme) ||
        (explicit && !address.startsWith('${uri.scheme}://')) ||
        (uri.scheme != 'https' && (uri.path.isNotEmpty || uri.hasQuery))) {
      throw const AdvancedNetworkSettingsException('DNS 地址或端口无效');
    }
    final ip = InternetAddress.tryParse(uri.host);
    if (bootstrap && (explicit || ip == null)) {
      throw const AdvancedNetworkSettingsException('引导 DNS 仅支持 IP 或 IP 加端口');
    }
    if (!bootstrap && ip?.type == InternetAddressType.IPv6) {
      throw const AdvancedNetworkSettingsException('当前内核上游请使用 IPv4 或加密 DNS 域名');
    }
    if (ip == null) {
      if (uri.scheme == 'udp' || uri.scheme == 'tcp') {
        throw const AdvancedNetworkSettingsException('UDP 和 TCP 服务器请填写 IP 地址');
      }
      if (uri.host.contains('*') || uri.host.startsWith('+.')) {
        throw const AdvancedNetworkSettingsException('DNS 服务器地址不能使用通配符');
      }
      checkDomain(uri.host);
    }
  }

  void _validateRouteSettings(RouteOverrideSettings settings) {
    if (!settings.enabled) return;
    final enabledRules = settings.rules.where((rule) => rule.enabled).toList();
    for (var index = 0; index < enabledRules.length; index++) {
      final rule = enabledRules[index];
      final values = _validatedRuleValues(rule);
      if (rule.match == RouteRuleMatch.ipVersion &&
          values.contains('4') &&
          values.contains('6') &&
          index != enabledRules.length - 1) {
        throw const AdvancedNetworkSettingsException(
          '覆盖 IPv4 和 IPv6 的规则必须放在自定义规则末尾',
        );
      }
    }
  }

  List<String> _validatedRuleValues(CustomRouteRule rule) {
    final values = rule.values
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (values.isEmpty) {
      throw const AdvancedNetworkSettingsException('自定义路由规则缺少匹配值');
    }
    switch (rule.match) {
      case RouteRuleMatch.ipCidr:
        if (values.any((value) => !isValidNetworkCidr(value))) {
          throw const AdvancedNetworkSettingsException('路由 IP 地址必须是有效的 CIDR');
        }
      case RouteRuleMatch.port:
        for (final value in values) {
          _parsePort(value);
        }
      case RouteRuleMatch.ipVersion:
        if (values.any((value) => value != '4' && value != '6')) {
          throw const AdvancedNetworkSettingsException('IP 版本只能是 4 或 6');
        }
      case RouteRuleMatch.networkType:
        const types = {'wifi', 'cellular', 'ethernet', 'other'};
        if (values.any((value) => !types.contains(value.toLowerCase()))) {
          throw const AdvancedNetworkSettingsException(
            '网络类型只能是 wifi、cellular、ethernet 或 other',
          );
        }
      case RouteRuleMatch.domain:
      case RouteRuleMatch.domainSuffix:
      case RouteRuleMatch.domainKeyword:
      case RouteRuleMatch.packageName:
        if (values.any((value) => value.contains(RegExp(r'\s')))) {
          throw const AdvancedNetworkSettingsException('域名或包名不能包含空格');
        }
      case RouteRuleMatch.processName:
      case RouteRuleMatch.wifiSsid:
        break;
    }
    return values;
  }

  ({int? port, int? start, int? end}) _parsePort(String value) {
    final port = int.tryParse(value);
    if (port != null && port >= 1 && port <= 65535) {
      return (port: port, start: null, end: null);
    }
    final parts = value.split('-');
    if (parts.length == 2) {
      final start = int.tryParse(parts[0]);
      final end = int.tryParse(parts[1]);
      if (start != null &&
          end != null &&
          start >= 1 &&
          end <= 65535 &&
          start <= end) {
        return (port: null, start: start, end: end);
      }
    }
    throw const AdvancedNetworkSettingsException('端口必须是 1-65535 的数值或有效范围');
  }
}

class AdvancedNetworkSettingsException implements Exception {
  const AdvancedNetworkSettingsException(this.message);
  final String message;

  @override
  String toString() => message;
}
