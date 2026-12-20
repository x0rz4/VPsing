import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../route_settings.dart';
import 'kernel_config_models.dart';
import 'local_routing.dart';

/// 把“订阅提供的 base 配置”补齐成 vp_core 可直接启动的运行配置。
///
/// App 控制的字段（控制器、TUN、DNS 默认值、mixed 端口、模式）永远覆盖
/// 订阅值；节点、策略组、规则与 rule-providers 尽量保留订阅原意。
class ClashConfigBuilder {
  const ClashConfigBuilder();

  Map<String, dynamic> build({
    required Map<String, dynamic> base,
    required KernelRuntimeOptions options,
    Map<String, String> ruleSetPaths = const {},
    Map<String, String> localFiles = const {},
    String? providerCacheDir,
    void Function(String)? onWarning,
  }) {
    options.validate();

    final config = _deepCopy(base);
    for (final key in const [
      // The Android client owns the resident listeners. Do not expose a
      // subscription's server or transparent proxy after disconnecting VPN.
      'listeners', 'knock', 'port', 'socks-port', 'socks_port',
      'redir-port', 'redir_port', 'tproxy-port', 'tproxy_port',
      'inbounds',
      'outbounds',
      'route',
      'experimental',
      'log',
    ]) {
      config.remove(key);
    }

    config['mixed-port'] = options.mixedPort;
    config['allow-lan'] = false;
    config['mode'] = options.mode;
    config['log-level'] = options.logLevel;
    config['ipv6'] = options.ipv6;
    config['external-controller'] = '127.0.0.1:${options.apiPort}';
    config['secret'] = options.apiSecret;

    // 连接资源预算：TCP 转发缓冲 / UDP 数据报缓冲 / DNS 查询共享一份内存上限（内核缺省不限）。
    // 同时清掉订阅里带来的同名节，避免订阅方预算（例如服务端 max-connections）影响客户端。
    config.remove('resource-limits');
    config.remove('resource_limits');
    final resourceLimits = <String, dynamic>{
      if (options.memoryBudgetBytes > 0)
        'memory-bytes': options.memoryBudgetBytes,
      if (options.dnsConcurrency > 0) 'dns-concurrency': options.dnsConcurrency,
    };
    if (resourceLimits.isNotEmpty) config['resource-limits'] = resourceLimits;

    config['tun'] = <String, dynamic>{
      'enable': true,
      'address': options.tunAddress,
      'netmask': options.tunNetmask,
      'mtu': options.tunMtu,
      // Android 的路由由 VpnService.Builder 负责；vp_core 不得再改路由表。
      'auto-route': false,
      'strict': true,
      'fake-ip-range': options.fakeIpRange,
    };

    if (options.dnsHosts.isNotEmpty) {
      final hosts = _asMap(config['hosts']) ?? <String, dynamic>{};
      final local = options.dnsHosts.map(
        (key, ips) => MapEntry(key.toLowerCase(), ips),
      );
      hosts.removeWhere((domain, _) => local.containsKey(domain.toLowerCase()));
      config['hosts'] = {...hosts, ...local};
    }
    config['dns'] = _dns(config['dns'], options)..remove('listen');

    final proxies = _proxies(config['proxies']);
    if (proxies.isEmpty) {
      throw const ClashConfigException('订阅中没有可用的代理节点');
    }
    config['proxies'] = proxies;

    final groups = _groups(config['proxy-groups'], proxies, options);
    final primary = _primaryGroup(groups);
    config['proxy-groups'] = groups;

    final providers = _ruleProviders(
      config['rule-providers'],
      ruleSetPaths,
      providerCacheDir,
    );
    final automatic = groups
        .where((g) => g['type']?.toString().toLowerCase() == 'url-test')
        .firstOrNull;
    final enhanced = options.route.enabled && options.route.enhanced;
    final local = enhanced
        ? localRouting(
            route: options.route,
            primary: primary,
            automatic: _string(automatic?['name']),
            files: localFiles,
            providers: providers,
            builtIn: ruleSetPaths,
          )
        : const <String>[];
    final rules = _rules(
      config['rules'],
      primary,
      enhanced ? const {} : ruleSetPaths,
    );
    config['rules'] = options.route.enabled
        ? _applyRouteOverrides(
            rules,
            local,
            options.route,
            primary,
            {
              ...proxies.map((proxy) => proxy['name']),
              ...groups.map((group) => group['name']),
              'DIRECT',
              'REJECT',
            },
            ruleSetPaths,
            onWarning,
          )
        : rules;

    if (providers.isEmpty) {
      config.remove('rule-providers');
    } else {
      config['rule-providers'] = providers;
    }

    return config;
  }

