import 'kernel_config_models.dart';

/// 把 sing-box JSON（VPsing 现有订阅格式）转换成 vp_core 可用的 Clash schema。
///
/// 只做“尽量等价”的转换：无法表达的字段写入 [ClashConversionResult.unsupported]，
/// 由调用方决定是否提示用户重新导入，绝不静默丢弃关键配置。
class SingBoxToClash {
  const SingBoxToClash();

  ClashConversionResult convert(
    Map<String, dynamic> source, {
    Map<String, String> ruleSetPaths = const {},
  }) {
    final warnings = <String>[];
    final unsupported = <String>[];

    final proxies = <Map<String, dynamic>>[];
    final groups = <Map<String, dynamic>>[];
    final proxyNames = <String>{};
    final groupTags = <String>{};

    final outbounds = _mapList(source['outbounds']);
    final shadowTls = {
      for (final outbound in outbounds)
        if (outbound['type'] == 'shadowtls' && _string(outbound['tag']) != null)
          _string(outbound['tag'])!: outbound,
    };
    final usedShadowTls = <String>{};
    for (final outbound in outbounds) {
      final type = _string(outbound['type'])?.toLowerCase();
      final tag = _string(outbound['tag']);
      if (type == null || tag == null || tag.isEmpty) {
        warnings.add('跳过缺少 type/tag 的出站');
        continue;
      }
      switch (type) {
        case 'selector':
          groupTags.add(tag);
          groups.add(_selectorGroup(outbound, warnings));
          break;
        case 'urltest':
          groupTags.add(tag);
          groups.add(_urlTestGroup(outbound, warnings));
          break;
        case 'shadowtls':
          break;
        case 'direct':
        case 'block':
        case 'dns':
          // 内置出站由 Clash 的 DIRECT / REJECT 表达，不生成节点。
          break;
        default:
          if (proxyNames.contains(tag)) {
            warnings.add('节点名重复，已跳过：$tag');
            continue;
          }
          final detour = _string(outbound['detour']);
          final wrapper = shadowTls[detour];
          final input = wrapper == null
              ? outbound
              : <String, dynamic>{
                  ...outbound,
                  'server': wrapper['server'],
                  'server_port': wrapper['server_port'],
                  'shadowtls': {
                    'host': _asMap(wrapper['tls'])?['server_name'],
                    'password': wrapper['password'],
                    'version': _int(wrapper['version']) ?? 1,
                  },
                };
          final proxy = _proxy(input, type, tag, warnings, unsupported);
          if (proxy != null && wrapper != null) usedShadowTls.add(detour!);
          if (proxy != null) {
            proxies.add(proxy);
            proxyNames.add(tag);
          }
      }
    }

    for (final tag in shadowTls.keys.where(
      (tag) => !usedShadowTls.contains(tag),
    )) {
      unsupported.add('ShadowTLS 出站 $tag 需要兼容的代理出站通过 detour 引用');
    }
    final route = _asMap(source['route']);
    final rules = _rules(
      route,
      ruleSetPaths.keys.toSet(),
      warnings,
      unsupported,
    );
    final finalTarget = _target(_string(route?['final']));
    if (finalTarget != null) {
      rules.removeWhere((rule) => rule.startsWith('MATCH,'));
      rules.add('MATCH,$finalTarget');
    }

    final providers = _ruleProviders(route, ruleSetPaths, warnings);
    final dns = _dns(source['dns'], warnings, unsupported);

    final config = <String, dynamic>{
      'proxies': proxies,
      'proxy-groups': groups,
      'rules': rules,
      if (providers.isNotEmpty) 'rule-providers': providers,
      if (dns.isNotEmpty) 'dns': dns,
    };

    final logLevel = _string(_asMap(source['log'])?['level']);
    if (logLevel != null) config['log-level'] = logLevel;

    return ClashConversionResult(
      config: config,
      warnings: warnings,
      unsupported: unsupported,
    );
  }

