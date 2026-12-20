import 'dart:async';

import 'package:flutter/services.dart';

import '../../../core/kernel/vpn_controller.dart';
import 'vpcore_api.dart' show TrafficSample;

/// 通过 MethodChannel 驱动 `:vpcore` 进程里的 VpCoreVpnService。
class VpCoreVpnController implements VpnController, TunnelClock {
  VpCoreVpnController({
    MethodChannel? channel,
    Duration pollInterval = const Duration(milliseconds: 300),
    Duration connectedInterval = const Duration(seconds: 5),
  }) : _channel = channel ?? const MethodChannel('vpsing/vpcore'),
       _pollInterval = pollInterval,
       _connectedInterval = connectedInterval {
    _channel.setMethodCallHandler(_onNativeCall);
    _schedule();
  }

  final MethodChannel _channel;

  /// 连接中（starting / stopping）的快速轮询间隔。
  final Duration _pollInterval;

  /// 已连接时的兜底轮询间隔：状态和流量正常情况下由原生推送提供。
  final Duration _connectedInterval;
  final _states = StreamController<VpnControllerState>.broadcast();
  late final Stream<VpnControllerState> _stateStream = _states.stream;

  final _traffic = StreamController<TrafficSample>.broadcast();
  late final Stream<TrafficSample> _trafficStream = _traffic.stream;
  Stream<TrafficSample> get liveTraffic => _trafficStream;
  int? _lastTrafficAt;

  Timer? _timer;
  bool _foreground = true;
  /// 界面需要原生推送（stateStream 被订阅过）。
  bool _wantPush = false;
  // null means unconfirmed, false means state events only.
  bool? _registeredTraffic;
  Timer? _retry;
  int _registrationEpoch = 0;
  int _revision = 0;
  int? _instance;
  int _sequence = -1;
  ({int apiPort, int mixedPort})? _ports;
  static const _trafficFallback = Duration(seconds: 1);
  static const _silenceLimit = Duration(seconds: 2);
  Future<void> _pushSync = Future<void>.value();
  VpnControllerState _state = VpnControllerState.stopped;
  String _error = '';
  String _version = '';
  String _buildInfo = '';
  Future<({int apiPort, int mixedPort})?>? _pendingRead;
  bool _disposed = false;
  Duration? _elapsed;
  bool _permissionRevoked = false;
  bool get permissionRevoked => _permissionRevoked;
  String startupStage = '';
  String startupTiming = '';
  String ruleTiming = '';
  int? remoteRuleCount;
  int? remoteGeoCount;
  String? _session;
  String? _startingSession;
  Completer<void>? _pendingStart;

  @override
  Duration? get tunnelElapsed => _elapsed;

  @override
  VpnControllerState get state => _state;

  /// 有监听者时才让原生推送状态（内核事件驱动的低频兜底）。
  @override
  Stream<VpnControllerState> get stateStream {
    _wantPush = true;
    unawaited(_syncStatePush());
    return _stateStream;
  }

  @override
  Future<String?> validate(String configJson) async {
    final result = await _channel.invokeMethod<String?>('validate', {
      'config': configJson,
      'requestId': DateTime.now().microsecondsSinceEpoch.toString(),
    }).timeout(const Duration(seconds: 35));
    return (result == null || result.isEmpty) ? null : result;
  }

  @override
  Future<({int apiPort, int mixedPort})?> refreshCore() => _readState();

  @override
  Future<void> start(VpnLaunchOptions options) async {
    if (_pendingStart != null) throw StateError('VPN 正在启动');
    final session = DateTime.now().microsecondsSinceEpoch.toString();
    _startingSession = session;
    _schedule();
    final pending = Completer<void>();
    _pendingStart = pending;
    final request = _channel.invokeMethod<void>('start', <String, dynamic>{
      'session': session,
      'configPath': options.configPath,
      'apiPort': options.apiPort,
      'apiSecret': options.apiSecret,
      'mixedPort': options.mixedPort,
      'mtu': options.mtu,
      'addresses': options.addresses,
      'routes': options.routes,
      'excludedRoutes': options.excludedRoutes,
      'dnsServers': options.dnsServers,
      'ipv6': options.ipv6,
      'perAppMode': options.perAppMode,
      'perAppPackages': options.perAppPackages,
      'systemHttpProxyEnabled': options.systemHttpProxyEnabled,
      'dynamicNotification': options.dynamicNotification,
      'profileName': options.profileName,
      'logLevel': options.logLevel,
    });
    try {
      // A matching snapshot is authoritative even if Android lost the reply.
      await Future.any<void>([request, pending.future])
          .timeout(const Duration(seconds: 155));
      if (_session != session || _state != VpnControllerState.started) {
        await _confirm(VpnControllerState.started);
      }
      if (_session != session) throw StateError('VPN 启动会话已改变');
    } catch (error) {
      if (error is TimeoutException ||
          (error is PlatformException && error.code == 'VPCORE_TIMEOUT')) {
        try {
          await stop();
        } catch (_) {
          // Preserve the original timeout. Polling continues to reconcile state.
        }
        throw TimeoutException('VPN 启动超时');
      }
      rethrow;
    } finally {
      _pendingStart = null;
      _startingSession = null;
      _schedule();
    }
  }