  Map<String, dynamic> _dns(Object? raw, KernelRuntimeOptions options) {
    final dns = _asMap(raw) ?? <String, dynamic>{};
    for (final key in const [
      'servers',
      'rules',
      'final',
      'strategy',
      // 缓存开关由 App 设置决定，见下方写入；下划线写法是内核的 alias，
      // 与短横线写法同时出现会报 duplicate field，这里一律先清掉。
      'cache_enabled',
      'independent_cache',
      'disable_cache',
      'client_subnet',
    ]) {
      dns.remove(key);
    }

    if (options.dnsUpstreamOverrides case final overrides?) {
      for (final key in const [
        'default-nameserver',
        'default_nameserver',
        'nameserver-policy',
        'nameserver_policy',
        'fallback',
        'fallback-filter',
        'fallback_filter',
      ]) {
        dns.remove(key);
      }
      dns.addAll(overrides);
    }
    dns['enable'] = true;
    dns['nameserver'] = List<String>.from(options.nameservers);
    // 缓存开关由 App 设置决定：订阅里可能有别的值，客户端设置优先。
    dns['cache-enabled'] = options.dnsCacheEnabled;
    dns['independent-cache'] = options.dnsIndependentCache;
    // 老写法 `disable-cache: true` 与 `cache-enabled: false` 等价，只保留一种。
    if (options.dnsCacheEnabled) {
      dns.remove('disable-cache');
    } else {
      dns['disable-cache'] = true;
    }
    // 全局 IPv6 开关是权威值，避免订阅里的 dns.ipv6 与 App 设置打架。
    dns['ipv6'] = options.ipv6;
    final inheritedFilter = _strings(
      dns.remove('fake-ip-filter') ?? dns['fake_ip_filter'],
    );
    dns.remove('fake_ip_filter');
    dns.remove('fake_ip_range');
    dns.remove('enhanced_mode');
    if (options.fakeIpEnabled) {
      dns['enhanced-mode'] = 'fake-ip';
      dns['fake-ip-range'] = options.fakeIpRange;
      dns['fake-ip-filter'] = {
        ...inheritedFilter,
        ...options.fakeIpFilter,
        '+.lan',
        'localhost',
      }.toList();
    } else {
      // App 关闭 fake-ip 时，订阅（或转换器）带来的 fake-ip 设置必须清掉，
      // 否则 DNS 仍按 fake-ip 工作，与设置界面相反。
      for (final key in const [
        'enhanced-mode',
        'fake-ip-range',
        'fake-ip-filter',
      ]) {
        dns.remove(key);
      }
    }
    return dns;
  }

  List<Map<String, dynamic>> _proxies(Object? raw) {
    final proxies = <Map<String, dynamic>>[];
    for (final item in _mapList(raw)) {
      final name = _string(item['name']);
      final type = _string(item['type'])?.toLowerCase();
      if (name == null || name.isEmpty) continue;
      if (type == 'direct' || type == 'reject' || type == 'block') continue;
      if (_string(item['server']) == null || _int(item['port']) == null) {
        throw ClashConfigException('节点 $name 缺少 server/port');
      }
      final proxy = Map<String, dynamic>.from(item);
      // Clash 语义默认 UDP 关闭；VPsing 的节点必须显式打开。
      if (type != 'openvpn') proxy['udp'] = true;
      proxies.add(proxy);
    }
    return proxies;
  }

