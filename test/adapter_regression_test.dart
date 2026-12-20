import 'package:vpsing/data/services/kernel/clash_config_builder.dart';
import 'package:vpsing/data/services/kernel/kernel_config_models.dart';
import 'package:vpsing/data/services/kernel/singbox_to_clash.dart';
import 'package:vpsing/data/services/subscription_parser.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _source(List<Map<String, dynamic>> rules) => {
  'outbounds': [
    {
      'tag': 'proxy',
      'type': 'selector',
      'outbounds': ['n1', 'direct'],
      'default': 'direct',
    },
    {
      'tag': 'n1',
      'type': 'trojan',
      'server': 'a.example',
      'server_port': 443,
      'password': 'p',
      'tls': {'enabled': true, 'server_name': 'front.example'},
    },
    {'tag': 'direct', 'type': 'direct'},
  ],
  'route': {'rules': rules, 'final': 'proxy'},
};

void main() {
  group('sing-box 转换', () {
    test('逻辑规则与未映射条件不会退化成 MATCH', () {
      final result = const SingBoxToClash().convert(
        _source([
          {
            'type': 'logical',
            'mode': 'and',
            'rules': [
              {'domain': 'a.com'},
            ],
            'outbound': 'direct',
          },
          {
            'domain_suffix': ['b.com'],
            'port_range': ['1000:2000'],
            'outbound': 'direct',
          },
          {
            'domain': ['c.com'],
            'invert': true,
            'outbound': 'direct',
          },
          {
            'domain': ['ok.com'],
            'outbound': 'direct',
          },
        ]),
      );

      final rules = (result.config['rules'] as List).cast<String>();
      expect(rules, ['DOMAIN,ok.com,DIRECT', 'MATCH,proxy']);
      expect(result.unsupported, hasLength(3));
    });

    test('策略组里的 direct 成员与 default 映射为 DIRECT', () {
      final result = const SingBoxToClash().convert(_source(const []));
      final group = (result.config['proxy-groups'] as List).first as Map;

      expect(group['proxies'], ['DIRECT', 'n1']);
    });

  });

  group('传输与混淆映射', () {
    test('ws 的 Host 头为列表时取首个字符串，不写 null', () {
      final result = const SingBoxToClash().convert({
        'outbounds': [
          {
            'tag': 'n',
            'type': 'vless',
            'server': 'a.example',
            'server_port': 443,
            'uuid': 'u',
            'transport': {
              'type': 'ws',
              'path': '/p',
              'headers': {
                'Host': ['h.example'],
              },
            },
          },
        ],
        'route': {'final': 'n'},
      });
      final proxy = (result.config['proxies'] as List).single as Map;

      expect((proxy['ws-opts'] as Map)['headers'], {'Host': 'h.example'});
    });

    test('hysteria2 分享链接的 salamander 混淆被保留到运行配置', () {
      final nodes = SubscriptionParser.parse(
        'hysteria2://pw@h.example:443?obfs=salamander&obfs-password=op#N',
      )!;
      final result = const SingBoxToClash().convert({
        'outbounds': [
          {'tag': 'proxy', 'type': 'selector', 'outbounds': ['N']},
          ...nodes,
        ],
        'route': {'final': 'proxy'},
      });
      final proxy = (result.config['proxies'] as List).single as Map;

      expect(proxy['obfs'], 'salamander');
      expect(proxy['obfs-password'], 'op');
    });
  });

  group('订阅解析', () {
    test('SIP002 shadowsocks 链接带 /? 也能解析', () {
      // method:password = aes-256-gcm:pass
      const userInfo = 'YWVzLTI1Ni1nY206cGFzcw';
      final nodes = SubscriptionParser.parse(
        'ss://$userInfo@host.example:8388/?plugin=obfs-local#Node',
      )!;

      expect(nodes, hasLength(1));
      expect(nodes.single['server'], 'host.example');
      expect(nodes.single['server_port'], 8388);
    });

    test('IPv6 服务器地址去掉方括号', () {
      const userInfo = 'YWVzLTI1Ni1nY206cGFzcw';
      final nodes = SubscriptionParser.parse(
        'ss://$userInfo@[2001:db8::1]:8388#V6',
      )!;

      expect(nodes.single['server'], '2001:db8::1');
    });
  });

  group('配置构建', () {
    const options = KernelRuntimeOptions(
      apiPort: 9090,
      apiSecret: 's',
      fakeIpEnabled: false,
    );

    Map<String, dynamic> base(List<String> rules) => {
      'proxies': [
        {'name': 'n1', 'type': 'ss', 'server': 'a', 'port': 1},
      ],
      'proxy-groups': [
        {
          'name': 'Sel',
          'type': 'Select',
          'proxies': ['n1'],
        },
      ],
      'dns': {'enhanced-mode': 'fake-ip', 'fake-ip-range': '198.18.0.0/16'},
      'rules': rules,
    };

    test('关闭 fake-ip 时清除订阅里的 fake-ip 设置', () {
      final config = const ClashConfigBuilder().build(
        base: base(['MATCH,Sel']),
        options: options,
      );
      final dns = config['dns'] as Map;

      expect(dns.containsKey('enhanced-mode'), isFalse);
      expect(dns.containsKey('fake-ip-range'), isFalse);
    });

    test('Select 大小写不一致不会额外生成 PROXY 组', () {
      final config = const ClashConfigBuilder().build(
        base: base(['MATCH,Sel']),
        options: options,
      );
      final names = (config['proxy-groups'] as List).map((g) => g['name']);

      expect(names, ['Sel']);
    });

    test('带 url 的规则集缓存路径落到应用目录', () {
      final source = base(['MATCH,Sel']);
      source['rule-providers'] = {
        'rel': {
          'type': 'http',
          'behavior': 'domain',
          'url': 'https://x.example/a.yaml',
          'path': './ruleset/a.yaml',
        },
        'abs': {
          'type': 'http',
          'behavior': 'domain',
          'url': 'https://x.example/b.yaml',
          'path': '/data/b.yaml',
        },
      };
      final config = const ClashConfigBuilder().build(
        base: source,
        options: options,
        providerCacheDir: '/data/cache',
      );
      final providers = config['rule-providers'] as Map;

      final path = (providers['rel'] as Map)['path'];
      expect(path, matches(r'^/data/cache/source-[a-f0-9]{64}\.rules$'));
      final relative = (source['rule-providers'] as Map)['rel'] as Map;
      relative['url'] = 'https://x.example/changed.yaml';
      final changed = const ClashConfigBuilder().build(
        base: source, options: options, providerCacheDir: '/data/cache',
      );
      expect(changed['rule-providers']['rel']['path'], isNot(path));
      expect((providers['abs'] as Map)['path'], '/data/b.yaml');
    });

    test('小写 match 被识别，不重复追加兜底规则', () {
      final config = const ClashConfigBuilder().build(
        base: base(['match,Sel']),
        options: options,
      );

      expect(config['rules'], ['match,Sel']);
    });
  });
}
