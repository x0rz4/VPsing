import 'package:vpsing/data/services/kernel/singbox_to_clash.dart';
import 'package:vpsing/data/services/subscription_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('解析 Juicity、XHTTP、HTTPUpgrade 与 ShadowTLS 分享链接', () {
    final nodes = SubscriptionParser.parse(
      'juicity://12345678-1234-1234-1234-123456789abc:p%3Aword@example.com:443?sni=cover.example&congestion_control=bbr#juicity\n'
      'vless://12345678-1234-1234-1234-123456789abc@example.com:443?type=xhttp&path=%2Fx&mode=stream-up&host=cover.example#xhttp\n'
      'trojan://pass@example.com:443?type=httpupgrade&path=%2Fup&host=cover.example#upgrade\n'
      'ss://aes-128-gcm:pass@example.com:443?plugin=shadow-tls%3Bhost%3Dcover.example%3Bpassword%3Douter%3Bversion%3D3#shadow',
    );
    final config = const SingBoxToClash().convert({'outbounds': nodes});
    final proxies = (config.config['proxies'] as List).cast<Map>();
    expect(proxies, hasLength(4));
    expect(proxies[0]['password'], 'p:word');
    expect(proxies[0]['sni'], 'cover.example');
    expect(proxies[0]['congestion-controller'], 'bbr');
    expect(proxies[1]['xhttp-opts'], {
      'path': '/x',
      'mode': 'stream-up',
      'host': 'cover.example',
    });
    expect(proxies[2]['network'], 'httpupgrade');
    expect((proxies[2]['ws-opts'] as Map)['path'], '/up');
    expect(proxies[3]['plugin-opts'], {
      'host': 'cover.example',
      'password': 'outer',
      'version': 3,
    });
  });

  test('转换 ShadowTLS detour 与 OpenVPN TCP，拒绝 OpenVPN UDP', () {
    final config = const SingBoxToClash().convert({
      'outbounds': [
        {
          'type': 'shadowtls',
          'tag': 'outer',
          'server': 'outer.example',
          'server_port': 444,
          'version': 3,
          'password': 'outer-pass',
          'tls': {'server_name': 'cover.example'},
        },
        {
          'type': 'shadowsocks',
          'tag': 'inner',
          'server': '127.0.0.1',
          'server_port': 443,
          'method': 'aes-128-gcm',
          'password': 'inner-pass',
          'detour': 'outer',
        },
        {
          'type': 'openvpn',
          'tag': 'vpn-tcp',
          'server': 'vpn.example',
          'server_port': 443,
          'ca': 'certificate',
        },
        {
          'type': 'openvpn',
          'tag': 'vpn-udp',
          'server': 'vpn.example',
          'server_port': 1194,
          'proto': 'udp',
          'ca': 'certificate',
        },
      ],
    });
    final proxies = (config.config['proxies'] as List).cast<Map>();
    expect(proxies, hasLength(2));
    expect(proxies[0]['server'], 'outer.example');
    expect(proxies[0]['port'], 444);
    expect(proxies[0]['plugin'], 'shadow-tls');
    expect(proxies[1]['proto'], 'tcp');
    expect(proxies[1]['udp'], isFalse);
    expect(config.unsupported.single, contains('vpn-udp'));
  });

  test('转换节点、策略组、规则与 DNS', () {
    final result = const SingBoxToClash().convert(
      _sampleConfig(),
      ruleSetPaths: const {
        'geoip-cn': '/data/rule_sets/geoip-cn.srs',
        'geosite-cn': '/data/rule_sets/geosite-cn.srs',
      },
    );

    final proxies = (result.config['proxies'] as List).cast<Map>();
    expect(proxies, hasLength(2));

    final vless = proxies.firstWhere((item) => item['name'] == 'hk');
    expect(vless['type'], 'vless');
    expect(vless['udp'], isTrue);
    expect(vless['tls'], isTrue);
    expect(vless['servername'], 'example.com');
    expect(vless['client-fingerprint'], 'chrome');
    expect(vless['network'], 'ws');
    expect(vless['ws-opts'], {
      'path': '/ws',
      'headers': {'Host': 'example.com'},
    });
    expect(vless['reality-opts'], {'public-key': 'pk', 'short-id': 'sid'});

    final ss = proxies.firstWhere((item) => item['name'] == 'ss1');
    expect(ss['type'], 'ss');
    expect(ss['cipher'], 'aes-256-gcm');

    final groups = (result.config['proxy-groups'] as List).cast<Map>();
    final select = groups.firstWhere((item) => item['name'] == 'proxy');
    expect(select['type'], 'select');
    // sing-box 的 default 必须排到第一个成员，Clash 才能保持选中项。
    expect(select['proxies'], ['hk', 'auto']);

    final auto = groups.firstWhere((item) => item['name'] == 'auto');
    expect(auto['type'], 'url-test');
    expect(auto['interval'], 180);

    final rules = (result.config['rules'] as List).cast<String>();
    expect(rules, contains('AND,((NETWORK,UDP),(DST-PORT,443)),REJECT'));
    expect(rules, contains('RULE-SET,geoip-cn,DIRECT'));
    expect(rules, contains('RULE-SET,geosite-cn,DIRECT'));
    expect(
      rules.where((rule) => rule.startsWith('IP-CIDR,10.0.0.0/8')),
      hasLength(1),
    );
    expect(rules.last, 'MATCH,proxy');
    expect(rules.any((rule) => rule.contains('clash_mode')), isFalse);

    final providers = (result.config['rule-providers'] as Map)
        .cast<String, dynamic>();
    final geoip = providers['geoip-cn'] as Map;
    expect(geoip['type'], 'file');
    expect(geoip['behavior'], 'ipcidr');
    expect(geoip['format'], 'srs');
    expect(geoip['path'], '/data/rule_sets/geoip-cn.srs');

    final dns = (result.config['dns'] as Map).cast<String, dynamic>();
    expect(dns['nameserver'], contains('https://dns.example.com/dns-query'));
    expect(dns['enhanced-mode'], 'fake-ip');
    expect(dns['fake-ip-range'], '198.18.0.0/15');
    expect(dns['ipv6'], isTrue);
    expect((dns['nameserver-policy'] as Map)['+.cn'], '223.5.5.5');
  });

  test('未定义的 rule_set 与复合规则进入 unsupported', () {
    final result = const SingBoxToClash().convert({
      'outbounds': [
        {'tag': 'node', 'type': 'trojan', 'server': 'a', 'server_port': 443},
        {'tag': 'direct', 'type': 'direct'},
      ],
      'route': {
        'rules': [
          {
            'rule_set': ['missing'],
            'outbound': 'direct',
          },
          {
            'domain': ['a.com'],
            'ip_cidr': ['10.0.0.0/8'],
            'outbound': 'direct',
          },
        ],
      },
    });

    expect(result.config['rules'], isEmpty);
    expect(result.unsupported, contains('规则引用了未定义的 rule_set：missing'));
    expect(result.unsupported.any((item) => item.startsWith('复合规则')), isTrue);
  });

  test('未知出站类型被跳过并记录', () {
    final result = const SingBoxToClash().convert({
      'outbounds': [
        {'tag': 'wg', 'type': 'wireguard', 'server': 'a', 'server_port': 51820},
        {'tag': 'direct', 'type': 'direct'},
      ],
    });

    expect(result.config['proxies'], isEmpty);
    expect(
      result.unsupported.any((item) => item.contains('wireguard')),
      isTrue,
    );
  });
}

