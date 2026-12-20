enum RouteIpMode { dualStack, ipv4Only, ipv6Only }

enum RouteRuleMatch {
  domain,
  domainSuffix,
  domainKeyword,
  ipCidr,
  port,
  processName,
  packageName,
  wifiSsid,
  networkType,
  ipVersion,
}

enum RouteRuleAction { route, reject }

bool supportsVpCoreAndroidMatch(RouteRuleMatch match) => switch (match) {
  RouteRuleMatch.processName ||
  RouteRuleMatch.packageName ||
  RouteRuleMatch.wifiSsid ||
  RouteRuleMatch.networkType => false,
  _ => true,
};

enum LocalExit { primary, automatic, direct, reject }

enum LocalCategory {
  ai('AI 服务'),
  social('社交通讯'),
  media('视频媒体'),
  developer('开发者服务'),
  google('谷歌服务'),
  microsoft('微软服务', LocalExit.direct),
  apple('苹果服务', LocalExit.direct),
  games('游戏平台', LocalExit.direct),
  domestic('国内服务', LocalExit.direct);

  const LocalCategory(this.label, [this.fallback = LocalExit.primary]);
  final String label;
  final LocalExit fallback;
}

class RouteOverrideSettings {
  const RouteOverrideSettings({
    this.enabled = false,
    this.finalOutbound = '',
    this.autoDetectInterface = true,
    this.ipMode = RouteIpMode.dualStack,
    this.privateNetworkDirect = false,
    this.chinaRulesDirect = false,
    this.enhanced = false,
    this.blockAds = true,
    this.blockPcdn = true,
    this.localExits = const {},
    this.blockQuic = false,
    this.rules = const [],
  });

  final bool enabled;
  final String finalOutbound;
  final bool autoDetectInterface;
  final RouteIpMode ipMode;
  final bool privateNetworkDirect;
  final bool chinaRulesDirect;
  final bool enhanced;
  final bool blockAds;
  final bool blockPcdn;
  final Map<LocalCategory, LocalExit> localExits;
  final bool blockQuic;
  final List<CustomRouteRule> rules;

  RouteOverrideSettings copyWith({
    bool? enabled,
    String? finalOutbound,
    bool? autoDetectInterface,
    RouteIpMode? ipMode,
    bool? privateNetworkDirect,
    bool? chinaRulesDirect,
    bool? enhanced,
    bool? blockAds,
    bool? blockPcdn,
    Map<LocalCategory, LocalExit>? localExits,
    bool? blockQuic,
    List<CustomRouteRule>? rules,
  }) => RouteOverrideSettings(
    enabled: enabled ?? this.enabled,
    finalOutbound: finalOutbound ?? this.finalOutbound,
    autoDetectInterface: autoDetectInterface ?? this.autoDetectInterface,
    ipMode: ipMode ?? this.ipMode,
    privateNetworkDirect: privateNetworkDirect ?? this.privateNetworkDirect,
    chinaRulesDirect: chinaRulesDirect ?? this.chinaRulesDirect,
    enhanced: enhanced ?? this.enhanced,
    blockAds: blockAds ?? this.blockAds,
    blockPcdn: blockPcdn ?? this.blockPcdn,
    localExits: localExits ?? this.localExits,
    blockQuic: blockQuic ?? this.blockQuic,
    rules: rules ?? this.rules,
  );

  factory RouteOverrideSettings.fromJson(Map<String, dynamic> json) =>
      RouteOverrideSettings(
        enabled: _bool(json['enabled'], false),
        finalOutbound: _string(json['finalOutbound']),
        autoDetectInterface: _bool(json['autoDetectInterface'], true),
        ipMode: _enumValue(
          RouteIpMode.values,
          json['ipMode'],
          RouteIpMode.dualStack,
        ),
        privateNetworkDirect: _bool(json['privateNetworkDirect'], false),
        chinaRulesDirect: _bool(json['chinaRulesDirect'], false),
        enhanced: _bool(json['enhanced'], false),
        blockAds: _bool(json['blockAds'], true),
        blockPcdn: _bool(json['blockPcdn'], true),
        localExits: {
          for (final category in LocalCategory.values)
            if (_map(json['localExits'])?[category.name]
                case final String value)
              category: _enumValue(LocalExit.values, value, category.fallback),
        },
        blockQuic: _bool(json['blockQuic'], false),
        rules: (json['rules'] as List? ?? const [])
            .map(_map)
            .whereType<Map<String, dynamic>>()
            .map(CustomRouteRule.fromJson)
            .toList(growable: false),
      );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'finalOutbound': finalOutbound,
    'autoDetectInterface': autoDetectInterface,
    'ipMode': ipMode.name,
    'privateNetworkDirect': privateNetworkDirect,
    'chinaRulesDirect': chinaRulesDirect,
    'enhanced': enhanced,
    'blockAds': blockAds,
    'blockPcdn': blockPcdn,
    'localExits': localExits.map((k, v) => MapEntry(k.name, v.name)),
    'blockQuic': blockQuic,
    'rules': rules.map((rule) => rule.toJson()).toList(growable: false),
  };
}

class CustomRouteRule {
  const CustomRouteRule({
    this.enabled = true,
    this.match = RouteRuleMatch.domainSuffix,
    this.values = const [],
    this.action = RouteRuleAction.route,
    this.outbound = '',
  });

  final bool enabled;
  final RouteRuleMatch match;
  final List<String> values;
  final RouteRuleAction action;
  final String outbound;

  CustomRouteRule copyWith({
    bool? enabled,
    RouteRuleMatch? match,
    List<String>? values,
    RouteRuleAction? action,
    String? outbound,
  }) => CustomRouteRule(
    enabled: enabled ?? this.enabled,
    match: match ?? this.match,
    values: values ?? this.values,
    action: action ?? this.action,
    outbound: outbound ?? this.outbound,
  );

  factory CustomRouteRule.fromJson(Map<String, dynamic> json) =>
      CustomRouteRule(
        enabled: _bool(json['enabled'], true),
        match: _enumValue(
          RouteRuleMatch.values,
          json['match'],
          RouteRuleMatch.domainSuffix,
        ),
        values: (json['values'] as List? ?? const [])
            .whereType<String>()
            .toList(growable: false),
        action: _enumValue(
          RouteRuleAction.values,
          json['action'],
          RouteRuleAction.route,
        ),
        outbound: _string(json['outbound']),
      );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'match': match.name,
    'values': values,
    'action': action.name,
    'outbound': outbound,
  };
}

T _enumValue<T extends Enum>(List<T> values, Object? raw, T fallback) =>
    values.where((value) => value.name == raw).firstOrNull ?? fallback;

String _string(Object? value) => value is String ? value : '';

bool _bool(Object? value, bool fallback) => value is bool ? value : fallback;

Map<String, dynamic>? _map(Object? value) => value is Map<String, dynamic>
    ? value
    : value is Map
    ? Map<String, dynamic>.from(value)
    : null;

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
