import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:vpsing/core/kernel/kernel_models.dart';
import 'package:vpsing/data/models/profile_models.dart';
import 'package:vpsing/data/services/advanced_network_settings.dart';
import 'package:vpsing/data/services/app_settings.dart';
import 'package:vpsing/data/services/kernel/vp_core_kernel_service.dart';
import 'package:vpsing/data/services/kernel/vpcore_api.dart';
import 'package:vpsing/data/services/per_app_proxy_service.dart';
import 'package:vpsing/data/services/platform_settings_service.dart';
import 'package:vpsing/data/storage/memory_key_value_store.dart';
import 'package:vpsing/data/storage/profile_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_vpcore_api.dart';
import 'support/fake_vpn_controller.dart';

void main() {
  test('归一化 vp_core 组类型', () {
    expect(normalizeVpCoreGroupType('Selector'), 'select');
    expect(normalizeVpCoreGroupType('URLTest'), 'url-test');
    expect(normalizeVpCoreGroupType('LoadBalance'), 'load-balance');
    expect(normalizeVpCoreGroupType('Fallback'), 'fallback');
  });

  late Directory temp;
  late ProfileStore profiles;
  late FakeVpnController controller;
  late FakeVpcoreApi api;
  late List<FakeVpcoreApi> apis;
  late VpCoreKernelService service;
  late int nextPort;
  int? lastApiPort;
  String? lastSecret;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('vpsing_vpcore_service_');
    AppSettings.setStorageForTesting(MemoryKeyValueStore());
    profiles = ProfileStore(
      storage: MemoryKeyValueStore(),
      documentsDirectory: () async => temp,
    );
    controller = FakeVpnController();
    api = FakeVpcoreApi();
    apis = [];
    nextPort = 19000;
    lastApiPort = null;
    lastSecret = null;
    service = VpCoreKernelService(
      controller: controller,
      profiles: profiles,
      platformSettings: PlatformSettingsService(storage: MemoryKeyValueStore()),
      perAppProxy: PerAppProxyService(storage: MemoryKeyValueStore()),
      settings: AppSettings(),
      apiFactory: (port, secret) {
        lastApiPort = port;
        lastSecret = secret;
        final created = apis.isEmpty ? api : FakeVpcoreApi();
        apis.add(created);
        return created;
      },
      allocatePort: () async => nextPort++,
    );
    await service.initialize();
  });

  tearDown(() async {
    await service.dispose();
    await controller.dispose();
    if (await temp.exists()) await temp.delete(recursive: true);
    AppSettings.setStorageForTesting(null);
  });

  test('节点传输按服务器连接方式解析，区分 UDP 转发开关', () async {
    final source = File('${temp.path}/nodes.yaml');
    await source.writeAsString('''
proxies:
  - {name: A, type: vless, server: a.example, port: 443, uuid: uuid, network: ws, udp: true}
  - {name: B, type: hysteria2, server: b.example, port: 443, password: pass}
  - {name: C, type: ss, server: c.example, port: 443, password: pass, cipher: aes-256-gcm, udp: true}
proxy-groups:
  - {name: Main, type: select, proxies: [A, B, C, DIRECT]}
rules: ["MATCH,Main"]
''');
    final profile = await service.importFile(file: source, name: 'Nodes');
    final group = await service.configuredNodeGroup(profile);
    expect(group!.nodes.map((node) => node.transport), [
      'TCP', 'UDP', 'TCP/UDP', '',
    ]);
  });

  test('连接时启动内核，断开后停止；内核测速只在 VPN 连接期间可用', () async {
    final source = File('${temp.path}/offline.yaml');
    await source.writeAsString('''
port: 7891
mixed-port: 7890
tun: {enable: true}
dns: {enable: true, listen: '0.0.0.0:53'}
proxies:
  - {name: '🇭🇰 A/B', type: trojan, server: a.example, port: 443, password: pass, dialer-proxy: Hop}
  - {name: Hop, type: trojan, server: h.example, port: 443, password: pass}
  - {name: C, type: trojan, server: c.example, port: 443, password: pass}
proxy-groups:
  - {name: Main, type: select, proxies: ['🇭🇰 A/B', C]}
rules: ["MATCH,Main"]
''');
    await service.importFile(file: source, name: 'Offline');
    await expectLater(
      service.testOutbound('🇭🇰 A/B'),
      throwsA(isA<StateError>().having((error) => error.message, 'message', contains('连接 VPN'))),
    );
    expect(api.tested, isEmpty);
    expect(service.vpnState, ProxyState.stopped);
    expect(controller.starts, isEmpty);
    expect(service.localProxyPort, isNull);
    await service.startVpn();
    final options = controller.starts.single;
    final runtime = jsonDecode(await File(options.configPath).readAsString()) as Map;
    expect(runtime['port'], isNull);
    expect(runtime['dns']['listen'], isNull);
    expect(runtime['allow-lan'], false);
    expect(service.localProxyPort, options.mixedPort);
    expect(await service.testOutbound('🇭🇰 A/B'), 42);
    expect(api.tested, ['🇭🇰 A/B']);
    expect(await service.testGroup('Main'), {'Node A': 42});
    expect(await service.testOutbounds(['🇭🇰 A/B', 'C']), {'🇭🇰 A/B': 42, 'C': 42});
    expect(api.batchTests, [
      ['🇭🇰 A/B', 'C'],
    ]);
    expect(api.batchUrls, [AppSettings().testUrl]);
    await service.stopVpn();
    expect(service.localProxyPort, isNull);
    expect(api.closed, isTrue);
    await expectLater(service.testGroup('Main'), throwsStateError);
    await service.startVpn();
    expect(controller.starts, hasLength(2));
    expect(apis, hasLength(2));
    expect(apis.first.closed, isTrue);
  });

  test('VPN 内核启动失败不留下可用控制器，重试重新启动', () async {
    await _importLink(service, temp);
    controller.startError = StateError('permission denied');
    await expectLater(service.startVpn(), throwsStateError);
    expect(service.localProxyPort, isNull);
    await expectLater(service.testOutbound('Node A'), throwsStateError);
    expect(controller.resident, isNull);
    controller.startError = null;
    await service.startVpn();
    expect(controller.starts, hasLength(2));
    expect(service.localProxyPort, isNotNull);
    await service.stopVpn();
    expect(controller.resident, isNull);
  });

  test('离线内核测速会提示连接 VPN 且不会自动启动内核', () async {
    await _importLink(service, temp);
    await expectLater(service.testOutbound('Node A'), throwsStateError);
    expect(controller.starts, isEmpty);
    expect(controller.resident, isNull);
  });

  test('可视化 DNS 保存后写入运行配置并热重载，切回订阅保留 Hosts', () async {
    await _importLink(service, temp);
    await service.startVpn();
    const settings = AdvancedNetworkSettings(
      dnsMode: DnsOverrideMode.manual,
      dnsTransport: DnsTransport.udp,
      dnsServer: 'udp://1.1.1.1:53',
      extraNameservers: ['tls://dns.example:853','https://dns.example/dns-query'],
      dnsHosts: {'local.test':['192.0.2.3']},
      fakeIpFilter: ['+.example.org'],
      dnsUpstreamOverrides: {
        'default-nameserver':['223.5.5.5'],
        'fallback':['9.9.9.9'],
        'nameserver-policy':{'+.test':['tcp://192.0.2.5']},
        'fallback-filter':{'domain':['+.example.org'],'geoip':false},
      },
    );
    await service.updateAdvancedNetworkSettings(settings);
    await service.reloadService();
    final file = File(controller.starts.single.configPath);
    final config = jsonDecode(await file.readAsString());
    expect(config['dns']['nameserver'],[settings.dnsServer,...settings.extraNameservers]);
    expect(config['dns']['fake-ip-filter'],contains('+.example.org'));
    settings.dnsUpstreamOverrides.forEach((k,v) => expect(config['dns'][k],v));
    await service.updateAdvancedNetworkSettings(settings.copyWith(
      dnsMode: DnsOverrideMode.subscription, dnsFakeIpEnabled:false));
    await service.reloadService();
    final inherited = jsonDecode(await file.readAsString());
    expect(inherited['hosts'],settings.dnsHosts);
    expect(inherited['dns']['nameserver-policy'],isNull);
    expect(inherited['dns']['fake-ip-filter'],isNull);
    expect(api.reloads,hasLength(2));
    expect(controller.stopCount,0);
  });

  test('已连接时改测速链接走内核热重载，不重建 VPN', () async {
    await _importLink(service, temp);
    await service.startVpn();
    AppSettings().testUrl = 'https://probe.example/new';
    await service.reloadService();
    // 只改了运行配置（测速链接），TUN/Builder 参数没动：走 PUT /configs 热重载
    expect(controller.starts, hasLength(1));
    expect(controller.stopCount, 0);
    expect(api.reloads, hasLength(1));
    expect(service.localProxyPort, isNotNull);
    final runtime = jsonDecode(
      await File(controller.starts.single.configPath).readAsString(),
    );
    expect(runtime['proxy-groups'][0]['url'], AppSettings().testUrl);
  });

  test('MTU 与分应用代理变化必须重建 VPN 而不是热重载', () async {
    await _importLink(service, temp);
    await service.startVpn();
    await service.updateAdvancedNetworkSettings(
      AppSettings().advancedNetworkSettings.copyWith(tunEnabled: true, tunMtu: 1300),
    );
    await service.reloadService();
    // MTU 是 VpnService.Builder 的入参，内核热重载改不了 → 必须停内核重建
    expect(controller.starts, hasLength(2));
    expect(controller.starts.last.mtu, 1300);
    expect(controller.stopCount, 1);
    expect(api.reloads, isEmpty);
  });

  test('内核报告需要重启时必须落回重建 VPN', () async {
    await _importLink(service, temp);
    await service.startVpn();
    api.restartFieldsOnReload = ['mixed-port'];
    AppSettings().testUrl = 'https://probe.example/new';
    await service.reloadService();
    // 热重载试过但内核说"这个字段要重启才生效"，不能假装成功
    expect(api.reloads, hasLength(1));
    expect(controller.starts, hasLength(2));
    expect(controller.stopCount, 1);
  });

  test('热重载失败保留旧配置与 VPN', () async {
    await _importLink(service, temp);
    await service.startVpn();
    final file = File(controller.starts.single.configPath);
    final before = await file.readAsBytes();
    api.reloadError = StateError('failed');
    AppSettings().testUrl = 'https://probe.example/new';
    await expectLater(service.reloadService(), throwsA(isA<KernelConfigException>()));
    expect(await file.readAsBytes(), before);
    expect(controller.stopCount, 0);
    expect(controller.starts, hasLength(1));
    expect(service.initializationWarnings, contains(contains('热重载失败')));
  });

  test('热重载超时后只接受本次请求版本，保留连接', () async {
    await _importLink(service, temp);
    await service.startVpn();
    api.reloadError = TimeoutException('lost response');
    api.configsExtra = {'runtime_revision': 1};
    await expectLater(service.reloadService(), throwsA(isA<KernelConfigException>()));
    api.beforeReload = (path) async {
      final data = jsonDecode(await File(path).readAsString());
      api.configsExtra = {'runtime_revision': data['runtime_revision']};
    };
    await service.reloadService();
    expect(controller.stopCount, 0);
    expect(controller.starts, hasLength(1));
    expect(service.initializationWarnings, isEmpty);
  });

  test('热重载成功后旧告警清空，成功本身不写进告警列表', () async {
    await _importLink(service, temp);
    await service.startVpn();
    api.restartFieldsOnReload = ['mixed-port'];
    AppSettings().testUrl = 'https://probe.example/restart';
    await service.reloadService();
    // 上一次没能热重载：告警留在列表里，等这次成功来作废
    expect(service.initializationWarnings, contains(contains('需要重启内核')));

    api.restartFieldsOnReload = const [];
    AppSettings().testUrl = 'https://probe.example/hot';
    await service.reloadService();
    // 热重载换成新配置后旧告警作废；成功反馈不是告警，不能写进这个列表
    expect(service.initializationWarnings, isEmpty);
    // 回到重建路径后重新绑定了控制器，这次真正走了热重载
    expect(apis, hasLength(2));
    expect(apis.last.reloads, hasLength(1));
  });

  test('Flutter 重建后找回已连接的 VPN 和同一控制器', () async {
    await _importLink(service, temp);
    await service.startVpn();
    final restored = VpCoreKernelService(
      controller: controller,
      profiles: profiles,
      platformSettings: PlatformSettingsService(storage: MemoryKeyValueStore()),
      perAppProxy: PerAppProxyService(storage: MemoryKeyValueStore()),
      apiFactory: (port, secret) {
        expect(port, controller.resident!.apiPort);
        expect(secret, lastSecret);
        return FakeVpcoreApi();
      },
    );
    try {
      await restored.initialize();
      expect(restored.vpnState, ProxyState.started);
      expect(restored.localProxyPort, controller.resident!.mixedPort);
      expect(await restored.testOutbound('Node A'), 42);
      expect(controller.starts, hasLength(1));
    } finally {
      await restored.dispose();
    }
  });

  test('汇总已鉴权的内核维护快照并刷新缓存', () async {
    expect(await service.maintenanceSnapshot(), isNull);
    await expectLater(service.flushDnsCache(), throwsStateError);
    final source = File('${temp.path}/maintenance.txt');
    await source.writeAsString('vless://uuid@example.com:443#Node');
    await service.importFile(file: source, name: 'Maintenance');
    final profile = service.selectedProfile!;
    await service.selectProfile(profile.id);
    await service.startVpn();

    final snapshot = (await service.maintenanceSnapshot())!;
    expect(snapshot.memoryBytes, 1024);
    expect(snapshot.rules.single['type'], 'MATCH');
    expect(snapshot.providers, isEmpty);
    expect(snapshot.connections, isEmpty);
    expect(snapshot.uploadBytes, 0);
    expect(snapshot.downloadBytes, 0);
    await service.flushDnsCache();
    await service.flushFakeIpCache();
    expect(
      api.maintenanceCalls,
      containsAll(['memory', 'rules', 'dns', 'fakeip']),
    );
  });

  test('导入分享链接后启动、选节点、测速、切模式与重载', () async {
    final source = File('${temp.path}/sub.txt');
    await source.writeAsString(
      'vless://uuid@example.com:443?security=reality&sni=example.com'
      '&pbk=public&sid=sid&fp=chrome&type=tcp'
      '&flow=xtls-rprx-vision#Node%20A\n',
    );

    final profile = await service.importFile(file: source, name: 'Test');
    expect(profile.typed.format, ProfileFormat.links);
    expect(profile.outboundsCount, 1);
    expect(service.selectedProfile?.id, profile.id);

    final groups = <List<ClientGroup>>[];
    final sub = service.groupStream.listen(groups.add);

    await service.startVpn();

    expect(controller.starts, hasLength(1));
    final launch = controller.starts.single;
    expect(launch.apiPort, lastApiPort);
    expect(launch.apiSecret, lastSecret);
    expect(launch.apiSecret, isNotEmpty);
    expect(launch.perAppMode, 'disabled');
    expect(File(launch.configPath).existsSync(), isTrue);

    final runtime = jsonDecode(await File(launch.configPath).readAsString());
    expect(runtime['external-controller'], '127.0.0.1:${launch.apiPort}');
    expect(runtime['tun']['auto-route'], isFalse);
    expect((runtime['proxies'] as List).single['name'], 'Node A');
    expect(runtime['mode'], 'rule');
    expect(api.modes, isEmpty);

    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(groups, isNotEmpty);
    expect(groups.last.first.tag, 'proxy');
    expect(groups.last.first.type, 'select');
    expect(groups.last.first.selectable, isTrue);
    expect(groups.last.first.selected, 'Node A');

    await service.selectOutbound(groupTag: 'proxy', nodeTag: 'Node A');
    expect(api.selected, ['proxy/Node A']);

    expect(await service.testOutbound('Node A'), 42);
    await service.testGroup('proxy');
    expect(api.groupsTested, ['proxy']);

    await service.setMode('global', connected: true);
    expect(api.modes.last, 'global');

    await service.reloadService();
    // 这里只改了运行配置（测速链接/模式），TUN 参数没变 → 热重载，不重建 VPN。
    expect(apis, hasLength(1));
    expect(controller.starts, hasLength(1));
    expect(controller.stopCount, 0);
    expect(api.reloads, hasLength(1));
    expect(api.selected, ['proxy/Node A']);

    expect(await service.kernelVersion(), '1.7.4');

    await service.stopVpn();
    expect(controller.stopCount, 1);
    expect(api.closed, isTrue);
    expect(controller.resident, isNull);

    await sub.cancel();
  });

  test('高级 DNS 过滤写入运行配置，关闭 TUN 覆写后清除宿主排除路由', () async {
    await _importLink(service, temp);
    const filter = {
      'domain': ['+.example.org'],
      'ipcidr': ['192.0.2.1', '2001:db8::/32'],
      'geoip': false,
      'geoip-code': 'CN',
      'geosite': ['cn'],
    };
    const settings = AdvancedNetworkSettings(
      dnsMode: DnsOverrideMode.vpsing,
      dnsUpstreamOverrides: {
        'fallback': ['9.9.9.9'],
        'fallback-filter': filter,
      },
      tunEnabled: true,
      tunAddresses: ['fd00::1/64', '172.19.0.1/30'],
      tunRouteExclusions: ['192.168.0.0/16'],
    );
    await service.updateAdvancedNetworkSettings(settings);
    await service.startVpn();
    final launch = controller.starts.single;
    final runtime = jsonDecode(await File(launch.configPath).readAsString());
    expect(runtime['dns']['fallback-filter'], filter);
    expect(runtime['dns']['fallback'], ['9.9.9.9']);
    expect(runtime['tun']['address'], 'fd00::1');
    expect(InternetAddress(runtime['tun']['netmask']), InternetAddress('ffff:ffff:ffff:ffff::'));
    expect(launch.addresses, settings.tunAddresses);
    expect(launch.excludedRoutes, settings.tunRouteExclusions);

    await service.updateAdvancedNetworkSettings(settings.copyWith(tunEnabled: false));
    await service.reloadService();
    expect(controller.starts.last.excludedRoutes, isEmpty);
    expect(AppSettings().advancedNetworkSettings.tunRouteExclusions, settings.tunRouteExclusions);
  });

  test('配置校验失败不启动 VpnService', () async {
    await _importLink(service, temp);
    controller.validateResult = 'bad config';

    await expectLater(
      service.startVpn(),
      throwsA(isA<KernelConfigException>()),
    );
    expect(controller.starts, isEmpty);
  });

  test('reload restores selected outbound after group polling', () async {
    final source = File('${temp.path}/reload.txt');
    await source.writeAsString('vless://uuid@example.com:443#Node');
    await service.importFile(file: source, name: 'Reload');
    await service.startVpn();
    await service.selectOutbound(groupTag: 'proxy', nodeTag: 'Node');

    await service.reloadService();

    expect(apis.last.selected, ['proxy/Node']);
    expect(apis.last.proxies['proxy']['now'], 'Node');
  });

  test('预选节点写进运行配置，启动后回读实况保持一致', () async {
    final source = File('${temp.path}/preselect.yaml');
    await source.writeAsString('''
proxies:
  - {name: Node A, type: trojan, server: a.example, port: 443, password: pass}
  - {name: Node B, type: trojan, server: b.example, port: 443, password: pass}
proxy-groups:
  - {name: PROXY, type: select, proxies: [Node A, Node B]}
rules: ["MATCH,PROXY"]
''');
    await service.importFile(file: source, name: 'Preselect');
    api.proxies['PROXY'] = {
      'type': 'Selector', 'all': ['Node A', 'Node B'], 'now': 'Node B',
    };
    await service.startVpn(preselectedGroup: 'PROXY', preselectedNode: 'Node B');

    final runtime = jsonDecode(
      await File(controller.starts.single.configPath).readAsString(),
    ) as Map;
    final group = (runtime['proxy-groups'] as List).cast<Map>().single;
    expect(group['default'], 'Node B');
    // 启动后不再补一次 select：运行配置已经指定了预选节点
    expect(api.selected, isEmpty);
    expect(api.proxies['PROXY']['now'], 'Node B');
  });

  test('仅在预选成员仍存在且实际选中项不同的情况下补选一次', () async {
    final source = File('${temp.path}/mismatch.yaml');
    await source.writeAsString('''
proxies:
  - {name: Node A, type: trojan, server: a.example, port: 443, password: pass}
  - {name: Node B, type: trojan, server: b.example, port: 443, password: pass}
proxy-groups:
  - {name: PROXY, type: select, proxies: [Node A, Node B]}
rules: ["MATCH,PROXY"]
''');
    await service.importFile(file: source, name: 'Mismatch');
    api.proxies['PROXY'] = {
      'type': 'Selector', 'all': ['Node A', 'Node B'], 'now': 'Node A',
    };
    await service.startVpn(preselectedGroup: 'PROXY', preselectedNode: 'Node B');
    expect(api.selected, ['PROXY/Node B']);
  });

  test('订阅已无预选节点时回读内核实况而不是停在旧选择', () async {
    final source = File('${temp.path}/gone.yaml');
    await source.writeAsString('''
proxies:
  - {name: Node A, type: trojan, server: a.example, port: 443, password: pass}
proxy-groups:
  - {name: PROXY, type: select, proxies: [Node A]}
rules: ["MATCH,PROXY"]
''');
    await service.importFile(file: source, name: 'Gone');
    api.proxies['PROXY'] = {
      'type': 'Selector', 'all': ['Node A'], 'now': 'Node A',
    };
    await service.startVpn(preselectedGroup: 'PROXY', preselectedNode: 'Gone');
    expect(api.selected, isEmpty);
    final runtime = jsonDecode(
      await File(controller.starts.single.configPath).readAsString(),
    ) as Map;
    final group = (runtime['proxy-groups'] as List).cast<Map>().single;
    expect(group.containsKey('default'), isFalse);
  });

  test('按需健康状态：一次读取内核/TUN/DNS/出口节点/最近转发', () async {
    expect(await service.healthStatus(), isNull, reason: '未连接时无健康状态');
    await _importLink(service, temp);
    await service.startVpn();
    api.configsExtra = {
      'tun': {'running': true, 'failures': 0},
      'dns': {'running': true},
      'mode': 'rule',
      'exit_outbound': 'Node A',
      'active_connections': 3,
      'last_forward_ms': 1700000000000,
      'idle_seconds': 0,
      'restart_required_fields': <String>[],
    };
    final health = (await service.healthStatus())!;
    expect(health.kernelRunning, isTrue);
    expect(health.tunRunning, isTrue);
    expect(health.dnsRunning, isTrue);
    expect(health.exitOutbound, 'Node A');
    expect(health.activeConnections, 3);
    expect(health.idleSeconds, 0);
    expect(health.healthy, isTrue);

    api.configsExtra = {
      'tun': {'running': true},
      'tun_dns': true,
      'dns': {'running': false},
    };
    final hijacked = (await service.healthStatus())!;
    expect(hijacked.dnsRunning, isTrue);
    expect(hijacked.tunDnsRunning, isTrue);
    expect(hijacked.standaloneDnsRunning, isFalse);

    // 数据面挂了：健康状态必须立刻反映，而不是继续报健康
    api.configsExtra = {
      'tun': {'running': false, 'failures': 2, 'error': 'TUN 数据面异常退出'},
      'dns': {'running': true},
    };
    final broken = (await service.healthStatus())!;
    expect(broken.healthy, isFalse);
    expect(broken.tunRunning, isFalse);
    expect(broken.tunFailures, 2);
    expect(broken.tunError, contains('异常退出'));
  });

  test('健康检查不依赖外部测试网址，也不发起额外探测', () async {
    await _importLink(service, temp);
    await service.startVpn();
    api.configsExtra = {
      'tun': {'running': true},
      'dns': {'running': true},
    };
    final before = api.maintenanceCalls.length;
    final health = (await service.healthStatus())!;
    // 只读一次 /configs，不去测任何网址、不动维护接口
    expect(health.exitOutbound, isNull);
    expect(api.maintenanceCalls.length, before);
    expect(api.tested, isEmpty);
    expect(api.groupsTested, isEmpty);
    expect(api.batchTests, isEmpty);
  });

  test('内核构建信息解析 version|commit|build', () {
    final full = KernelBuildInfo.parse('1.7.11|abc|release|0022|digest|123abc')!;
    expect(full.patchLevel, '0022');
    expect(full.patchFingerprint, 'digest');
    expect(full.appCommit, '123abc');
    final parsed = KernelBuildInfo.parse('1.7.11|6546b753b39d|release');
    expect(parsed!.version, '1.7.11');
    expect(parsed.commit, '6546b753b39d');
    expect(parsed.build, 'release');
    expect(KernelBuildInfo.parse('1.7.11'), isNull);
    expect(KernelBuildInfo.parse(''), isNull);
    expect(KernelBuildInfo.parse(null), isNull);
    // 空字段回退 unknown，不能显示成空串
    final partial = KernelBuildInfo.parse('1.7.11||');
    expect(partial!.commit, 'unknown');
    expect(partial.build, 'unknown');
  });

  test('DNS 缓存与独立缓存开关写进运行配置', () async {
    await _importLink(service, temp);
    await service.startVpn();
    const defaults = AdvancedNetworkSettings();
    await service.updateAdvancedNetworkSettings(
      defaults.copyWith(dnsCacheEnabled: false),
    );
    await service.reloadService();
    final runtime = jsonDecode(
      await File(controller.starts.single.configPath).readAsString(),
    );
    expect(runtime['dns']['cache-enabled'], isFalse);
    expect(runtime['dns']['disable-cache'], isTrue);

    await service.updateAdvancedNetworkSettings(
      defaults.copyWith(dnsCacheEnabled: true, dnsIndependentCache: false),
    );
    await service.reloadService();
    final runtime2 = jsonDecode(
      await File(controller.starts.single.configPath).readAsString(),
    );
    expect(runtime2['dns']['cache-enabled'], isTrue);
    expect(runtime2['dns']['independent-cache'], isFalse);
  });

  test('导入 Clash YAML 并按原配置启动', () async {
    final source = File('${temp.path}/clash.yaml');
    await source.writeAsString('''
proxies:
  - name: "Node A"
    type: vless
    server: example.com
    port: 443
    uuid: uuid
proxy-groups:
  - name: PROXY
    type: select
    proxies: ["Node A"]
rules:
  - MATCH,PROXY
''');

    final profile = await service.importFile(file: source, name: 'Clash');
    expect(profile.typed.format, ProfileFormat.clash);
    expect(profile.outboundsCount, 1);

    await service.startVpn();
    final runtime = jsonDecode(
      await File(controller.starts.single.configPath).readAsString(),
    );
    expect((runtime['proxies'] as List).single['name'], 'Node A');
    expect(runtime['rules'], ['MATCH,PROXY']);
  });

  test('旧 sing-box JSON 无 format 字段也能推断并读取节点', () async {
    final id = profiles.generateProfileId;
    final path = await profiles.profilePath(id);
    await File(path).writeAsString(
      jsonEncode({
        'outbounds': [
          {
            'tag': 'proxy',
            'type': 'selector',
            'outbounds': ['auto', 'n1'],
          },
          {
            'tag': 'auto',
            'type': 'urltest',
            'outbounds': ['n1'],
          },
          {
            'tag': 'n1',
            'type': 'shadowsocks',
            'server': '1.2.3.4',
            'server_port': 8388,
            'method': 'aes-256-gcm',
            'password': 'pass',
          },
          {'tag': 'direct', 'type': 'direct'},
        ],
        'route': {'final': 'proxy'},
      }),
    );
    final profile = Profile(
      id: id,
      order: id,
      name: 'legacy',
      outboundsCount: 1,
      typed: TypedProfile(type: ProfileType.local, path: path, lastUpdated: 0),
    );
    profiles.saveProfile(profile);

    expect(profile.typed.format, isNull);
    final tags = await service.availableOutboundTags();
    expect(tags, containsAll(['n1', 'proxy', 'auto', 'DIRECT', 'REJECT']));

    final group = await service.configuredNodeGroup(profile);
    expect(group, isNotNull);
    expect(group!.nodes.map((node) => node.tag), contains('n1'));
    expect(group.autoGroups, contains('auto'));
  });

  test('策略组与模式按低频同步，内容未变不重复推送', () async {
    await _importLink(service, temp);
    final groups = <List<ClientGroup>>[];
    final sub = service.groupStream.listen(groups.add);
    await service.startVpn();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final first = groups.length;
    expect(first, 1);

    // 1.5s 时代会在窗口内再轮询一次；现在内容未变就不推送。
    await Future<void>.delayed(const Duration(milliseconds: 1600));
    expect(groups.length, first);

    // 节点选中项变化仍然推送。
    api.proxies['Node A'] = {'type': 'Static'};
    await service.selectOutbound(groupTag: 'proxy', nodeTag: 'Node A');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(groups.length, greaterThan(first));
    await sub.cancel();
  });

  test('后台暂停策略组轮询，日志只按需订阅', () async {
    await _importLink(service, temp);
    await service.startVpn();
    final logs = <List<ClientLog>>[];
    final sub = service.logStream.listen(logs.add);

    // 未打开日志页：普通连接日志不进入缓冲，告警保留。
    api.addLog(const VpCoreLogEntry(type: 'info', payload: '[TCP] a.example:443 match MATCH'));
    api.addLog(const VpCoreLogEntry(type: 'info', payload: 'dial failed: connection refused'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(logs, hasLength(1));
    expect(logs.single.single.message, contains('refused'));
    expect(logs.single.single.level, 3);

    // 打开日志页后才逐条保留普通连接日志。
    service.setLogDetail(true);
    api.addLog(const VpCoreLogEntry(type: 'info', payload: '[UDP] b.example:53 match MATCH'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(logs, hasLength(2));
    expect(logs.last.single.level, 4);

    // 后台：策略组轮询暂停，日志页也不再产生新的 UI 写入。
    service.setAppForeground(false);
    final before = logs.length;
    api.addLog(const VpCoreLogEntry(type: 'info', payload: '后台日志'));
    await Future<void>.delayed(const Duration(milliseconds: 1700));
    expect(logs.length, before);

    service.setAppForeground(true);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    api.addLog(const VpCoreLogEntry(type: 'info', payload: '回前台日志'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(logs.length, greaterThan(before));
    await sub.cancel();
  });
}


Future<Profile> _importLink(VpCoreKernelService service, Directory temp) async {
  final source = File(
    '${temp.path}/sub-${DateTime.now().microsecondsSinceEpoch}.txt',
  );
  await source.writeAsString(
    'vless://uuid@example.com:443?security=tls&sni=example.com#Node%20A\n',
  );
  return service.importFile(file: source, name: 'Test');
}