  @override
  Future<void> stop() async {
    final pending = _pendingStart;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(PlatformException(code: 'VPN_START_CANCELLED'));
    }
    await _channel.invokeMethod<void>('stop').timeout(const Duration(seconds: 10));
    await _confirm(VpnControllerState.stopped);
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _retry?.cancel();
    if (_wantPush) {
      unawaited(_channel.invokeMethod<void>('stopStatePush').catchError((Object _) {}));
    }
    _wantPush = false;
    _channel.setMethodCallHandler(null);
    await _traffic.close();
    await _states.close();
  }

  // Background keeps terminal events for reconnect but drops rate updates.
  void setForeground(bool foreground) {
    if (_foreground == foreground || _disposed) return;
    _foreground = foreground;
    _schedule();
    unawaited(_syncStatePush());
    if (foreground) unawaited(_poll());
  }

  Future<void> _syncStatePush() {
    return _pushSync = _pushSync.then((_) => _applyStatePush());
  }

  void _lostRegistration() {
    if (_disposed || !_wantPush) return;
    _registrationEpoch++;
    _registeredTraffic = null;
    unawaited(_poll());
    _retry ??= Timer(const Duration(seconds: 5), () {
      _retry = null;
      unawaited(_syncStatePush());
    });
    _schedule();
  }

  Future<void> _applyStatePush() async {
    if (_disposed || !_wantPush || _registeredTraffic == _foreground) return;
    final traffic = _foreground;
    final epoch = _registrationEpoch;
    try {
      final ack = await _channel.invokeMethod<Object?>(
        'startStatePush', {'traffic': traffic},
      ).timeout(const Duration(seconds: 4));
      if (_disposed || epoch != _registrationEpoch) return;
      if (ack != true) {
        _lostRegistration();
        return;
      }
      _registeredTraffic = traffic;
      _retry?.cancel();
      _retry = null;
      _schedule();
    } catch (_) {
      if (epoch == _registrationEpoch) _lostRegistration();
    }
  }

  Future<Object?> _onNativeCall(MethodCall call) async {
    if (_disposed) return null;
    if (call.method == 'statePushLost') {
      _lostRegistration();
      return null;
    }
    if (call.method != 'statePush') return null;
    final raw = call.arguments;
    if (raw is Map) {
      try {
        final before = _revision;
        _applySnapshot(raw.cast<Object?, Object?>());
        if (before != _revision) _schedule();
      } catch (_) {
        // 原生快照格式异常时忽略，下一次轮询会补齐状态。
      }
    }
    return null;
  }

  // Android acknowledges only after the VPN-owned kernel and TUN are ready.
  Future<void> _confirm(VpnControllerState expected) async {
    final earlier = _pendingRead;
    if (earlier != null) {
      try { await earlier; } catch (_) { /* Request a fresh snapshot below. */ }
    }
    await _readState();
    if (_state != expected) {
      throw StateError(_error.isEmpty ? 'VPN 状态已更改：${_state.name}' : _error);
    }
  }

  Future<void> _poll() async {
    if (_disposed) return;
    try {
      await _readState();
    } catch (_) {
      // 服务尚未启动或进程正在切换时保持静默。
    }
    _schedule();
  }

  /// 只在需要时排下一次轮询：连接中保持高频，已连接低频兜底，未连接不轮询。
  void _schedule() {
    _timer?.cancel();
    _timer = null;
    if (_disposed) return;
    final delay = _nextDelay();
    if (delay == null) return;
    _timer = Timer(delay, () {
      _timer = null;
      unawaited(_poll());
    });
  }

  Duration? _nextDelay() {
    final unavailable = _wantPush && _registeredTraffic == null;
    if (!_foreground) return unavailable ? _connectedInterval : null;
    if (_startingSession != null) return _pollInterval;
    return switch (_state) {
      VpnControllerState.starting ||
      VpnControllerState.stopping => _pollInterval,
      // Normal one-second pushes reset this timer. Recover before the
      // dashboard expires a sample at four seconds.
      VpnControllerState.started => !_wantPush
          ? _connectedInterval
          : unavailable
              ? _trafficFallback
              : _connectedInterval < _silenceLimit
                  ? _connectedInterval
                  : _silenceLimit,
      // 未连接 / 错误只由原生推送唤醒；没有推送能力时才退回定时查询。
      VpnControllerState.stopped ||
      VpnControllerState.error => unavailable ? _connectedInterval : null,
    };
  }

  Future<({int apiPort, int mixedPort})?> _readState() =>
      _pendingRead ??= _queryState().whenComplete(() { _pendingRead = null; });

  Future<({int apiPort, int mixedPort})?> _queryState() async {
    final before = _revision;
    final raw = await _channel.invokeMethod<Map<Object?, Object?>>('getState')
        .timeout(const Duration(seconds: 5));
    if (raw == null) throw StateError('无法读取内核服务状态');
    // Legacy cores have no sequence number. A push during a read wins.
    if (before != _revision && raw['snapshotSequence'] is! int) return _ports;
    return _applySnapshot(raw);
  }

  /// 轮询快照与原生推送共用同一套解析：一次快照只产生一次流量样本。
  ({int apiPort, int mixedPort})? _applySnapshot(Map<Object?, Object?> raw) {
    if (_disposed) return null;
    final instance = raw['coreInstance'];
    final sequence = raw['snapshotSequence'];
    if (instance is int && sequence is int) {
      if (_instance != null && (instance < _instance! ||
          (instance == _instance && sequence <= _sequence))) {
        return _ports;
      }
      _instance = instance;
      _sequence = sequence;
    } else if (_instance != null) {
      return _ports;
    }
    final state = _parseState(raw['state']?.toString() ?? '');
    if (_startingSession != null && raw['session'] != _startingSession &&
        (state == VpnControllerState.started || state == VpnControllerState.starting)) {
      return null;
    }
    _revision++;
    _permissionRevoked = raw['permissionRevoked'] == true;
    if (state != VpnControllerState.started || raw['session'] != _session) {
      _lastTrafficAt = null;
    }
    _session = raw['session'] as String?;
    // State polling runs faster than the VPN meter. Only a new native sample
    // can refresh the dashboard's stale-data timer.
    if (state == VpnControllerState.started && _foreground) {
      final at = raw['trafficAtMs'];
      final up = raw['uploadRate'];
      final down = raw['downloadRate'];
      if (at is int && at > (_lastTrafficAt ?? -1) &&
          up is int && up >= 0 && down is int && down >= 0) {
        _lastTrafficAt = at;
        _traffic.add(TrafficSample(up: up, down: down));
      }
    }
    startupStage = raw['startupStage'] as String? ?? '';
    startupTiming = raw['startupTiming'] as String? ?? '';
    ruleTiming = raw['ruleTiming'] as String? ?? '';
    remoteRuleCount = raw['remoteRuleCount'] as int?;
    remoteGeoCount = raw['remoteGeoCount'] as int?;
    final pending = _pendingStart;
    if (pending != null && !pending.isCompleted && _session == _startingSession &&
        state == VpnControllerState.started) {
      pending.complete();
    }
    final buildInfo = raw['kernelBuildInfo']?.toString() ?? '';
    if (buildInfo.isNotEmpty) _buildInfo = buildInfo;
    final elapsed = raw['connectedMs'];
    _elapsed = state == VpnControllerState.started && elapsed is int && elapsed >= 0
        ? Duration(milliseconds: elapsed) : null;
    final error = raw['error']?.toString() ?? '';
    final version = raw['version']?.toString() ?? '';
    final changed = state != _state;
    _error = error;
    _version = version;
    _state = state;
    if (changed) {
      if (!_states.isClosed) _states.add(state);
      // 状态变了，轮询间隔跟着重排：连接中高频、已连接低频、断开即停。
      _schedule();
    }
    final apiPort = raw['apiPort'];
    final mixedPort = raw['mixedPort'];
    if (raw['coreRunning'] == true && apiPort is int && apiPort > 0 &&
        mixedPort is int && mixedPort > 0) {
      return _ports = (apiPort: apiPort, mixedPort: mixedPort);
    }
    _ports = null;
    return null;
  }

  VpnControllerState _parseState(String value) => switch (value) {
    'starting' => VpnControllerState.starting,
    'started' => VpnControllerState.started,
    'stopping' => VpnControllerState.stopping,
    'error' => VpnControllerState.error,
    _ => VpnControllerState.stopped,
  };

  Future<String> kernelVersion() async {
    try {
      await _readState();
    } catch (_) {
      // 未连接时返回上次值。
    }
    return _version;
  }

  /// 内核构建信息 `version|commit|build`；还没读过状态时为空。
  String get kernelBuildInfoRaw => _buildInfo;
}
