import 'package:vpsing/data/services/route_settings.dart';
import 'package:vpsing/data/services/kernel/clash_config_builder.dart';
import 'package:vpsing/data/services/kernel/kernel_config_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const builder = ClashConfigBuilder();

  test('覆盖控制器、TUN、DNS 与规则集路径', () {
    final config = builder.build(
      base: _base(),
      options: const KernelRuntimeOptions(
        apiPort: 9091,
        apiSecret: 'secret',
        mixedPort: 7890,
        tunMtu: 1400,
        tunAddress: '172.19.0.1',
        tunPrefix: 30,
        fakeIpRange: '198.18.0.0/15',
        nameservers: ['https://doh.pub/dns-query', '223.5.5.5'],
      ),
      ruleSetPaths: const {
        'geoip-cn': '/data/rule_sets/geoip-cn.srs',
        'geosite-cn': '/data/rule_sets/geosite-cn.srs',
      },
    );

    expect(config['external-controller'], '127.0.0.1:9091');
    expect(config['secret'], 'secret');
    expect(config['mixed-port'], 7890);
    expect(config['allow-lan'], isFalse);
    expect(config['mode'], 'rule');

    // 连接资源预算随运行配置下发（#09 / #14）
    final limits = config['resource-limits'] as Map;
    expect(limits['memory-bytes'], 96 * 1024 * 1024);
    expect(limits['dns-concurrency'], 64);

    final tun = config['tun'] as Map;
    expect(tun['enable'], isTrue);
    expect(tun['auto-route'], isFalse);
    expect(tun['netmask'], '255.255.255.252');
    expect(tun['mtu'], 1400);

    final dns = config['dns'] as Map;
    expect(dns['nameserver'], ['https://doh.pub/dns-query', '223.5.5.5']);
    expect(dns['enhanced-mode'], 'fake-ip');
    expect(dns['ipv6'], isFalse);
    expect(dns.containsKey('servers'), isFalse);
    expect(dns.containsKey('rules'), isFalse);
    expect(dns['fake-ip-filter'], contains('+.lan'));

    final proxies = (config['proxies'] as List).cast<Map>();
    expect(proxies.single['udp'], isTrue);

    final providers = (config['rule-providers'] as Map).cast<String, dynamic>();
    expect(providers['custom'], isNotNull);
    expect((providers['geoip-cn'] as Map)['behavior'], 'ipcidr');
    expect((providers['geosite-cn'] as Map)['behavior'], 'domain');

    final rules = (config['rules'] as List).cast<String>();
    expect(rules.last, 'MATCH,PROXY');
  });

  test('缺少 select 组时自动补一个 PROXY 组', () {
    final config = builder.build(
      base: {
        'proxies': [
          {
            'name': 'hk',
            'type': 'vless',
            'server': 'example.com',
            'port': 443,
            'uuid': 'uuid',
          },
        ],
        'proxy-groups': [
          {
            'name': 'AUTO',
            'type': 'url-test',
            'lazy': true,
            'proxies': ['DIRECT', 'hk'],
            'default': 'hk',
          },
        ],
        'rules': ['MATCH,AUTO'],
      },
      options: const KernelRuntimeOptions(
        apiPort: 9091,
        apiSecret: 'secret',
        logLevel: 'debug',
        testUrl: 'https://example.com/204',
        urlTestInterval: 60,
        urlTestTolerance: 100,
      ),
    );

    final groups = (config['proxy-groups'] as List).cast<Map>();
    expect(groups.first['name'], 'PROXY');
    expect(groups.first['type'], 'select');
    expect(groups.first['proxies'], ['hk']);
    expect(groups.first['url'], 'https://example.com/204');
    expect(config['rules'], ['MATCH,AUTO']);
    expect(config['log-level'], 'debug');
    expect(groups.last['url'], 'https://example.com/204');
    expect(groups.last['interval'], 60);
    expect(groups.last['tolerance'], 100);
    expect(groups.last['lazy'], isFalse);
    expect(groups.last['proxies'], ['hk', 'DIRECT']);
    expect(groups.last, isNot(contains('default')));
  });

  test('Hosts 覆写同名项并保留订阅，排除列表与内置项合并', () {
    final base = _base();
    base['hosts'] = {'Home.test': '192.0.2.1', 'other.test': '192.0.2.2'};
    final dns = base['dns'] as Map;
    dns['fake_ip_filter'] = ['+.old.test', 'localhost'];
    dns['fake_ip_range'] = '198.18.0.0/15';
    dns['enhanced_mode'] = 'fake-ip';
    final config = builder.build(
      base: base,
      options: const KernelRuntimeOptions(
        apiPort: 9091,
        apiSecret: 'secret',
        dnsHosts: {
          'home.test': ['192.0.2.3', '::1'],
        },
        fakeIpFilter: ['+.old.test', '+.new.test'],
        fakeIpRange: '198.19.0.0/16',
      ),
    );
    expect(config['hosts'], {
      'home.test': ['192.0.2.3', '::1'],
      'other.test': '192.0.2.2',
    });
    expect(
      config['dns']['fake-ip-filter'],
      unorderedEquals(['+.old.test', '+.new.test', '+.lan', 'localhost']),
    );
    expect(config['dns']['fake-ip-range'], '198.19.0.0/16');
    expect(config['tun']['fake-ip-range'], '198.19.0.0/16');
    expect(config['dns'].containsKey('fake_ip_range'), false);
    expect(base['hosts']['Home.test'], '192.0.2.1');
    expect(dns['fake_ip_filter'], ['+.old.test', 'localhost']);
  });

  test(
    'attachment rule pack is local, ordered before subscription, and route-aware',
    () {
      final base = _base()
        ..['rules'] = ['DOMAIN-SUFFIX,video.example,DIRECT', 'MATCH,PROXY'];
      final paths = <String, String>{
        'geosite-google': '/local/google.mrs',
        'geoip-private': '/local/private.mrs',
        'ads-awavenue': '/local/ads.mrs',
        'geoip-google': '/local/google-ip.mrs',
      };
      final config = builder.build(
        base: base,
        ruleSetPaths: const {'geosite-cn': '/built/cn.srs'},
        localFiles: paths,
        options: KernelRuntimeOptions(
          apiPort: 9091,
          apiSecret: 'secret',
          route: const RouteOverrideSettings(
            enabled: true,
            enhanced: true,
            localExits: {LocalCategory.google: LocalExit.automatic},
          ),
        ),
      );
      final rules = (config['rules'] as List).cast<String>();
      final providers = config['rule-providers'] as Map;
      expect(
        providers.values
            .where((v) => (v as Map)['path'].toString().startsWith('/local/'))
            .length,
        4,
      );
      expect(rules.first, 'RULE-SET,vpsing-geoip-private,DIRECT,no-resolve');
      expect(
        rules.indexWhere((r) => r.contains('vpsing-ads-awavenue')),
        lessThan(rules.indexOf('DOMAIN-SUFFIX,video.example,DIRECT')),
      );
      expect(
        rules.indexWhere(
          (r) => r.contains('vpsing-geosite-google') && r.endsWith(',AUTO'),
        ),
        lessThan(rules.indexOf('DOMAIN-SUFFIX,video.example,DIRECT')),
      );
      expect(rules.last, 'MATCH,PROXY');
      final original = builder.build(base: _base(), options: _options());
      expect((original['rules'] as List), ['MATCH,PROXY']);
    },
  );

  test('DNS 上游策略按模式保留或替换', () {
    final base = _base();
    final dns = base['dns'] as Map<String, dynamic>;
    dns['nameserver-policy'] = {'old.example': '9.9.9.9'};
    dns['fallback-filter'] = {
      'domain': ['old.example'],
    };
    final inherited =
        builder.build(base: base, options: _options())['dns'] as Map;
    expect(inherited['nameserver-policy'], dns['nameserver-policy']);
    expect(inherited['fallback-filter'], dns['fallback-filter']);
    final overridden =
        builder.build(
              base: base,
              options: const KernelRuntimeOptions(
                apiPort: 9091,
                apiSecret: 'secret',
                ipv6: true,
                dnsUpstreamOverrides: {
                  'nameserver-policy': {
                    'example.com': ['1.1.1.1'],
                  },
                  'default-nameserver': ['8.8.8.8'],
                  'fallback': ['tcp://9.9.9.9'],
                },
              ),
            )['dns']
            as Map;
    expect(overridden['nameserver-policy'], {
      'example.com': ['1.1.1.1'],
    });
    expect(overridden['default-nameserver'], ['8.8.8.8']);
    expect(overridden['fallback'], ['tcp://9.9.9.9']);
    expect(overridden.containsKey('fallback-filter'), isFalse);
    expect(overridden['ipv6'], isTrue);
    expect(dns['nameserver-policy'], {'old.example': '9.9.9.9'});
  });

  test('订阅 dns 里的下划线缓存写法会被清掉，只留 App 写入的一种', () {
    final base = _base();
    final dns = base['dns'] as Map<String, dynamic>;
    // 订阅/转换器可能给出下划线写法：内核把两种写法注册为同一字段的 alias，
    // 并存时 serde 报 duplicate field，整份配置解析失败。
    dns['cache_enabled'] = false;
    dns['independent_cache'] = false;
    dns['disable_cache'] = true;

    final enabled =
        builder.build(base: base, options: _options())['dns'] as Map;
    expect(enabled['cache-enabled'], isTrue);
    expect(enabled['independent-cache'], isTrue);
    expect(enabled.containsKey('cache_enabled'), isFalse);
    expect(enabled.containsKey('independent_cache'), isFalse);
    expect(enabled.containsKey('disable_cache'), isFalse);
    expect(enabled.containsKey('disable-cache'), isFalse);

    final disabled =
        builder.build(
              base: base,
              options: const KernelRuntimeOptions(
                apiPort: 9091,
                apiSecret: 'secret',
                dnsCacheEnabled: false,
                dnsIndependentCache: false,
              ),
            )['dns']
            as Map;
    expect(disabled['cache-enabled'], isFalse);
    expect(disabled['independent-cache'], isFalse);
    expect(disabled['disable-cache'], isTrue);
    expect(disabled.containsKey('cache_enabled'), isFalse);
    expect(disabled.containsKey('independent_cache'), isFalse);
    expect(disabled.containsKey('disable_cache'), isFalse);
  });

  test('结构化路由覆盖优先级、跳过无 Android 上下文条件', () {
    final warnings = <String>[];
    final config = builder.build(
      base: _base(),
      options: const KernelRuntimeOptions(
        apiPort: 9091,
        apiSecret: 'secret',
        route: RouteOverrideSettings(
          enabled: true,
          blockQuic: true,
          finalOutbound: 'DIRECT',
          rules: [
            CustomRouteRule(
              match: RouteRuleMatch.domainSuffix,
              values: ['.example.org'],
            ),
            CustomRouteRule(
              match: RouteRuleMatch.processName,
              values: ['app'],
              action: RouteRuleAction.reject,
            ),
            CustomRouteRule(
              match: RouteRuleMatch.port,
              values: ['400-499'],
              action: RouteRuleAction.reject,
            ),
            CustomRouteRule(match: RouteRuleMatch.ipVersion, values: ['6']),
          ],
        ),
      ),
      onWarning: warnings.add,
    );
    expect(config['rules'], [
      "EXPR,(net == 'udp' && dst.port == 443),REJECT",
      'DOMAIN-SUFFIX,example.org,DIRECT',
      'DST-PORT,400-499,REJECT',
      'IP-CIDR6,::/0,DIRECT,no-resolve',
      'MATCH,DIRECT',
    ]);
    expect(warnings.single, contains('processName'));
  });

  test('预选节点写进对应策略组的 default，不存在的节点不写', () {
    final base = _base();
    (base['proxy-groups'] as List).add({
      'name': 'Pick',
      'type': 'select',
      'proxies': ['hk', 'DIRECT'],
    });
    final selected = builder.build(
      base: _base(),
      options: const KernelRuntimeOptions(
        apiPort: 9091,
        apiSecret: 'secret',
        defaultOutboundGroup: 'PROXY',
        defaultOutboundNode: 'hk',
      ),
    );
    final groups = (selected['proxy-groups'] as List).cast<Map>();
    expect(groups.firstWhere((g) => g['name'] == 'PROXY')['default'], 'hk');
    expect(
      groups.firstWhere((g) => g['name'] == 'AUTO').containsKey('default'),
      isFalse,
    );

    // 组内没有该节点（订阅已更新）时不写，避免内核校验失败
    final missing = builder.build(
      base: _base(),
      options: const KernelRuntimeOptions(
        apiPort: 9091,
        apiSecret: 'secret',
        defaultOutboundGroup: 'PROXY',
        defaultOutboundNode: 'gone',
      ),
    );
    final missingGroups = (missing['proxy-groups'] as List).cast<Map>();
    expect(missingGroups.first.containsKey('default'), isFalse);

    // 组名不存在时也不写
    final noGroup = builder.build(
      base: _base(),
      options: const KernelRuntimeOptions(
        apiPort: 9091,
        apiSecret: 'secret',
        defaultOutboundGroup: 'NOPE',
        defaultOutboundNode: 'hk',
      ),
    );
    final noGroupGroups = (noGroup['proxy-groups'] as List).cast<Map>();
    expect(noGroupGroups.any((g) => g.containsKey('default')), isFalse);
  });

  test('没有代理节点时拒绝构建', () {
    expect(
      () => builder.build(
        base: {'proxies': [], 'rules': []},
        options: _options(),
      ),
      throwsA(isA<ClashConfigException>()),
    );
  });

  test('空密钥与非法端口尽早失败', () {
    expect(
      () => const KernelRuntimeOptions(apiPort: 0, apiSecret: '').validate(),
      throwsA(isA<ClashConfigException>()),
    );
  });

  test('订阅自带的 resource-limits 被客户端预算覆盖', () {
    final base = _base();
    base['resource-limits'] = {'max-connections': 5, 'memory-bytes': 1};
    // 下划线写法是同一个配置字段的别名，同样要清掉，否则反序列化报 duplicate field
    base['resource_limits'] = {'max-connections': 5};
    final config = builder.build(
      base: base,
      options: const KernelRuntimeOptions(
        apiPort: 9091,
        apiSecret: 'secret',
        memoryBudgetBytes: 64 * 1024 * 1024,
        dnsConcurrency: 32,
      ),
    );
    expect(config.containsKey('resource_limits'), isFalse);
    final limits = config['resource-limits'] as Map;
    expect(limits.containsKey('max-connections'), isFalse);
    expect(limits['memory-bytes'], 64 * 1024 * 1024);
    expect(limits['dns-concurrency'], 32);
  });
}

KernelRuntimeOptions _options() =>
    const KernelRuntimeOptions(apiPort: 9091, apiSecret: 'secret');

Map<String, dynamic> _base() => <String, dynamic>{
  'proxies': [
    {
      'name': 'hk',
      'type': 'vless',
      'server': 'example.com',
      'port': 443,
      'uuid': 'uuid',
    },
  ],
  'proxy-groups': [
    {
      'name': 'PROXY',
      'type': 'select',
      'proxies': ['hk'],
    },
    {
      'name': 'AUTO',
      'type': 'url-test',
      'proxies': ['hk'],
    },
  ],
  'rules': ['MATCH,PROXY'],
  'rule-providers': {
    'custom': {
      'type': 'file',
      'behavior': 'domain',
      'format': 'yaml',
      'path': '/data/custom.yaml',
    },
  },
  'dns': {
    'nameserver': ['1.1.1.1'],
    'enhanced-mode': 'fake-ip',
  },
};