  /// 策略组成员里的 sing-box 内置出站（direct/block）要映射成 Clash 的
  /// DIRECT/REJECT，否则会被配置构建器当作不存在的成员过滤掉。
  List<String> _groupMembers(Object? raw) => _strings(
    raw,
  ).map(_target).whereType<String>().toList();

  Map<String, dynamic> _selectorGroup(
    Map<String, dynamic> source,
    List<String> warnings,
  ) {
    final members = _groupMembers(source['outbounds']);
    final selected = _target(_string(source['default']));
    if (selected != null && members.remove(selected)) {
      members.insert(0, selected);
    }
    if (members.isEmpty) warnings.add('策略组 ${source['tag']} 没有成员');
    return <String, dynamic>{
      'name': _string(source['tag']),
      'type': 'select',
      'proxies': members,
    };
  }

  Map<String, dynamic> _urlTestGroup(
    Map<String, dynamic> source,
    List<String> warnings,
  ) {
    final members = _groupMembers(source['outbounds']);
    if (members.isEmpty) warnings.add('策略组 ${source['tag']} 没有成员');
    final interval = _durationSeconds(_string(source['interval']));
    return <String, dynamic>{
      'name': _string(source['tag']),
      'type': 'url-test',
      'proxies': members,
      'default': ?_target(_string(source['default'])),
      'url': _string(source['url']) ?? 'https://www.gstatic.com/generate_204',
      'interval': interval ?? 300,
      'tolerance': _int(source['tolerance']) ?? 50,
    };
  }

