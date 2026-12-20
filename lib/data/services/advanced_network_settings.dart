import 'dart:io';

import 'route_settings.dart';

enum DnsOverrideMode { subscription, vpsing, manual }

enum DnsTransport { https, tls, udp, tcp }

enum DnsStrategy {
  preferIpv4,
  preferIpv6,
  ipv4Only,
  ipv6Only;

  bool get enablesIpv6 => this == preferIpv6 || this == ipv6Only;
}

/// The extra upstream fields accepted by vp_core's Clash DNS model.
Map<String, dynamic> parseDnsUpstreamOverrides(Object? value) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('DNS 上游覆写必须是 JSON 对象');
  }
  bool isNonEmptyString(Object? value) =>
      value is String && value.trim().isNotEmpty;
  bool isStringList(Object? value) =>
      value is List && value.every(isNonEmptyString);

  for (final entry in value.entries) {
    if (entry.key == 'fallback-filter') {
      final filter = entry.value;
      if (filter is! Map<String, dynamic>) {
        throw const FormatException('fallback-filter 必须是 JSON 对象');
      }
      for (final field in filter.entries) {
        final item = field.value;
        final valid = switch (field.key) {
          'geoip' => item is bool,
          'geoip-code' => isNonEmptyString(item),
          'domain' || 'geosite' => isStringList(item),
          'ipcidr' => item is List && item.every(_isFilterIpRange),
          _ => false,
        };
        if (!valid) {
          throw FormatException('DNS 上游覆写字段无效：fallback-filter.${field.key}');
        }
      }
      final fallback = value['fallback'];
      if (fallback is! List || fallback.isEmpty) {
        throw const FormatException('启用 DNS 污染过滤前，请先填写备用 DNS 服务器');
      }
      continue;
    }
    final valid = switch (entry.key) {
      'default-nameserver' || 'fallback' => isStringList(entry.value),
      'nameserver-policy' =>
        entry.value is Map<String, dynamic> &&
            (entry.value as Map<String, dynamic>).entries.every(
              (policy) =>
                  policy.key
                      .split(',')
                      .every((part) => part.trim().isNotEmpty) &&
                  (isNonEmptyString(policy.value) ||
                      (isStringList(policy.value) &&
                          (policy.value as List).isNotEmpty)),
            ),
      _ => false,
    };
    if (!valid) throw FormatException('DNS 上游覆写字段无效：${entry.key}');
  }
  return value;
}

bool _isFilterIpRange(Object? value) =>
    value is String &&
    (value.contains('/')
        ? isValidNetworkCidr(value)
        : InternetAddress.tryParse(value) != null);

bool isValidNetworkCidr(String value) {
  final separator = value.lastIndexOf('/');
  if (separator <= 0) return false;
  final address = InternetAddress.tryParse(value.substring(0, separator));
  final prefix = int.tryParse(value.substring(separator + 1), radix: 10);
  if (address == null || prefix == null) return false;
  final maxPrefix = address.type == InternetAddressType.IPv4 ? 32 : 128;
  return prefix >= 0 && prefix <= maxPrefix;
}

enum TunStack { system, gvisor, mixed }

class AdvancedNetworkSettings {
  const AdvancedNetworkSettings({
    this.dnsMode = DnsOverrideMode.subscription,
    this.dnsTransport = DnsTransport.https,
    this.dnsServer = 'https://1.1.1.1/dns-query',
    this.extraNameservers = const [],
    this.dnsHosts = const {},
    this.fakeIpRange = '198.18.0.0/16',
    this.fakeIpFilter = const [],
    this.dnsStrategy = DnsStrategy.preferIpv4,
    this.dnsUpstreamOverrides = const {},
    this.dnsCacheEnabled = true,
    this.dnsIndependentCache = true,
    this.dnsFakeIpEnabled = true,
    this.dnsClientSubnet = '',
    this.tunEnabled = false,
    this.tunMtu = 1400,
    this.tunStack = TunStack.system,
    this.tunAutoRoute = true,
    this.tunStrictRoute = true,
    this.tunSniff = false,
    this.tunOverrideDestination = false,
    this.tunAddresses = const ['172.19.0.1/30', 'fdfe:dcba:9876::1/126'],
    this.tunRouteExclusions = const [],
    this.route = const RouteOverrideSettings(),
  });