  List<Map<String, dynamic>> _groups(
    Object? raw,
    List<Map<String, dynamic>> proxies,
    KernelRuntimeOptions options,
  ) {
    final names = proxies.map((item) => _string(item['name'])!).toSet();
    final groups = _mapList(
      raw,
    ).map((item) => Map<String, dynamic>.from(item)).toList();

    if (groups.isEmpty) {
      groups.add(<String, dynamic>{
        'name': 'PROXY',
        'type': 'select',
        'proxies': names.toList(),
      });
    }

    for (final group in groups) {
      final type = _string(group['type'])?.toLowerCase();
      // vp_core 的整组健康检查读取组配置中的 URL。
      group['url'] = options.testUrl;
      if (type == 'url-test') {
        group['interval'] = options.urlTestInterval;
        group['tolerance'] = options.urlTestTolerance;
        // vp_core 对 lazy 组不会启动周期探测，Auto 需要在后台持续选优。
        group['lazy'] = false;
      }
      final members = _strings(group['proxies']);
      // 只保留真实存在的节点/策略组/内置目标，避免 vp_core 校验失败。
      final known = <String>{
        ...names,
        ...groups.map((g) => _string(g['name']) ?? ''),
        'DIRECT',
        'REJECT',
      };
      final filtered = members.where(known.contains).toList();
      if (type == 'url-test') {
        final initial = _string(group.remove('default'));
        if (initial != null && filtered.remove(initial)) {
          filtered.insert(0, initial);
        }
      }
      group['proxies'] = filtered.isEmpty ? <String>['DIRECT'] : filtered;
      if (group['name'] == null || _string(group['name'])!.isEmpty) {
        throw const ClashConfigException('策略组缺少 name');
      }
    }

    if (!groups.any(_isSelectGroup)) {
      groups.insert(0, <String, dynamic>{
        'name': 'PROXY',
        'type': 'select',
        'url': options.testUrl,
        'proxies': names.toList(),
      });
    }
    _applyDefaultOutbound(groups, options);
    return groups;
  }

  /// 把用户预选的节点写进运行配置，内核建组时就选中它。
  ///
  /// 只认组内真实存在的成员：订阅更新后节点可能已经没了，这时保留内核默认选择，
  /// 由控制器再确认，不要把配置写成校验失败。
  void _applyDefaultOutbound(
    List<Map<String, dynamic>> groups,
    KernelRuntimeOptions options,
  ) {
    final groupName = options.defaultOutboundGroup;
    final nodeName = options.defaultOutboundNode;
    if (groupName == null || nodeName == null) return;
    for (final group in groups) {
      if (_string(group['name']) != groupName) continue;
      final members = _strings(group['proxies']);
      if (!members.contains(nodeName)) return;
      group['default'] = nodeName;
      return;
    }
  }

  String _primaryGroup(List<Map<String, dynamic>> groups) {
    for (final group in groups) {
      if (_isSelectGroup(group)) return _string(group['name'])!;
    }
    return _string(groups.first['name'])!;
  }

  /// 订阅里的类型大小写不统一（Select / select），统一按小写比较。
  bool _isSelectGroup(Map<String, dynamic> group) =>
      _string(group['type'])?.toLowerCase() == 'select';

  bool _isMatchRule(String rule) =>
      rule.split(',').first.trim().toUpperCase() == 'MATCH';

  List<String> _rules(
    Object? raw,
    String primary,
    Map<String, String> ruleSetPaths,
  ) {
    final rules = _strings(raw);
    if (rules.isEmpty) {
      if (ruleSetPaths.containsKey('geoip-cn')) {
        rules.add('RULE-SET,geoip-cn,DIRECT');
      }
      if (ruleSetPaths.containsKey('geosite-cn')) {
        rules.add('RULE-SET,geosite-cn,DIRECT');
      }
    }
    if (!rules.any(_isMatchRule)) {
      rules.add('MATCH,$primary');
    }
    return rules;
  }