  Map<String, dynamic>? _proxy(
    Map<String, dynamic> source,
    String type,
    String tag,
    List<String> warnings,
    List<String> unsupported,
  ) {
    final server = _string(source['server']);
    final port = _int(source['server_port']);
    if (server == null || port == null) {
      warnings.add('节点 $tag 缺少 server/server_port，已跳过');
      return null;
    }

    final proxy = <String, dynamic>{
      'name': tag,
      'type': _proxyType(type),
      'server': server,
      'port': port,
      // mihomo/vp_core 的 Clash 语义默认关闭 UDP，必须显式打开。
      'udp': true,
    };

    final tls = _asMap(source['tls']);
    final transport = _asMap(source['transport']);
    switch (type) {
      case 'vmess':
        _put(proxy, 'uuid', source['uuid']);
        _put(proxy, 'alterId', source['alter_id'] ?? source['alterId']);
        _put(proxy, 'cipher', source['security'] ?? source['cipher']);
        _applyTls(proxy, tls, useSniField: false);
        break;
      case 'vless':
        _put(proxy, 'uuid', source['uuid']);
        _put(proxy, 'flow', source['flow']);
        _put(
          proxy,
          'packet-encoding',
          source['packet_encoding'] ?? source['packet-encoding'],
        );
        _applyTls(proxy, tls, useSniField: false);
        break;
      case 'trojan':
        _put(proxy, 'password', source['password']);
        _applyTls(proxy, tls, useSniField: false);
        break;
      case 'shadowsocks':
        _put(proxy, 'cipher', source['method'] ?? source['cipher']);
        _put(proxy, 'password', source['password']);
        break;
      case 'hysteria2':
        _put(proxy, 'password', source['password']);
        _put(proxy, 'sni', tls?['server_name'] ?? source['sni']);
        _put(proxy, 'skip-cert-verify', tls?['insecure']);
        _put(proxy, 'alpn', tls?['alpn']);
        _put(proxy, 'ports', _ports(source['server_ports']));
        // 内核支持 salamander 混淆；不映射的话带混淆的节点能导入但连不上。
        final obfs = _asMap(source['obfs']);
        _put(proxy, 'obfs', obfs?['type']);
        _put(proxy, 'obfs-password', obfs?['password']);
        break;
      case 'hysteria':
        _put(proxy, 'auth-str', source['auth_str']);
        _put(proxy, 'up', source['up_mbps']);
        _put(proxy, 'down', source['down_mbps']);
        _put(proxy, 'sni', tls?['server_name'] ?? source['sni']);
        _put(proxy, 'skip-cert-verify', tls?['insecure']);
        _put(proxy, 'alpn', tls?['alpn']);
        break;
      case 'tuic':
        _put(proxy, 'uuid', source['uuid']);
        _put(proxy, 'password', source['password']);
        _put(proxy, 'congestion-controller', source['congestion_control']);
        _put(proxy, 'udp-relay-mode', source['udp_relay_mode']);
        _put(proxy, 'sni', tls?['server_name'] ?? source['sni']);
        _put(proxy, 'skip-cert-verify', tls?['insecure']);
        _put(proxy, 'alpn', tls?['alpn']);
        break;
      case 'anytls':
        _put(proxy, 'password', source['password']);
        _put(proxy, 'sni', tls?['server_name'] ?? source['sni']);
        _put(proxy, 'skip-cert-verify', tls?['insecure']);
        break;
      case 'juicity':
        if (_string(source['uuid'])?.isNotEmpty != true ||
            _string(source['password'])?.isNotEmpty != true) {
          warnings.add('Juicity 节点 $tag 缺少 UUID 或密码');
          return null;
        }
        _put(proxy, 'uuid', source['uuid']);
        _put(proxy, 'password', source['password']);
        _put(proxy, 'sni', tls?['server_name'] ?? source['sni']);
        _put(proxy, 'skip-cert-verify', tls?['insecure'] ?? source['insecure']);
        _put(
          proxy,
          'congestion-controller',
          source['congestion_control'] ?? source['congestion_controller'],
        );
        _put(
          proxy,
          'pinned-cert-chain',
          source['pinned_cert_chain'] ?? source['pinned_certchain_sha256'],
        );
        break;
      case 'openvpn':
        final proto = _string(source['proto']) ?? 'tcp';
        if (proto != 'tcp' ||
            (_string(source['ca'])?.isNotEmpty != true &&
                source['insecure'] != true &&
                tls?['insecure'] != true)) {
          unsupported.add('OpenVPN 节点 $tag 需要 TCP 和内联 CA PEM（或显式跳过证书验证）');
          return null;
        }
        proxy['proto'] = 'tcp';
        proxy['udp'] = false;
        for (final key in const [
          'username',
          'password',
          'ca',
          'cert',
          'key',
          'cipher',
        ]) {
          _put(proxy, key, source[key]);
        }
        _put(proxy, 'skip-cert-verify', tls?['insecure'] ?? source['insecure']);
        break;
      case 'wireguard':
        unsupported.add('wireguard 分享链接暂未支持，节点 $tag 已跳过');
        return null;
      default:
        unsupported.add('不支持的出站类型：$type（节点 $tag）');
        return null;
    }

    final shadowTlsPlugin = source['plugin'] == 'shadow-tls';
    final shadowTls =
        source['shadowtls'] ??
        (shadowTlsPlugin
            ? source['plugin_opts'] ?? const <String, dynamic>{}
            : null);
    if (shadowTls != null) {
      final opts = _shadowTlsOptions(shadowTls);
      if (opts == null ||
          !const {'shadowsocks', 'vmess', 'vless', 'trojan'}.contains(type)) {
        unsupported.add('节点 $tag 的 ShadowTLS 需要兼容协议、v3、伪装域名和密码');
        return null;
      }
      if (type == 'shadowsocks') {
        proxy['plugin'] = 'shadow-tls';
        proxy['plugin-opts'] = opts;
      } else {
        proxy['shadowtls-opts'] = opts;
      }
    }
    _applyTransport(proxy, transport, warnings, tag);
    return proxy;
  }

