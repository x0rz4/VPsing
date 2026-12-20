import 'dart:async';

import 'package:vpsing/core/kernel/vpn_controller.dart';
import 'package:vpsing/data/services/kernel/vpcore_vpn_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/vpn-start');
  const options = VpnLaunchOptions(
    configPath: 'test', apiPort: 19001, apiSecret: '', mixedPort: 19002,
  );
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('native rates are emitted once per sample and reset by session', () async {
    final snapshot = <String, Object>{
      'state': 'started', 'session': 'a', 'trafficAtMs': 2000,
      'upload': '987654321', 'download': '123456789',
      'uploadRate': 12, 'downloadRate': 3456,
    };
    messenger.setMockMethodCallHandler(channel, (_) async => snapshot);
    final controller = VpCoreVpnController(channel: channel);
    final samples = <(int, int)>[];
    final sub = controller.liveTraffic.listen((s) => samples.add((s.up, s.down)));
    Future<void> poll() async {
      await controller.refreshCore();
      await Future<void>.delayed(Duration.zero);
    }

    await poll();
    await poll();
    snapshot['trafficAtMs'] = 1000;
    await poll();
    expect(samples, [(12, 3456)]);
    snapshot.addAll({'trafficAtMs': 3100, 'uploadRate': 0, 'downloadRate': 0});
    await poll();
    snapshot.addAll({'trafficAtMs': 4200, 'state': 'stopped', 'uploadRate': 3});
    await poll();
    snapshot.addAll({'trafficAtMs': 1000, 'session': 'b', 'state': 'started'});
    await poll();
    expect(samples, [(12, 3456), (0, 0), (3, 0)]);
    await sub.cancel();
    await controller.dispose();
  });

  testWidgets('only the current session can replace a lost start reply', (tester) async {
    final reply = Completer<void>();
    String? session;
    String? reported = 'previous';
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'start') {
        session = (call.arguments as Map<Object?, Object?>)['session'] as String?;
        await reply.future;
        return null;
      }
      return {'state': 'started', 'session': reported, 'coreRunning': true,
        'ruleTiming': '18ms cacheHits=3 fetches=0',
        'remoteRuleCount': 3, 'remoteGeoCount': 0,
        'apiPort': options.apiPort, 'mixedPort': options.mixedPort};
    });
    final controller = VpCoreVpnController(channel: channel);
    var completed = false;
    final start = controller.start(options).then((_) { completed = true; });
    await tester.pump(const Duration(seconds: 61));
    expect(session, isNotNull);
    expect(completed, isFalse);
    expect(controller.ruleTiming, isEmpty);
    expect(controller.remoteRuleCount, isNull);
    reported = session;
    await tester.pump(const Duration(seconds: 1));
    expect(completed, isTrue);
    expect(controller.ruleTiming, '18ms cacheHits=3 fetches=0');
    expect(controller.remoteRuleCount, 3);
    expect(controller.remoteGeoCount, 0);
    await start;
    reply.complete();
    await controller.dispose();
  });

  testWidgets('a prepared controller is not a connected VPN until TUN attaches', (tester) async {
    final reply = Completer<void>();
    String? session;
    var attached = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'start') {
        session = (call.arguments as Map<Object?, Object?>)['session'] as String?;
        await reply.future;
        return null;
      }
      return {
        'state': attached ? 'started' : 'starting',
        'session': session,
        'coreRunning': attached,
        'startupStage': attached ? '' : '挂接 TUN',
        'apiPort': options.apiPort,
        'mixedPort': options.mixedPort,
      };
    });
    final controller = VpCoreVpnController(channel: channel);
    var completed = false;
    final start = controller.start(options).then((_) { completed = true; });
    await tester.pump(const Duration(seconds: 1));
    expect(controller.state, VpnControllerState.starting);
    expect(await controller.refreshCore(), isNull);
    expect(completed, isFalse);
    attached = true;
    reply.complete();
    await tester.pump();
    await start;
    expect(controller.state, VpnControllerState.started);
    await controller.dispose();
  });

  testWidgets('stop cancels a pending permission request and ignores its late reply', (tester) async {
    final reply = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'start') await reply.future;
      if (call.method == 'getState') return {'state': 'stopped'};
      return null;
    });
    final controller = VpCoreVpnController(channel: channel);
    final cancelled = expectLater(controller.start(options), throwsA(
      isA<PlatformException>().having((e) => e.code, 'code', 'VPN_START_CANCELLED'),
    ));
    await controller.stop();
    await cancelled;
    reply.complete();
    await tester.pump();
    expect(controller.state, VpnControllerState.stopped);
    await controller.dispose();
  });

  testWidgets('missing start and state confirmation triggers cleanup', (tester) async {
    final reply = Completer<void>();
    var stops = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'start') await reply.future;
      if (call.method == 'stop') stops++;
      if (call.method == 'getState') return {'state': 'stopped'};
      return null;
    });
    final controller = VpCoreVpnController(channel: channel,
        pollInterval: const Duration(minutes: 3));
    final timeout = expectLater(controller.start(options), throwsA(isA<TimeoutException>()));
    await tester.pump(const Duration(seconds: 155));
    await timeout;
    expect(stops, 1);
    reply.complete();
    await controller.dispose();
  });

  testWidgets('a timed out state read releases the next poll', (tester) async {
    final stuck = Completer<void>();
    var count = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (++count == 1) await stuck.future;
      return {'state': 'stopped'};
    });
    final controller = VpCoreVpnController(channel: channel,
        pollInterval: const Duration(minutes: 1));
    final timeout = expectLater(controller.refreshCore(), throwsA(isA<TimeoutException>()));
    await tester.pump(const Duration(seconds: 5));
    await timeout;
    await controller.refreshCore();
    expect(count, 2);
    stuck.complete();
    await controller.dispose();
  });

  test('connected state polls slowly and stops when disconnected', () async {
    var reads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getState') reads++;
      return {'state': 'started', 'session': 'a', 'coreRunning': true,
        'apiPort': options.apiPort, 'mixedPort': options.mixedPort};
    });
    final controller = VpCoreVpnController(channel: channel,
        pollInterval: const Duration(milliseconds: 30),
        connectedInterval: const Duration(milliseconds: 200));
    // 构造后先按已知状态排程：未连接不轮询。
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(reads, 0);

    await controller.refreshCore();
    final connected = reads;
    // 已连接：只有 200ms 兜底轮询，不再是 300ms 高频。
    await Future<void>.delayed(const Duration(milliseconds: 420));
    final connectedReads = reads - connected;
    expect(connectedReads, inInclusiveRange(1, 3));

    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getState') reads++;
      return {'state': 'stopped'};
    });
    await controller.refreshCore();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final idle = reads;
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(reads, idle, reason: '断开后不再空转轮询');
    await controller.dispose();
  });

  testWidgets('starting keeps the fast poll until the tunnel is confirmed', (tester) async {
    var reads = 0;
    final reply = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'start') {
        await reply.future;
        return null;
      }
      if (call.method == 'getState') reads++;
      return {
        'state': 'starting', 'session': (call.arguments as Map?)?['session'],
        'coreRunning': false, 'startupStage': '挂接 TUN',
      };
    });
    final controller = VpCoreVpnController(channel: channel,
        pollInterval: const Duration(milliseconds: 50),
        connectedInterval: const Duration(seconds: 10));
    unawaited(controller.start(options).catchError((Object _) {}));
    await tester.pump(const Duration(milliseconds: 500));
    // 连接中保持高频轮询，用来尽快拿到启动阶段。
    expect(reads, greaterThanOrEqualTo(5));
    reply.complete();
    await tester.pump(const Duration(seconds: 1));
    await controller.dispose();
    await tester.pump();
  });

  test('native state push drives the state without polling', () async {
    var reads = 0;
    var pushes = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getState') reads++;
      if (call.method == 'startStatePush' || call.method == 'stopStatePush') {
        pushes++;
        return true;
      }
      return {'state': 'stopped'};
    });
    final controller = VpCoreVpnController(channel: channel,
        pollInterval: const Duration(hours: 1));
    final states = <VpnControllerState>[];
    final sub = controller.stateStream.listen(states.add);
    await Future<void>.delayed(Duration.zero);
    expect(pushes, 1);

    // Android 把原生快照推给界面；一次推送就翻转状态，不依赖轮询。
    const codec = StandardMethodCodec();
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(MethodCall('statePush', {
        'state': 'started', 'session': 's1', 'coreRunning': true,
        'apiPort': options.apiPort, 'mixedPort': options.mixedPort,
        'trafficAtMs': 4321, 'uploadRate': 7, 'downloadRate': 8,
      })),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(controller.state, VpnControllerState.started);
    expect(states, [VpnControllerState.started]);
    expect(reads, 0);
    expect(controller.tunnelElapsed, isNull);

    // 推送的流量样本也只产生一次。
    final samples = <(int, int)>[];
    final traffic = controller.liveTraffic.listen(
        (s) => samples.add((s.up, s.down)));
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(MethodCall('statePush', {
        'state': 'started', 'session': 's1', 'coreRunning': true,
        'apiPort': options.apiPort, 'mixedPort': options.mixedPort,
        'trafficAtMs': 5321, 'uploadRate': 70, 'downloadRate': 80,
      })),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(samples, [(70, 80)]);
    await traffic.cancel();
    await sub.cancel();
    await controller.dispose();
  });

  Future<void> push(Map<String, Object> state) async {
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall('statePush', state)),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
  }

  test('background keeps terminal events and suppresses traffic', () async {
    final modes = <bool>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'startStatePush') {
        modes.add((call.arguments as Map)['traffic'] as bool);
        return true;
      }
      if (call.method == 'getState') return {'state': 'error'};
      return null;
    });
    final c = VpCoreVpnController(channel: channel);
    final states = <VpnControllerState>[];
    final sub = c.stateStream.listen(states.add);
    final traffic = c.liveTraffic.listen((_) => fail('background traffic'));
    await Future<void>.delayed(Duration.zero);
    c.setForeground(false);
    await push({'state': 'started', 'trafficAtMs': 1, 'uploadRate': 1, 'downloadRate': 1});
    await push({'state': 'error'});
    expect(states.last, VpnControllerState.error);
    c.setForeground(true);
    await Future<void>.delayed(Duration.zero);
    expect(modes, [true, false, true]);
    await traffic.cancel();
    await sub.cancel();
    await c.dispose();
  });

  for (final legacy in [true, false]) {
    test('stale getState cannot roll back newer push (legacy=$legacy)', () async {
      final reply = Completer<Map<String, Object>>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getState') return await reply.future;
        return true;
      });
      final c = VpCoreVpnController(channel: channel);
      final sub = c.stateStream.listen((_) {});
      final old = c.refreshCore();
      await Future<void>.delayed(Duration.zero);
      await push({
        'state': 'started', 'session': 's', 'coreRunning': true,
        'apiPort': 1001, 'mixedPort': 1002,
        if (!legacy) ...{'coreInstance': 1, 'snapshotSequence': 2},
      });
      reply.complete({
        'state': 'stopped',
        if (!legacy) ...{'coreInstance': 1, 'snapshotSequence': 1},
      });
      expect((await old)?.apiPort, 1001);
      expect(c.state, VpnControllerState.started);
      if (!legacy) {
        await push({'state': 'stopped', 'coreInstance': 2, 'snapshotSequence': 1,
          'permissionRevoked': true});
        await push({'state': 'started', 'coreInstance': 1, 'snapshotSequence': 99});
        expect(c.state, VpnControllerState.stopped);
        expect(c.permissionRevoked, isTrue);
      }
      await sub.cancel();
      await c.dispose();
    });
  }

  test('failed registration polls, retries and recovers after binder loss', () async {
    var registrations = 0;
    var reads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'startStatePush') return ++registrations > 1;
      if (call.method == 'getState') reads++;
      return {'state': 'stopped'};
    });
    final c = VpCoreVpnController(channel: channel);
    final sub = c.stateStream.listen((_) {});
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(reads, greaterThan(0));
    await Future<void>.delayed(const Duration(milliseconds: 5200));
    expect(registrations, 2);
    final stable = reads;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(reads, stable);
    await messenger.handlePlatformMessage(channel.name,
        const StandardMethodCodec().encodeMethodCall(const MethodCall('statePushLost')),
        (_) {});
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(reads, greaterThan(stable));
    await Future<void>.delayed(const Duration(milliseconds: 5200));
    expect(registrations, 3);
    await sub.cancel();
    await c.dispose();
  });

  for (final ack in [true, false]) {
    test('silent traffic push recovers before four-second expiry (ack=$ack)', () async {
      var time = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'startStatePush') return ack;
        return {'state': 'started', 'session': 's', 'trafficAtMs': ++time,
          'uploadRate': 5, 'downloadRate': 7};
      });
      final c = VpCoreVpnController(channel: channel);
      final sub = c.stateStream.listen((_) {});
      var samples = 0;
      final traffic = c.liveTraffic.listen((_) => samples++);
      await c.refreshCore();
      final first = samples;
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(samples, greaterThan(first));
      await traffic.cancel();
      await sub.cancel();
      await c.dispose();
    });
  }

  test('background pauses polling and foreground refreshes once', () async {
    var reads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getState') reads++;
      return {'state': 'started', 'session': 'a', 'coreRunning': true,
        'apiPort': options.apiPort, 'mixedPort': options.mixedPort};
    });
    final controller = VpCoreVpnController(channel: channel,
        pollInterval: const Duration(milliseconds: 20),
        connectedInterval: const Duration(milliseconds: 40));
    await controller.refreshCore();
    controller.setForeground(false);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final paused = reads;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(reads, paused, reason: '后台不再轮询内核状态');

    controller.setForeground(true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(reads, greaterThan(paused));
    await controller.dispose();
  });
}