Map<String, dynamic> _sampleConfig() => <String, dynamic>{
  'log': {'level': 'info'},
  'dns': {
    'servers': [
      {'tag': 'system', 'type': 'local'},
      {'tag': 'remote', 'type': 'fakeip', 'inet4_range': '198.18.0.0/15'},
      {
        'tag': 'doh',
        'type': 'https',
        'server': 'dns.example.com',
        'path': '/dns-query',
      },
      {'tag': 'plain', 'type': 'udp', 'server': '223.5.5.5'},
    ],
    'rules': [
      {
        'domain_suffix': ['.cn'],
        'server': 'plain',
      },
    ],
    'strategy': 'prefer_ipv6',
  },
  'route': {
    'rules': [
      {'action': 'sniff', 'timeout': '300ms'},
      {'action': 'hijack-dns', 'protocol': 'dns'},
      {
        'action': 'reject',
        'protocol': ['quic'],
      },
      {'ip_is_private': true, 'outbound': 'direct'},
      {'clash_mode': 'global', 'outbound': 'proxy'},
      {
        'rule_set': ['geoip-cn', 'geosite-cn'],
        'outbound': 'direct',
      },
    ],
    'final': 'proxy',
    'rule_set': [
      {
        'tag': 'geoip-cn',
        'type': 'remote',
        'format': 'binary',
        'url': 'https://example.com/geoip-cn.srs',
      },
      {
        'tag': 'geosite-cn',
        'type': 'remote',
        'format': 'binary',
        'url': 'https://example.com/geosite-cn.srs',
      },
    ],
  },
  'outbounds': [
    {
      'tag': 'proxy',
      'type': 'selector',
      'outbounds': ['auto', 'hk'],
      'default': 'hk',
    },
    {
      'tag': 'auto',
      'type': 'urltest',
      'outbounds': ['hk'],
      'url': 'https://www.gstatic.com/generate_204',
      'interval': '3m',
      'tolerance': 50,
    },
    {
      'tag': 'hk',
      'type': 'vless',
      'server': 'example.com',
      'server_port': 443,
      'uuid': 'uuid',
      'flow': 'xtls-rprx-vision',
      'packet_encoding': 'xudp',
      'tls': {
        'enabled': true,
        'server_name': 'example.com',
        'insecure': false,
        'utls': {'enabled': true, 'fingerprint': 'chrome'},
        'reality': {'enabled': true, 'public_key': 'pk', 'short_id': 'sid'},
      },
      'transport': {
        'type': 'ws',
        'path': '/ws',
        'headers': {'Host': 'example.com'},
      },
    },
    {
      'tag': 'ss1',
      'type': 'shadowsocks',
      'server': '1.2.3.4',
      'server_port': 8388,
      'method': 'aes-256-gcm',
      'password': 'pass',
    },
    {'tag': 'direct', 'type': 'direct'},
  ],
};