  List<String> _applyRouteOverrides(
    List<String> subscriptionRules,
    List<String> local,
    RouteOverrideSettings route,
    String primary,
    Set<Object?> outbounds,
    Map<String, String> ruleSetPaths,
    void Function(String)? warn,
  ) {
    bool isMatch(String rule) =>
        rule.split(',').first.trim().toUpperCase() == 'MATCH';
    bool isRuleField(String field) =>
        field.isNotEmpty && !field.contains(RegExp(r'''[,\r\n()\[\]"']'''));
    bool isOutbound(String name) =>
        outbounds.contains(name) && isRuleField(name);

    final subscriptionFinal = subscriptionRules.firstWhere(isMatch);
    final finalParts = subscriptionFinal.split(',');
    // 订阅里写成不带目标的裸 MATCH 时，沿用主策略组而不是越界崩溃。
    final defaultTarget = finalParts.length > 1
        ? finalParts[1].trim()
        : primary;
    final requestedFinal = route.finalOutbound.trim();
    final hasFinalOverride = isOutbound(requestedFinal);
    if (requestedFinal.isNotEmpty && !hasFinalOverride) {
      warn?.call('自定义最终出口不可用，沿用订阅最终出口');
    }
    final finalTarget = hasFinalOverride ? requestedFinal : defaultTarget;
    final rules = <String>[
      if (route.ipMode == RouteIpMode.ipv4Only)
        'IP-CIDR6,::/0,REJECT,no-resolve',
      if (route.ipMode == RouteIpMode.ipv6Only)
        'IP-CIDR,0.0.0.0/0,REJECT,no-resolve',
      if (route.blockQuic) "EXPR,(net == 'udp' && dst.port == 443),REJECT",
    ];
    for (final (index, rule) in route.rules.indexed) {
      if (!rule.enabled) continue;
      if (!supportsVpCoreAndroidMatch(rule.match)) {
        warn?.call('路由规则 ${index + 1} 的条件 ${rule.match.name} 在 Android 不可用');
        continue;
      }
      final target = switch (rule.action) {
        RouteRuleAction.reject => 'REJECT',
        RouteRuleAction.route =>
          rule.outbound.trim().isEmpty
              ? (isOutbound(finalTarget) ? finalTarget : primary)
              : rule.outbound.trim(),
      };
      if (!isOutbound(target)) {
        warn?.call('路由规则 ${index + 1} 的目标出口不可用');
        continue;
      }
      for (final value in rule.values.map((value) => value.trim()).toSet()) {
        if (!isRuleField(value)) {
          warn?.call('路由规则 ${index + 1} 含无效的匹配值');
          continue;
        }
        final payload = switch (rule.match) {
          RouteRuleMatch.domain => 'DOMAIN,$value',
          RouteRuleMatch.domainSuffix =>
            'DOMAIN-SUFFIX,${value.replaceFirst(RegExp(r'^\+?\.'), '')}',
          RouteRuleMatch.domainKeyword => 'DOMAIN-KEYWORD,$value',
          RouteRuleMatch.ipCidr =>
            '${value.contains(':') ? 'IP-CIDR6' : 'IP-CIDR'},$value',
          RouteRuleMatch.port => 'DST-PORT,$value',
          RouteRuleMatch.ipVersion when value == '4' => 'IP-CIDR,0.0.0.0/0',
          RouteRuleMatch.ipVersion when value == '6' => 'IP-CIDR6,::/0',
          _ => null,
        };
        if (payload != null) {
          final flag = rule.match == RouteRuleMatch.ipVersion
              ? ',no-resolve'
              : '';
          rules.add('$payload,$target$flag');
        }
      }
    }
    if (route.privateNetworkDirect && !route.enhanced) {
      rules.addAll(const [
        'IP-CIDR,10.0.0.0/8,DIRECT,no-resolve',
        'IP-CIDR,127.0.0.0/8,DIRECT,no-resolve',
        'IP-CIDR,169.254.0.0/16,DIRECT,no-resolve',
        'IP-CIDR,172.16.0.0/12,DIRECT,no-resolve',
        'IP-CIDR,192.168.0.0/16,DIRECT,no-resolve',
        'IP-CIDR6,::1/128,DIRECT,no-resolve',
        'IP-CIDR6,fc00::/7,DIRECT,no-resolve',
        'IP-CIDR6,fe80::/10,DIRECT,no-resolve',
      ]);
    }
    rules.addAll(local);
    if (route.chinaRulesDirect && !route.enhanced) {
      for (final name in const ['geosite-cn', 'geoip-cn']) {
        if (ruleSetPaths.containsKey(name)) {
          rules.add('RULE-SET,$name,DIRECT');
        } else {
          warn?.call('规则集 $name 不可用');
        }
      }
    }
    rules.addAll(
      hasFinalOverride
          ? subscriptionRules.where((rule) => !isMatch(rule))
          : subscriptionRules,
    );
    if (hasFinalOverride) rules.add('MATCH,$finalTarget');
    return rules;
  }