  void _applyTls(
    Map<String, dynamic> proxy,
    Map<String, dynamic>? tls, {
    required bool useSniField,
  }) {
    if (tls == null || tls['enabled'] != true) return;
    if (useSniField) {
      _put(proxy, 'sni', tls['server_name']);
    } else {
      proxy['tls'] = true;
      _put(proxy, 'servername', tls['server_name']);
    }
    _put(proxy, 'skip-cert-verify', tls['insecure']);
    _put(proxy, 'alpn', tls['alpn']);

    final utls = _asMap(tls['utls']);
    _put(proxy, 'client-fingerprint', utls?['fingerprint']);

    final reality = _asMap(tls['reality']);
    if (reality != null && reality['enabled'] == true) {
      proxy['reality-opts'] = <String, dynamic>{
        if (_string(reality['public_key']) != null)
          'public-key': _string(reality['public_key']),
        if (_string(reality['short_id']) != null)
          'short-id': _string(reality['short_id']),
      };
    }
  }

  void _applyTransport(
    Map<String, dynamic> proxy,
    Map<String, dynamic>? transport,
    List<String> warnings,
    String tag,
  ) {
    if (transport == null) return;
    final type = _string(transport['type'])?.toLowerCase();
    switch (type) {
      case 'ws':
        proxy['network'] = 'ws';
        // 内核的 ws-opts.headers 值必须是字符串；sing-box 允许写成列表，
        // 直接取字符串会得到 null 并让整份配置反序列化失败。
        final hostHeader = _strings(_asMap(transport['headers'])?['Host']);
        proxy['ws-opts'] = <String, dynamic>{
          'path': _string(transport['path']) ?? '/',
          if (hostHeader.isNotEmpty)
            'headers': <String, dynamic>{'Host': hostHeader.first},
        };
        break;
      case 'grpc':
        proxy['network'] = 'grpc';
        proxy['grpc-opts'] = <String, dynamic>{
          'grpc-service-name': _string(transport['service_name']) ?? '',
        };
        break;
      case 'http':
      case 'h2':
        proxy['network'] = 'http';
        proxy['http-opts'] = <String, dynamic>{
          if (_string(transport['path']) != null)
            'path': <String>[_string(transport['path'])!],
          if (_strings(transport['host']).isNotEmpty)
            'headers': <String, dynamic>{'Host': _strings(transport['host'])},
        };
        break;
      case 'xhttp':
      case 'splithttp':
        proxy['network'] = 'xhttp';
        proxy['xhttp-opts'] = {
          'path': _string(transport['path']) ?? '/',
          'host': ?_string(transport['host']),
          'mode': ?_string(transport['mode']),
          'headers': ?_asMap(
            transport['headers'],
          )?.map((key, value) => MapEntry(key, value.toString())),
        };
        break;
      case 'httpupgrade':
        proxy['network'] = 'httpupgrade';
        proxy['ws-opts'] = <String, dynamic>{
          'path': _string(transport['path']) ?? '/',
          'v2ray-http-upgrade': true,
          if (_string(transport['host']) != null)
            'headers': <String, dynamic>{'Host': _string(transport['host'])},
        };
        break;
      default:
        warnings.add('节点 $tag 的传输类型 $type 未映射');
    }
  }

  Map<String, dynamic>? _shadowTlsOptions(Object raw) {
    final options = raw is String
        ? <String, dynamic>{
            for (final option in raw.split(';'))
              if (option.indexOf('=') > 0)
                option.substring(0, option.indexOf('=')): option.substring(
                  option.indexOf('=') + 1,
                ),
          }
        : _asMap(raw);
    final host = _string(options?['host']);
    final password = _string(options?['password']);
    final version = _int(options?['version']) ?? 3;
    if (host == null ||
        password == null ||
        host.isEmpty ||
        password.isEmpty ||
        version != 3) {
      return null;
    }
    return {
      'host': host,
      'password': password,
      'version': version,
      'port': ?_int(options?['port']),
    };
  }