  final DnsOverrideMode dnsMode;
  final DnsTransport dnsTransport;
  final String dnsServer;
  final List<String> extraNameservers;
  final Map<String, List<String>> dnsHosts;
  final String fakeIpRange;
  final List<String> fakeIpFilter;
  final DnsStrategy dnsStrategy;
  final Map<String, dynamic> dnsUpstreamOverrides;
  final bool dnsCacheEnabled;
  final bool dnsIndependentCache;
  final bool dnsFakeIpEnabled;
  final String dnsClientSubnet;
  final bool tunEnabled;
  final int tunMtu;
  final TunStack tunStack;
  final bool tunAutoRoute;
  final bool tunStrictRoute;
  final bool tunSniff;
  final bool tunOverrideDestination;
  final List<String> tunAddresses;
  final List<String> tunRouteExclusions;
  final RouteOverrideSettings route;

  AdvancedNetworkSettings copyWith({
    DnsOverrideMode? dnsMode,
    DnsTransport? dnsTransport,
    String? dnsServer,
    List<String>? extraNameservers,
    Map<String, List<String>>? dnsHosts,
    String? fakeIpRange,
    List<String>? fakeIpFilter,
    DnsStrategy? dnsStrategy,
    Map<String, dynamic>? dnsUpstreamOverrides,
    bool? dnsCacheEnabled,
    bool? dnsIndependentCache,
    bool? dnsFakeIpEnabled,
    String? dnsClientSubnet,
    bool? tunEnabled,
    int? tunMtu,
    TunStack? tunStack,
    bool? tunAutoRoute,
    bool? tunStrictRoute,
    bool? tunSniff,
    bool? tunOverrideDestination,
    List<String>? tunAddresses,
    List<String>? tunRouteExclusions,
    RouteOverrideSettings? route,
  }) => AdvancedNetworkSettings(
    dnsMode: dnsMode ?? this.dnsMode,
    dnsTransport: dnsTransport ?? this.dnsTransport,
    dnsServer: dnsServer ?? this.dnsServer,
    extraNameservers: extraNameservers ?? this.extraNameservers,
    dnsHosts: dnsHosts ?? this.dnsHosts,
    fakeIpRange: fakeIpRange ?? this.fakeIpRange,
    fakeIpFilter: fakeIpFilter ?? this.fakeIpFilter,
    dnsStrategy: dnsStrategy ?? this.dnsStrategy,
    dnsUpstreamOverrides: dnsUpstreamOverrides ?? this.dnsUpstreamOverrides,
    dnsCacheEnabled: dnsCacheEnabled ?? this.dnsCacheEnabled,
    dnsIndependentCache: dnsIndependentCache ?? this.dnsIndependentCache,
    dnsFakeIpEnabled: dnsFakeIpEnabled ?? this.dnsFakeIpEnabled,
    dnsClientSubnet: dnsClientSubnet ?? this.dnsClientSubnet,
    tunEnabled: tunEnabled ?? this.tunEnabled,
    tunMtu: tunMtu ?? this.tunMtu,
    tunStack: tunStack ?? this.tunStack,
    tunAutoRoute: tunAutoRoute ?? this.tunAutoRoute,
    tunStrictRoute: tunStrictRoute ?? this.tunStrictRoute,
    tunSniff: tunSniff ?? this.tunSniff,
    tunOverrideDestination:
        tunOverrideDestination ?? this.tunOverrideDestination,
    tunAddresses: tunAddresses ?? this.tunAddresses,
    tunRouteExclusions: tunRouteExclusions ?? this.tunRouteExclusions,
    route: route ?? this.route,
  );