  Map<String, dynamic> _ruleProviders(
    Object? raw,
    Map<String, String> ruleSetPaths,
    String? providerCacheDir,
  ) {
    final providers = <String, dynamic>{};

    final rawMap = _asMap(raw);
    if (rawMap != null) {
      for (final entry in rawMap.entries) {
        final value = _asMap(entry.value);
        if (value == null) continue;
        providers[entry.key] = Map<String, dynamic>.from(value);
      }
    } else {
      for (final item in _mapList(raw)) {
        final tag = _string(item['tag']) ?? _string(item['name']);
        if (tag == null || tag.isEmpty) continue;
        providers[tag] = Map<String, dynamic>.from(item)..remove('tag');
      }
    }

    // Bind cached rules to their source and parser. A provider name alone
    // can be reused for different URLs after a subscription refresh.
    if (providerCacheDir != null) {
      for (final entry in providers.entries) {
        final provider = entry.value as Map<String, dynamic>;
        final url = _string(provider['url']);
        final path = _string(provider['path']);
        if (url == null || url.isEmpty) continue;
        if (path != null && path.startsWith('/')) continue;
        final identity = jsonEncode([
          entry.key,
          url,
          provider['behavior'],
          provider['format'],
        ]);
        final key = sha256.convert(utf8.encode(identity));
        provider['path'] = '$providerCacheDir/source-$key.rules';
      }
    }

    for (final entry in ruleSetPaths.entries) {
      final path = entry.value;
      final lower = path.toLowerCase();
      providers[entry.key] = <String, dynamic>{
        'type': 'file',
        'behavior': entry.key.contains('geoip')
            ? 'ipcidr'
            : entry.key.contains('geosite')
            ? 'domain'
            : 'classical',
        'format': lower.endsWith('.mrs')
            ? 'mrs'
            : lower.endsWith('.srs')
            ? 'srs'
            : 'yaml',
        'path': path,
      };
    }
    return providers;
  }

  Map<String, dynamic> _deepCopy(Map<String, dynamic> source) {
    // 归一化 YAML 解析产物（YamlMap / YamlList），保证后续可 jsonEncode。
    final value = _jsonSafe(source);
    return jsonDecode(jsonEncode(value)) as Map<String, dynamic>;
  }

  Object? _jsonSafe(Object? value) {
    if (value == null || value is String || value is num || value is bool) {
      return value;
    }
    if (value is Map) {
      return value.map((key, item) => MapEntry('$key', _jsonSafe(item)));
    }
    if (value is Iterable) {
      return value.map(_jsonSafe).toList();
    }
    return value.toString();
  }
}

Map<String, dynamic>? _asMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.map((key, item) => MapEntry('$key', item));
  return null;
}

List<Map<String, dynamic>> _mapList(Object? value) {
  if (value is! List) return const [];
  return value.map(_asMap).whereType<Map<String, dynamic>>().toList();
}

String? _string(Object? value) {
  if (value is String) return value;
  if (value is num || value is bool) return '$value';
  return null;
}

List<String> _strings(Object? value) {
  if (value is String) return value.isEmpty ? <String>[] : <String>[value];
  if (value is! List) return <String>[];
  return value
      .map(_string)
      .whereType<String>()
      .where((item) => item.isNotEmpty)
      .toList();
}

int? _int(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(_string(value) ?? '');
}