  List<String> _rules(
    Map<String, dynamic>? route,
    Set<String> knownRuleSets,
    List<String> warnings,
    List<String> unsupported,
  ) {
    final rules = <String>[];
    if (route == null) return rules;

    for (final rule in _mapList(route['rules'])) {
      final action = _string(rule['action']);
      if (action == 'sniff' || action == 'hijack-dns') continue;
      if (_string(rule['clash_mode']) != null) continue;

      // 无法映射的匹配条件若被静默丢弃，规则会变宽甚至退化成 MATCH，
      // 把其后所有规则变成死规则，必须整条拒绝。
      final unmapped = <String>[
        if (rule['type'] == 'logical' || rule['rules'] != null) 'logical',
        if (rule['invert'] == true) 'invert',
        if (rule['ip_is_private'] == false) 'ip_is_private=false',
        for (final key in _unmappedRuleKeys)
          if (rule[key] != null) key,
      ];
      if (unmapped.isNotEmpty) {
        unsupported.add('规则条件（${unmapped.join('+')}）暂不支持：$rule');
        continue;
      }

      final fields = <String>[
        'domain',
        'domain_suffix',
        'domain_keyword',
        'domain_regex',
        'ip_cidr',
        'source_ip_cidr',
        'process_name',
        'geoip',
        'geosite',
        'rule_set',
        'protocol',
        'network',
        'port',
        'ip_is_private',
      ].where((key) => rule[key] != null).toList();

      final isReject = action == 'reject';
      final target = isReject ? 'REJECT' : _target(_string(rule['outbound']));
      if (target == null) {
        unsupported.add('规则缺少可映射的 outbound：$rule');
        continue;
      }

      if (fields.isEmpty) {
        if (isReject) {
          rules.add('MATCH,REJECT');
        } else if (action == 'route') {
          rules.add('MATCH,$target');
        }
        continue;
      }

      if (fields.length > 1) {
        // sing-box 同一规则内的多个字段是 AND 语义；Clash 传统规则无法
        // 无损表达，逐条展开会改变语义，因此明确列为不支持。
        unsupported.add('复合规则（${fields.join('+')}）暂不支持：$rule');
        continue;
      }

      final field = fields.single;
      switch (field) {
        case 'domain':
          for (final value in _strings(rule['domain'])) {
            rules.add('DOMAIN,$value,$target');
          }
          break;
        case 'domain_suffix':
          for (final value in _strings(rule['domain_suffix'])) {
            rules.add('DOMAIN-SUFFIX,$value,$target');
          }
          break;
        case 'domain_keyword':
          for (final value in _strings(rule['domain_keyword'])) {
            rules.add('DOMAIN-KEYWORD,$value,$target');
          }
          break;
        case 'domain_regex':
          for (final value in _strings(rule['domain_regex'])) {
            rules.add('DOMAIN-REGEX,$value,$target');
          }
          break;
        case 'ip_cidr':
          for (final value in _strings(rule['ip_cidr'])) {
            rules.add('IP-CIDR,$value,$target,no-resolve');
          }
          break;
        case 'source_ip_cidr':
          for (final value in _strings(rule['source_ip_cidr'])) {
            rules.add('SRC-IP-CIDR,$value,$target');
          }
          break;
        case 'process_name':
          for (final value in _strings(rule['process_name'])) {
            rules.add('PROCESS-NAME,$value,$target');
          }
          break;
        case 'geoip':
          for (final value in _strings(rule['geoip'])) {
            rules.add('GEOIP,$value,$target');
          }
          break;
        case 'geosite':
          for (final value in _strings(rule['geosite'])) {
            rules.add('GEOSITE,$value,$target');
          }
          break;
        case 'rule_set':
          for (final value in _strings(rule['rule_set'])) {
            if (!knownRuleSets.contains(value)) {
              unsupported.add('规则引用了未定义的 rule_set：$value');
              continue;
            }
            rules.add('RULE-SET,$value,$target');
          }
          break;
        case 'protocol':
          final protocols = _strings(rule['protocol']);
          if (protocols.length == 1 && protocols.single == 'quic') {
            rules.add('AND,((NETWORK,UDP),(DST-PORT,443)),$target');
          } else {
            unsupported.add('protocol 规则暂不支持：$protocols');
          }
          break;
        case 'network':
          final networks = _strings(rule['network']);
          if (networks.length == 1) {
            rules.add('NETWORK,${networks.single.toUpperCase()},$target');
          } else {
            unsupported.add('network 规则暂不支持：$networks');
          }
          break;
        case 'port':
          final value = _int(rule['port']);
          if (value != null) {
            rules.add('DST-PORT,$value,$target');
          } else {
            unsupported.add('端口范围规则暂不支持：${rule['port']}');
          }
          break;
        case 'ip_is_private':
          for (final cidr in _privateCidrs) {
            rules.add('IP-CIDR,$cidr,$target,no-resolve');
          }
          break;
      }
    }
    return rules;
  }