  factory AdvancedNetworkSettings.fromJson(Map<String, dynamic> json) =>
      AdvancedNetworkSettings(
        dnsMode: _enumValue(
          DnsOverrideMode.values,
          json['dnsMode'],
          DnsOverrideMode.subscription,
        ),
        dnsTransport: _enumValue(
          DnsTransport.values,
          json['dnsTransport'],
          DnsTransport.https,
        ),
        dnsServer: _string(json['dnsServer'], 'https://1.1.1.1/dns-query'),
        extraNameservers: _stringList(json['extraNameservers'], const []),
        dnsHosts: (_map(json['dnsHosts']) ?? const <String, dynamic>{}).map(
          (key, value) => MapEntry(key, _stringList(value, const [])),
        ),
        fakeIpRange: _string(json['fakeIpRange'], '198.18.0.0/16'),
        fakeIpFilter: _stringList(json['fakeIpFilter'], const []),
        dnsStrategy: _enumValue(
          DnsStrategy.values,
          json['dnsStrategy'],
          DnsStrategy.preferIpv4,
        ),
        dnsUpstreamOverrides: _map(json['dnsUpstreamOverrides']) ?? const {},
        dnsCacheEnabled: _bool(json['dnsCacheEnabled'], true),
        dnsIndependentCache: _bool(json['dnsIndependentCache'], true),
        dnsFakeIpEnabled: _bool(json['dnsFakeIpEnabled'], true),
        dnsClientSubnet: _string(json['dnsClientSubnet'], ''),
        tunEnabled: _bool(json['tunEnabled'], false),
        tunMtu: _int(json['tunMtu'], 1400),
        tunStack: _enumValue(
          TunStack.values,
          json['tunStack'],
          TunStack.system,
        ),
        tunAutoRoute: _bool(json['tunAutoRoute'], true),
        tunStrictRoute: _bool(json['tunStrictRoute'], true),
        tunSniff: _bool(json['tunSniff'], false),
        tunOverrideDestination: _bool(json['tunOverrideDestination'], false),
        tunAddresses: _stringList(json['tunAddresses'], const [
          '172.19.0.1/30',
          'fdfe:dcba:9876::1/126',
        ]),
        tunRouteExclusions: _stringList(json['tunRouteExclusions'], const []),
        route: _map(json['route']) == null
            ? const RouteOverrideSettings()
            : RouteOverrideSettings.fromJson(_map(json['route'])!),
      );

  Map<String, dynamic> toJson() => {
    'dnsMode': dnsMode.name,
    'dnsTransport': dnsTransport.name,
    'dnsServer': dnsServer,
    'extraNameservers': extraNameservers,
    'dnsHosts': dnsHosts,
    'fakeIpRange': fakeIpRange,
    'fakeIpFilter': fakeIpFilter,
    'dnsStrategy': dnsStrategy.name,
    'dnsUpstreamOverrides': dnsUpstreamOverrides,
    'dnsCacheEnabled': dnsCacheEnabled,
    'dnsIndependentCache': dnsIndependentCache,
    'dnsFakeIpEnabled': dnsFakeIpEnabled,
    'dnsClientSubnet': dnsClientSubnet,
    'tunEnabled': tunEnabled,
    'tunMtu': tunMtu,
    'tunStack': tunStack.name,
    'tunAutoRoute': tunAutoRoute,
    'tunStrictRoute': tunStrictRoute,
    'tunSniff': tunSniff,
    'tunOverrideDestination': tunOverrideDestination,
    'tunAddresses': tunAddresses,
    'tunRouteExclusions': tunRouteExclusions,
    'route': route.toJson(),
  };

  static T _enumValue<T extends Enum>(
    List<T> values,
    Object? raw,
    T fallback,
  ) => values.where((value) => value.name == raw).firstOrNull ?? fallback;

  static String _string(Object? value, String fallback) =>
      value is String ? value : fallback;
  static bool _bool(Object? value, bool fallback) =>
      value is bool ? value : fallback;
  static int _int(Object? value, int fallback) =>
      value is num ? value.toInt() : fallback;
  static List<String> _stringList(Object? value, List<String> fallback) =>
      value is List ? value.whereType<String>().toList() : fallback;
  static Map<String, dynamic>? _map(Object? value) =>
      value is Map<String, dynamic>
      ? value
      : value is Map
      ? Map<String, dynamic>.from(value)
      : null;
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
