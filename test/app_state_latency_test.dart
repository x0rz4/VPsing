import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:vpsing/core/kernel/kernel_models.dart';
import 'package:vpsing/core/kernel/kernel_service.dart';
import 'package:vpsing/data/models/profile_models.dart';
import 'package:vpsing/data/services/app_settings.dart';
import 'package:vpsing/data/services/ip_service.dart';
import 'package:vpsing/data/services/kernel/vpcore_api.dart';
import 'package:vpsing/data/storage/memory_key_value_store.dart';
import 'package:vpsing/models/app_models.dart';
import 'package:vpsing/providers/app_state.dart';

import 'support/fake_kernel_service.dart';

void main() {
  late MemoryKeyValueStore storage;
  late _TestKernelService service;
  late AppState state;
  late List<({String host, int port})> probes;
  late _FakeIpService ipService;
  late StreamController<ProxyState> proxyStates;
  late StreamController<ClientClashMode> clashModes;

  setUp(() async {
    storage = MemoryKeyValueStore();
    AppSettings.setStorageForTesting(storage);
    AppSettings().autoUpdateSubscriptions = false;
    service = _TestKernelService();
    proxyStates = StreamController<ProxyState>.broadcast();
    service.proxyStates = proxyStates.stream;
    clashModes = StreamController<ClientClashMode>.broadcast();
    service.clashModes = clashModes.stream;
    probes = [];
    ipService = _FakeIpService();
    state = AppState(
      service: service,
      ipService: ipService,
      tcpLatencyProbe: (host, port) async {
        probes.add((host: host, port: port));
        return 42;
      },
    );
    await state.initialize();
  });

  tearDown(() async {
    state.dispose();
    await proxyStates.close();
    await clashModes.close();
    await service.dataPlane.close();
    AppSettings.setStorageForTesting(null);
  });

  test('kernel latency requires active VPN and never falls back to TCP', () async {
    expect(AppSettings().latencyTestMethod, LatencyTestMethod.proxy);
    await state.testNode('node-a');
    expect(state.nodes.first.latency, isNull);
    expect(state.takeFeedback(), contains('连接 VPN'));
    expect(service.outboundTests, isEmpty);
    await state.testAllNodes();
    expect(service.batchTestCount, 0);

    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(Duration.zero);
    await state.testNode('node-a');
    expect(state.nodes.first.latency, 73);
    AppSettings().latencyTestMethod = LatencyTestMethod.smart;
    expect(AppSettings().latencyTestMethod, LatencyTestMethod.proxy);
    await state.testAllNodes();
    expect(state.nodes.first.latency, 48);
    expect(probes, isEmpty);
    expect(service.batchTestCount, 1);
    expect(service.groupTestCount, 0);
    expect(service.outboundTests, ['node-a']);

    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(Duration.zero);
    expect(state.nodes.first.latency, isNull);
    expect(state.selectedNodeId, 'node-a');
    await state.testNode('node-b');
    expect(service.outboundTests, ['node-a', 'node-b']);
    expect(state.nodes.last.latency, 73);
    expect(state.selectedNodeId, 'node-a');
    await state.testAllNodes();
    expect(service.batchTestCount, 2);
    expect(state.nodes.first.latency, 48);
    expect(probes, isEmpty);

    proxyStates.add(ProxyState.stopped);
    await Future<void>.delayed(Duration.zero);
    await state.testNode('node-a');
    expect(probes, isEmpty);
    expect(service.outboundTests, ['node-a', 'node-b']);
    expect(state.nodes.first.latency, isNull);
    expect(state.takeFeedback(), contains('连接 VPN'));
    await Future<void>.delayed(const Duration(milliseconds: 1300));
  });

  test('single-node direct test uses one physical TCP probe', () async {
    AppSettings().latencyTestMethod = LatencyTestMethod.direct;

    await state.testNode('node-a');

    expect(probes, [(host: 'node-a.example', port: 443)]);
    expect(service.outboundTests, isEmpty);
    expect(state.nodes.firstWhere((node) => node.id == 'node-a').latency, 42);
    expect(state.nodes.firstWhere((node) => node.id == 'node-b').latency, null);
  });

  test('single-node TCP test only marks the target node as testing', () async {
    final gate = Completer<int?>();
    final gated = AppState(
      service: service,
      ipService: _FakeIpService(),
      tcpLatencyProbe: (host, port) => gate.future,
    );
    await gated.initialize();
    AppSettings().latencyTestMethod = LatencyTestMethod.direct;

    final running = gated.testNode('node-a');
    await Future<void>.delayed(Duration.zero);

    expect(gated.isTestingAll, isFalse);
    expect(gated.nodes.firstWhere((node) => node.id == 'node-a').testing, true);
    expect(
      gated.nodes.firstWhere((node) => node.id == 'node-b').testing,
      false,
    );

    gate.complete(30);
    await running;
    gated.dispose();
  });

  test('Static 分组刷新按名称保留配置中的协议和传输方式', () async {
    final groups = StreamController<List<ClientGroup>>.broadcast();
    service.groups = groups.stream;
    service.configured = const ConfiguredNodeGroup(
      tag: 'proxy',
      selected: 'A',
      nodes: [
        ConfiguredNode(tag: 'A', type: 'vless', transport: 'TCP'),
        ConfiguredNode(tag: 'B', type: 'hysteria2', transport: 'UDP'),
      ],
    );
    final app = AppState(service: service, ipService: ipService);
    addTearDown(groups.close);
    addTearDown(app.dispose);
    await app.initialize();
    expect(app.nodes.first.protocol, 'VLESS');
    expect(app.nodes.first.transport, 'TCP');
    groups.add(const [
      ClientGroup(
        tag: 'proxy',
        type: 'select',
        selectable: true,
        selected: 'B',
        items: [
          ClientGroupItem(tag: 'B', type: 'Static', urlTestDelay: 0),
          ClientGroupItem(tag: 'unknown', type: 'Static', urlTestDelay: 0),
        ],
      ),
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(app.nodes.first.protocol, 'Hysteria2');
    expect(app.nodes.first.transport, 'UDP');
    expect(app.nodes.last.protocol, isEmpty);
    expect(app.nodes.last.transport, isEmpty);
  });

  test('TCP latency survives kernel group events while connected', () async {
    final groups = StreamController<List<ClientGroup>>.broadcast();
    service.groups = groups.stream;
    final connected = AppState(
      service: service,
      ipService: _FakeIpService(),
      tcpLatencyProbe: (host, port) async => 42,
    );
    await connected.initialize();
    AppSettings().latencyTestMethod = LatencyTestMethod.direct;
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(Duration.zero);

    await connected.testNode('node-a');
    // 内核推送的是经代理链路测出的延迟，不能覆盖 TCP 直连结果。
    groups.add([
      ClientGroup(
        tag: 'proxy',
        type: 'select',
        selectable: true,
        selected: 'node-a',
        items: [
          ClientGroupItem(
            tag: 'node-a',
            type: 'vless',
            urlTestDelay: 900,
          ),
          ClientGroupItem(
            tag: 'node-b',
            type: 'shadowsocks',
            urlTestDelay: 800,
          ),
        ],
      ),
    ]);
    await Future<void>.delayed(Duration.zero);

    final byId = {for (final node in connected.nodes) node.id: node};
    expect(byId['node-a']!.latency, 42);
    expect(byId['node-b']!.latency, isNull);
    connected.dispose();
    await groups.close();
    await Future<void>.delayed(const Duration(milliseconds: 1300));
  });

  test('refreshing a changed endpoint clears its TCP result', () async {
    state.setLatencyTestMethod(LatencyTestMethod.direct);
    await state.testAllNodes();
    service.configured = const ConfiguredNodeGroup(
      tag: 'proxy', selected: 'node-a',
      nodes: [
        ConfiguredNode(tag: 'node-a', type: 'vless', server: 'new.example', serverPort: 443),
        ConfiguredNode(tag: 'node-b', type: 'shadowsocks', server: 'node-b.example', serverPort: 8443),
      ],
    );
    expect(await state.refreshSubscription('1'), isTrue);
    expect(state.nodes.first.latency, isNull);
    expect(state.nodes.last.latency, 42);
  });

  test('late offline response cannot overwrite a connected kernel test', () async {
    final offline = Completer<Map<String, int>>();
    service.batchResponse = offline.future;
    final previous = state.testAllNodes();
    proxyStates.add(ProxyState.starting);
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(Duration.zero);
    await state.testNode('node-a');
    offline.complete({'node-a': 999});
    await previous;
    expect(state.nodes.first.latency, 73);
    expect(state.isTestingAny, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 1300));
  });

  test('single-node kernel test is blocked while VPN is starting or disconnected', () async {
    proxyStates.add(ProxyState.starting);
    await Future<void>.delayed(Duration.zero);
    await state.testNode('node-a');
    expect(probes, isEmpty);
    expect(service.outboundTests, isEmpty);
    expect(state.takeFeedback(), contains('状态切换'));

    proxyStates.add(ProxyState.stopped);
    await Future<void>.delayed(Duration.zero);
    await state.testNode('node-a');
    expect(service.outboundTests, isEmpty);
    expect(state.takeFeedback(), contains('连接 VPN'));
  });

  test('single-node proxy test uses the selected core outbound', () async {
    AppSettings().latencyTestMethod = LatencyTestMethod.proxy;
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(Duration.zero);

    await state.testNode('node-a');

    expect(probes, isEmpty);
    expect(service.outboundTests, ['node-a']);
    expect(service.groupTestCount, 0);
    expect(state.nodes.firstWhere((node) => node.id == 'node-a').latency, 73);
    expect(state.nodes.firstWhere((node) => node.id == 'node-b').latency, null);
    await Future<void>.delayed(const Duration(milliseconds: 1300));
  });

  test('group response completes the run and stale history cannot replace it', () async {
    final groups = StreamController<List<ClientGroup>>.broadcast();
    service.groups = groups.stream;
    final app = AppState(service: service, ipService: _FakeIpService());
    await app.initialize();
    app.setLatencyTestMethod(LatencyTestMethod.proxy);
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(Duration.zero);
    final gate = Completer<Map<String, int>>();
    service.batchResponse = gate.future;
    final run = app.testAllNodes();
    const snapshot = [ClientGroup(
      tag: 'proxy', type: 'select', selectable: true, selected: 'node-b',
      items: [
        ClientGroupItem(tag: 'node-a', type: 'vless', urlTestDelay: 900),
        ClientGroupItem(tag: 'node-b', type: 'ss', urlTestDelay: 800),
      ],
    )];
    groups.add(snapshot);
    await Future<void>.delayed(Duration.zero);
    expect(app.isTestingAll, isTrue);
    expect(app.nodes.every((n) => n.testing), isTrue);
    expect(app.selectedNode?.id, 'node-b');
    gate.complete({'node-a': 48, 'node-b': 0});
    await run;
    groups.add(snapshot);
    await Future<void>.delayed(Duration.zero);
    expect(service.batchTestCount, 1);
    expect(app.isTestingAny, isFalse);
    expect(app.nodes.first.latency, 48);
    expect(app.nodes.last.latency, isNull);
    expect(app.nodes.last.testFailed, isTrue);
    app.setLatencyTestMethod(LatencyTestMethod.direct);
    expect(app.nodes.first.latency, isNull);
    expect(app.nodes.last.testFailed, isFalse);
    app.dispose();
    await groups.close();
    await Future<void>.delayed(const Duration(milliseconds: 1300));
  });

  test('TCP workers publish completed probes and isolate probe errors', () async {
    final slow = Completer<int?>();
    final app = AppState(
      service: service,
      ipService: _FakeIpService(),
      tcpLatencyProbe: (host, _) => host == 'node-a.example'
          ? slow.future
          : Future<int?>.error(StateError('DNS failed')),
    );
    await app.initialize();
    app.setLatencyTestMethod(LatencyTestMethod.direct);
    final run = app.testAllNodes();
    await Future<void>.delayed(Duration.zero);
    expect(app.nodes.first.testing, isTrue);
    expect(app.nodes.last.testing, isFalse);
    expect(app.nodes.last.testFailed, isTrue);
    app.setLatencyTestMethod(LatencyTestMethod.proxy);
    slow.complete(173);
    await run;
    app.setLatencyTestMethod(LatencyTestMethod.direct);
    expect(app.nodes.first.latency, isNull);
    expect(app.isTestingAny, isFalse);
    app.dispose();
  });

  test('Auto follows kernel selection without spinning or leaving Auto', () async {
    final groups = StreamController<List<ClientGroup>>.broadcast();
    service.groups = groups.stream;
    void publish(String current) {
      const members = [
        ClientGroupItem(tag: 'node-a', type: 'Static', urlTestDelay: 60),
        ClientGroupItem(tag: 'node-b', type: 'Static', urlTestDelay: 55),
      ];
      groups.add([
        const ClientGroup(
          tag: 'proxy', type: 'select', selectable: true, selected: 'auto',
          items: [
            ClientGroupItem(tag: 'auto', type: 'URLTest', urlTestDelay: 55),
            ...members,
          ],
        ),
        ClientGroup(
          tag: 'auto', type: 'url-test', selectable: false, selected: current,
          items: members,
        ),
      ]);
    }

    service.configured = const ConfiguredNodeGroup(
      tag: 'proxy',
      selected: 'auto',
      autoGroups: {'auto'},
      nodes: [
        ConfiguredNode(tag: 'auto', type: 'url-test'),
        ConfiguredNode(tag: 'node-a', type: 'vless'),
        ConfiguredNode(tag: 'node-b', type: 'vless'),
      ],
    );
    final app = AppState(service: service, ipService: _FakeIpService());
    await app.initialize();
    final gate = Completer<Map<String, int>>();
    service.groupResponse = gate.future;
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(service.selections, isEmpty, reason: '启动事件不应再次覆盖内核预选');
    expect(service.groupTestCount, 0);
    publish('node-a');
    await Future<void>.delayed(Duration.zero);
    expect(app.selectedNode?.name, 'auto（node-a）');
    final pending = app.testAllNodes();
    expect(service.groupTestCount, 1);
    expect(service.lastTestedGroup, 'auto');
    expect(app.nodes.first.testing, isFalse);
    expect(app.nodes.last.testing, isTrue);
    gate.complete({'node-a': 60, 'node-b': 55});
    await pending;
    var refreshed = 0;
    app.addListener(() => refreshed++);
    publish('node-b');
    await Future<void>.delayed(Duration.zero);
    expect(app.selectedNodeId, 'auto');
    expect(app.nodes.first.name, 'auto（node-b）');
    expect(refreshed, 1);
    publish('node-b');
    await Future<void>.delayed(Duration.zero);
    expect(refreshed, 1, reason: '相同的自动出口不重复通知');
    expect(app.nodes.last.latency, 55);
    publish('node-a');
    await Future<void>.delayed(Duration.zero);
    expect(app.selectedNode?.name, 'auto（node-a）');
    expect(service.selections, isNot(contains((group: 'proxy', node: 'node-b'))));
    await groups.close();
    app.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 1300));
  });

  test('all-node test still respects the proxy test setting', () async {
    AppSettings().latencyTestMethod = LatencyTestMethod.proxy;

    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(Duration.zero);
    await state.testAllNodes();

    expect(probes, isEmpty);
    expect(service.batchTestCount, 1);
    expect(state.isConnected, isTrue);
    expect(state.nodes.last.testFailed, isTrue);
  });

  test('all-node test uses group probe for nested policy groups', () async {
    service.configured = const ConfiguredNodeGroup(
      tag: 'proxy',
      selected: 'auto',
      autoGroups: {'auto'},
      nodes: [
        ConfiguredNode(tag: 'auto', type: 'url-test'),
        ConfiguredNode(
          tag: 'node-a',
          type: 'vless',
          server: 'node-a.example',
          serverPort: 443,
        ),
      ],
    );
    final app = AppState(service: service, ipService: _FakeIpService());
    await app.initialize();
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(Duration.zero);

    await app.testAllNodes();

    expect(service.batchTests, isEmpty);
    expect(service.groupTestCount, greaterThanOrEqualTo(1));
    app.dispose();
  });

  test('all-node test falls back to group probe when core lacks batch API', () async {
    service.batchError = const VpCoreApiException(404, 'not found');
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(Duration.zero);

    await state.testAllNodes();

    expect(service.batchTestCount, 1);
    expect(service.groupTestCount, 1);
    expect(state.nodes.first.latency, 48);
  });

  test(
    'failed latest IP refresh clears loading while stale requests stay isolated',
    () async {
      final stale = ipService.enqueue();
      final latest = ipService.enqueue();

      final staleRequest = state.refreshIpInfo();
      final latestRequest = state.refreshIpInfo();
      stale.complete((ip: '192.0.2.1', region: 'test'));
      await staleRequest;
      expect(state.ipInfo, isNull);
      expect(state.ipLoading, isTrue);

      latest.completeError(StateError('network failure'));
      await latestRequest;
      expect(state.ipLoading, isFalse);
      expect(state.ipRefreshing, isFalse);
    },
  );

  test('a missing native bridge stops reconnects and reports only a safe code', () async {
    AppSettings().autoReconnect = true;
    service.startFailure = PlatformException(
      code: 'VPCORE_JNI_MISMATCH',
      message: 'private JNI error details',
    );
    await state.toggleConnection();

    expect(AppSettings().connectionRequested, isFalse);
    expect(state.lastError, contains('内核接口不匹配'));
    final report = await state.buildDiagnosticReport();
    expect(report, contains('Last error: VPCORE_JNI_MISMATCH'));
    expect(report, isNot(contains('private JNI error details')));
  });

  test('诊断报告带上内核版本、构建提交、构建配置与架构', () async {
    service.buildInfo = const KernelBuildInfo(
      version: '1.7.11',
      commit: '6546b753b39d',
      build: 'release',
    );
    final report = await state.buildDiagnosticReport();
    expect(report, contains('Kernel version: 1.7.11'));
    expect(report, contains('Kernel commit: 6546b753b39d'));
    expect(report, contains('Kernel build: release'));
    // 非 Android 测试环境取不到 ABI，但字段必须在，不能整行消失
    expect(report, contains('Architecture: '));
  });

  test('内核构建信息取不到时诊断报告仍给出 unknown 而不是空值', () async {
    service.buildInfo = null;
    final report = await state.buildDiagnosticReport();
    expect(report, contains('Kernel version: fake'));
    expect(report, contains('Kernel commit: unknown'));
    expect(report, contains('Kernel build: unknown'));
  });

  test('后台异常断线仍触发自动重连', () async {
    AppSettings().autoReconnect = true;
    await state.toggleConnection();
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(Duration.zero);
    state.setAppForeground(false);
    proxyStates.add(ProxyState.unknown);
    await Future<void>.delayed(Duration.zero);
    expect(state.reconnectPending, isTrue);
  });

  test('connection timer restarts after reconnecting', () async {
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(Duration.zero);
    proxyStates.add(ProxyState.stopped);
    await Future<void>.delayed(Duration.zero);
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(const Duration(milliseconds: 1300));

    expect(state.connectedFor.inSeconds, greaterThanOrEqualTo(1));
  });

  test('preferred mode is pushed to the core after connect', () async {
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(const Duration(milliseconds: 400));

    expect(service.modeSets, [(mode: ProxyMode.rule.name, connected: true)]);
    expect(state.mode, ProxyMode.rule);
    await Future<void>.delayed(const Duration(milliseconds: 1300));
  });

  test(
    'stale kernel mode during connect does not override preference',
    () async {
      proxyStates.add(ProxyState.started);
      await Future<void>.delayed(Duration.zero);
      // cache.db 恢复的旧模式先于推送完成到达，不能把 UI 拉回全局。
      clashModes.add(
        ClientClashMode(
          modes: ['Rule', 'global', 'direct'],
          currentMode: 'global',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));

      expect(state.mode, ProxyMode.rule);
      expect(service.modeSets, [(mode: ProxyMode.rule.name, connected: true)]);

      // 推送窗口过后，内核事件恢复正常生效。
      clashModes.add(
        ClientClashMode(
          modes: ['Rule', 'global', 'direct'],
          currentMode: 'global',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(state.mode, ProxyMode.global);
      await Future<void>.delayed(const Duration(milliseconds: 1300));
    },
  );

  test('connect passes preselected group/node to the kernel', () async {
    await state.toggleConnection();
    expect(service.startPreselections, isNotEmpty);
    final fired = service.startPreselections.last;
    expect(fired.group, 'proxy');
    expect(fired.node, 'node-a');
    await Future<void>.delayed(const Duration(milliseconds: 1300));
  });

  test('data plane failure is reported and cleared on recovery', () async {
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(state.isConnected, isTrue);

    service.dataPlane.add(
      const KernelDataPlaneStatus(
        tunRunning: false,
        tunError: 'TUN 数据面异常退出: fd closed',
        tunFailures: 1,
        dnsRunning: true,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(state.phase, ConnectionPhase.recovering);
    expect(state.isConnected, isFalse);
    expect(state.lastError, contains('隧道数据面异常'));
    expect(state.takeFeedback(), contains('TUN 数据面异常退出'));

    service.dataPlane.add(
      const KernelDataPlaneStatus(tunRunning: true, dnsRunning: true),
    );
    await Future<void>.delayed(Duration.zero);
    final report = await state.buildDiagnosticReport();
    expect(state.isConnected, isTrue);
    expect(report, contains('Data plane: tun=up'));
    expect(report, isNot(contains('Data plane error')));
    // 恢复后不能还挂在旧错误上
    expect(state.lastError, isNull);
    expect(state.takeFeedback(), isNull);
    await Future<void>.delayed(const Duration(milliseconds: 1300));
  });

  test('service init failure still lists stored subscriptions', () async {
    final failing = _TestKernelService()
      ..failInitialize = true
      ..proxyStates = const Stream.empty();
    final appState = AppState(
      service: failing,
      ipService: _FakeIpService(),
      tcpLatencyProbe: (host, port) async => null,
    );
    await appState.initialize();

    expect(appState.isInitialized, isTrue);
    expect(appState.subscriptions, hasLength(1));
    expect(appState.nodes, hasLength(2));
    expect(appState.takeFeedback(), contains('内核初始化失败'));
    appState.dispose();
  });

  test('日志批量合并，且不触发 AppState 监听者重建', () async {
    var notifications = 0;
    state.addListener(() => notifications++);
    final seen = <int>[];
    void record(List<ClientLog> logs) => seen.add(logs.length);
    state.logListenable.addListener(() => record(state.logListenable.value));

    // 等初始化期间的 IP 检测收尾，之后只统计日志引起的变化。
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final before = notifications;
    for (var i = 0; i < 30; i++) {
      service.logController.add([
        ClientLog(level: 4, message: 'connect #$i'),
      ]);
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
    // 30 条一次批处理，只推送一次；首页等其他监听者完全没被打扰。
    expect(seen, hasLength(1));
    expect(seen.single, 30);
    expect(notifications - before, 0);
    expect(state.logs, hasLength(30));
  });

  test('在线时长走独立通知源，不再每秒唤醒整个 AppState', () async {
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(Duration.zero);
    var notifications = 0;
    var clockTicks = 0;
    state.addListener(() => notifications++);
    // 连接后的模式推送与出口 IP 检测会各通知一次，等它们收尾再取基线。
    await Future<void>.delayed(const Duration(milliseconds: 1600));
    state.connectedForListenable.addListener(() => clockTicks++);
    final baseline = notifications;
    await Future<void>.delayed(const Duration(milliseconds: 2300));
    expect(clockTicks, greaterThanOrEqualTo(2));
    // 每秒一次只通知时钟监听者，AppState 的监听者不会跟着刷新。
    expect(notifications, baseline);
    expect(state.connectedFor.inSeconds, greaterThanOrEqualTo(2));
    proxyStates.add(ProxyState.stopped);
    await Future<void>.delayed(Duration.zero);
  });

  test('后台暂停时钟刷新，回前台立即补齐', () async {
    proxyStates.add(ProxyState.started);
    await Future<void>.delayed(Duration.zero);
    var ticks = 0;
    state.connectedForListenable.addListener(() => ticks++);
    state.setAppForeground(false);
    expect(service.foregroundChanges, [false]);
    final paused = ticks;
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(ticks, paused);
    state.setAppForeground(true);
    expect(service.foregroundChanges, [false, true]);
    expect(ticks, greaterThan(paused));
    proxyStates.add(ProxyState.stopped);
    await Future<void>.delayed(Duration.zero);
  });

  test('日志页开关走服务侧详细订阅', () {
    state.setLogDetail(true);
    expect(service.logDetail, isTrue);
    state.setLogDetail(false);
    expect(service.logDetail, isFalse);
  });
}


class _TestKernelService extends FakeKernelService {
  _TestKernelService()
    : profile = Profile(
        id: 1,
        order: 1,
        name: 'Test',
        outboundsCount: 2,
        typed: TypedProfile(
          type: ProfileType.local,
          path: 'unused',
          lastUpdated: DateTime.now().millisecondsSinceEpoch,
        ),
      );

  final Profile profile;
  Object? startFailure;

  final List<({String? group, String? node})> startPreselections = [];

  @override
  Future<void> startVpn({String? preselectedGroup, String? preselectedNode}) async {
    startPreselections.add((group: preselectedGroup, node: preselectedNode));
    final failure = startFailure;
    if (failure != null) throw failure;
  }

  int groupTestCount = 0;
  String? lastTestedGroup;
  Future<Map<String, int>>? groupResponse;
  Object? batchError;
  int get batchTestCount => batchTests.length;
  ConfiguredNodeGroup? configured;
  final selections = <({String group, String node})>[];

  @override
  Future<void> selectOutbound({required String groupTag, required String nodeTag}) async {
    selections.add((group: groupTag, node: nodeTag));
  }
  final List<String> outboundTests = [];
  final List<({String mode, bool connected})> modeSets = [];
  bool failInitialize = false;
  late Stream<ProxyState> proxyStates;
  Stream<ClientClashMode> clashModes = const Stream.empty();

  @override
  Stream<ProxyState> get proxyStateStream => proxyStates;

  Stream<List<ClientGroup>> groups = const Stream.empty();

  @override
  Stream<List<ClientGroup>> get groupStream => groups;

  @override
  Stream<ClientClashMode> get clashModeStream => clashModes;

  final logController = StreamController<List<ClientLog>>.broadcast();

  @override
  Stream<List<ClientLog>> get logStream => logController.stream;

  final dataPlane = StreamController<KernelDataPlaneStatus>.broadcast();

  @override
  Stream<KernelDataPlaneStatus> get dataPlaneStream => dataPlane.stream;

  @override
  List<Profile> get profiles => [profile];

  @override
  Profile? get selectedProfile => profile;

  @override
  String get preferredMode => ProxyMode.rule.name;

  @override
  Future<void> initialize() async {
    if (failInitialize) throw StateError('init failed');
  }

  @override
  Future<void> setMode(String mode, {required bool connected}) async {
    modeSets.add((mode: mode, connected: connected));
  }

  @override
  Future<ConfiguredNodeGroup?> configuredNodeGroup(Profile profile) async {
    return configured ?? const ConfiguredNodeGroup(
      tag: 'proxy',
      selected: 'node-a',
      nodes: [
        ConfiguredNode(
          tag: 'node-a',
          type: 'vless',
          server: 'node-a.example',
          serverPort: 443,
        ),
        ConfiguredNode(
          tag: 'node-b',
          type: 'shadowsocks',
          server: 'node-b.example',
          serverPort: 8443,
        ),
      ],
    );
  }

  @override
  Future<Map<String, int>> testGroup(String groupTag) async {
    groupTestCount++;
    lastTestedGroup = groupTag;
    final response = groupResponse;
    if (response != null) return response;
    return {'node-a': 48, 'node-b': 0};
  }

  @override
  Future<Map<String, int>> testOutbounds(List<String> outboundTags) async {
    batchTests.add(List<String>.of(outboundTags));
    final error = batchError;
    if (error != null) throw error;
    final response = batchResponse;
    if (response != null) return response;
    return {'node-a': 48, 'node-b': 0};
  }

  @override
  Future<int> testOutbound(String outboundTag) async {
    outboundTests.add(outboundTag);
    return 73;
  }
}

class _FakeIpService extends IpService {
  final List<Completer<({String ip, String region})?>> _requests = [];

  Completer<({String ip, String region})?> enqueue() {
    final completer = Completer<({String ip, String region})?>();
    _requests.add(completer);
    return completer;
  }

  @override
  Future<({String ip, String region})?> fetch({int? proxyPort}) =>
      _requests.isEmpty ? Future.value(null) : _requests.removeAt(0).future;
}