  Map<String, dynamic> _ruleProviders(
    Map<String, dynamic>? route,
    Map<String, String> ruleSetPaths,
    List<String> warnings,
  ) {
    final providers = <String, dynamic>{};
    for (final item in _mapList(route?['rule_set'])) {
      final tag = _string(item['tag']);
      if (tag == null || tag.isEmpty) continue;
      final url = _string(item['url']);
      final path =
          ruleSetPaths[tag] ??
          _string(item['path']) ??
          (url == null ? null : '.cache/$tag.srs');
      if (path == null) {
        warnings.add('rule_set $tag 既没有本地路径也没有下载地址');
        continue;
      }
      final format = _ruleFormat(url ?? path);
      providers[tag] = <String, dynamic>{
        'type': 'file',
        'behavior': _behavior(tag),
        'format': format,
        'path': path,
      };
    }
    return providers;
  }

  Map<String, dynamic> _dns(
    Object? raw,
    List<String> warnings,
    List<String> unsupported,
  ) {
    final dns = _asMap(raw);
    if (dns == null) return const {};

    final nameservers = <String>[];
    String? fakeIpRange;
    for (final server in _mapList(dns['servers'])) {
      final type = _string(server['type'])?.toLowerCase();
      if (type == 'fakeip') {
        fakeIpRange = _string(server['inet4_range']) ?? fakeIpRange;
        continue;
      }
      if (type == 'local') continue;
      final url = _dnsServerUrl(server);
      if (url == null) {
        warnings.add('DNS 上游未映射：$server');
        continue;
      }
      if (!nameservers.contains(url)) nameservers.add(url);
    }

    final policy = <String, dynamic>{};
    for (final rule in _mapList(dns['rules'])) {
      if (_string(rule['clash_mode']) != null) continue;
      final serverUrl = _dnsServerUrlById(dns, _string(rule['server']));
      if (serverUrl == null) continue;
      for (final suffix in _strings(rule['domain_suffix'])) {
        final key = suffix.startsWith('.') ? '+$suffix' : '+.$suffix';
        policy[key] = serverUrl;
      }
      for (final tag in _strings(rule['rule_set'])) {
        if (tag.startsWith('geosite-')) {
          policy['geosite:${tag.substring('geosite-'.length)}'] = serverUrl;
        } else {
          unsupported.add('DNS rule_set 策略未映射：$tag');
        }
      }
    }

    final strategy = _string(dns['strategy']);
    final ipv6 = switch (strategy) {
      'prefer_ipv6' || 'ipv6_only' => true,
      'prefer_ipv4' || 'ipv4_only' => false,
      _ => null,
    };

    return <String, dynamic>{
      if (nameservers.isNotEmpty) 'nameserver': nameservers,
      if (fakeIpRange != null) ...{
        'enhanced-mode': 'fake-ip',
        'fake-ip-range': fakeIpRange,
      },
      if (policy.isNotEmpty) 'nameserver-policy': policy,
      'ipv6': ?ipv6,
    };
  }

  String? _dnsServerUrlById(Map<String, dynamic> dns, String? tag) {
    if (tag == null) return null;
    for (final server in _mapList(dns['servers'])) {
      if (_string(server['tag']) == tag) return _dnsServerUrl(server);
    }
    return null;
  }

  String? _dnsServerUrl(Map<String, dynamic> server) {
    final type = _string(server['type'])?.toLowerCase();
    final host = _string(server['server']);
    if (host == null || host.isEmpty) return null;
    final port = _int(server['server_port']);
    switch (type) {
      case 'https':
        final path = _string(server['path']) ?? '/dns-query';
        return 'https://${port == null ? host : '$host:$port'}$path';
      case 'tls':
      case 'dot':
        return 'tls://${port == null ? host : '$host:$port'}';
      case 'udp':
        return port == null ? host : '$host:$port';
      case 'tcp':
        return 'tcp://${port == null ? host : '$host:$port'}';
      default:
        return null;
    }
  }

  String? _target(String? tag) {
    if (tag == null || tag.isEmpty) return null;
    final lower = tag.toLowerCase();
    if (lower == 'direct') return 'DIRECT';
    if (lower == 'block' || lower == 'reject') return 'REJECT';
    if (lower == 'dns') return null;
    return tag;
  }

  String _proxyType(String type) => switch (type) {
    'shadowsocks' => 'ss',
    'hysteria' => 'hysteria',
    _ => type,
  };

  String _ruleFormat(String source) {
    final lower = source.toLowerCase();
    if (lower.endsWith('.srs')) return 'srs';
    if (lower.endsWith('.mrs')) return 'mrs';
    return 'yaml';
  }

  String _behavior(String tag) {
    final lower = tag.toLowerCase();
    if (lower.contains('geoip') || lower.contains('ip')) return 'ipcidr';
    if (lower.contains('geosite') || lower.contains('domain')) return 'domain';
    return 'classical';
  }

  String? _ports(Object? raw) {
    final values = _strings(raw);
    if (values.isEmpty) return null;
    return values.map((value) => value.replaceAll(':', '-')).join(',');
  }

  void _put(Map<String, dynamic> map, String key, Object? value) {
    if (value == null) return;
    if (value is String && value.isEmpty) return;
    if (value is List && value.isEmpty) return;
    map[key] = value;
  }

  /// Clash 规则表达不了的 sing-box 匹配条件。
  static const _unmappedRuleKeys = <String>[
    'inbound',
    'port_range',
    'source_port',
    'source_port_range',
    'ip_version',
    'user',
    'user_id',
    'package_name',
    'auth_user',
    'query_type',
    'network_type',
    'network_is_expensive',
    'network_is_constrained',
    'wifi_ssid',
    'wifi_bssid',
    'process_path',
    'process_path_regex',
    'rule_set_ip_cidr_match_source',
  ];

  static const _privateCidrs = <String>[
    '10.0.0.0/8',
    '172.16.0.0/12',
    '192.168.0.0/16',
    '127.0.0.0/8',
    '169.254.0.0/16',
    '::1/128',
    'fc00::/7',
    'fe80::/10',
  ];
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
      .where((e) => e.isNotEmpty)
      .toList();
}

int? _int(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(_string(value) ?? '');
}

int? _durationSeconds(String? value) {
  if (value == null || value.isEmpty) return null;
  final match = RegExp(r'^(\d+)\s*(ms|s|m|h)?$').firstMatch(value);
  if (match == null) return null;
  final amount = int.tryParse(match.group(1)!);
  if (amount == null) return null;
  return switch (match.group(2)) {
    'ms' => (amount / 1000).ceil(),
    'm' => amount * 60,
    'h' => amount * 3600,
    _ => amount,
  };
}
