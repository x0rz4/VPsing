import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/kernel/kernel_capabilities.dart';
import '../core/kernel/kernel_models.dart';
import '../core/kernel/kernel_service.dart';
import '../core/kernel/vpn_controller.dart' show TunnelClock;
import '../data/services/advanced_network_settings.dart';
import '../data/services/app_settings.dart';
import '../data/services/device_service.dart';
import '../data/services/ip_service.dart';
import '../data/services/kernel/kernel_backend.dart';
import '../data/services/kernel/vp_core_kernel_service.dart';
import '../data/services/kernel/vpcore_api.dart';
import '../models/app_models.dart';

typedef TcpLatencyProbe = Future<int?> Function(String host, int port);

class AppState extends ChangeNotifier {
  AppState({
    KernelService? service,
    IpService? ipService,
    DeviceService? deviceService,
    TcpLatencyProbe? tcpLatencyProbe,
  }) : _service = service ?? createKernelService(),
       _ipService = ipService ?? IpService(),
       _deviceService = deviceService ?? DeviceService(),
       _customTcpLatencyProbe = tcpLatencyProbe;

  final KernelService _service;
  final IpService _ipService;
  final DeviceService _deviceService;
  final TcpLatencyProbe? _customTcpLatencyProbe;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final List<SubscriptionItem> _profiles = [];
  final List<ProxyNode> _nodes = [];
  // /proxies 中普通节点只标记为 Static，按当前订阅的 tag 补全信息。
  final Map<String, ConfiguredNode> _configuredNodes = {};
  final List<ClientLog> _logs = [];
  final List<ClientLog> _pendingLogs = [];
  Timer? _logFlush;
  final ValueNotifier<List<ClientLog>> _logNotifier =
      ValueNotifier<List<ClientLog>>(const []);
  // tag → 节点服务器地址端口，供 TCP 直连测速使用（从配置文件解析）。
  final Map<String, ({String host, int port})> _endpoints = {};
  final Map<String, int?> _tcpLatencies = {};
  final Map<String, int?> _kernelLatencies = {};
  final Set<String> _pendingTests = {};
  String? _latencyProfileId;
  bool? _runUsesKernel;
  int _testSequence = 0;

  static const _tcpProbeConcurrency = 8;
  static const _maxRetainedLogs = 600;
  static const _jniMismatch = 'VPCORE_JNI_MISMATCH';
  static const _jniMessage = '客户端与 VPN 内核接口不匹配，请安装重新编译内核的安装包';

  static const _reconnectDelays = <Duration>[
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 16),
    Duration(seconds: 30),
  ];

  bool _testingAll = false;
  final Set<String> _autoGroups = {};
  int _selectionSeq = 0;
  final Map<String, String> _autoTargets = {};

  IpInfo? _ipInfo;
  bool _ipFetching = false;
  int _ipRequestSeq = 0;

  ConnectionPhase _phase = ConnectionPhase.disconnected;
  ProxyMode _mode = ProxyMode.rule;
  Duration _connectedFor = Duration.zero;
  final ValueNotifier<Duration> _connectedForNotifier = ValueNotifier(Duration.zero);
  Timer? _connectionTimer;
  Duration _timerBase = Duration.zero;
  Stopwatch? _timerWatch;
  bool _foreground = true;
  String? _groupsSignature;
  bool _logDetail = false;
  Timer? _reconnectTimer;
  int _reconnectAttempt = 0;
  bool _connectionRequested = false;
  int _connectionAttempt = 0;
  bool _waitingForNotifications = false;
  bool _cancelling = false;
  final _startupTime = Stopwatch();
  String? _lastError;
  KernelDataPlaneStatus? _dataPlane;
  String? _dataPlaneError;
  String? _activeSubscriptionId;
  String? _selectedNodeId;
  String? _activeGroupTag;
  String? _feedback;
  bool _initializing = false;
  bool _initialized = false;
  bool _disposed = false;

  /// > 0 时丢弃 groupStream 事件。订阅切换 / 内核重载期间，旧配置仍会
  /// 推送分组（组名与新配置相同），会把刚载入的新节点列表覆盖回去。
  int _groupEventSuspensions = 0;

  /// > 0 时 clashModeStream 事件只记录不上屏。连接建立后向内核推送偏好
  /// 模式期间，内核先回报的可能还是 cache.db 恢复的旧模式，不能让它把
  /// UI 拉回去。
  int _modeEventSuspensions = 0;

  /// 内核最近一次回报的模式（含被抑制的事件），推送失败时用它回退 UI。
  ProxyMode? _lastKernelMode;

  /// 正在进行的切换过渡数。过渡期相位短暂离开 connected，但内核仍在
  /// 运行，用它区分「真断开」和「切换中」。
  int _connectedTransitions = 0;

  /// 递增序号，丢弃过期的 _loadConfiguredNodes 结果（快速连续切换订阅时）。
  int _nodeLoadSeq = 0;

  bool get _tunnelActive => _phase == ConnectionPhase.connected || _connectedTransitions > 0;

  ConnectionPhase get phase =>
      _phase == ConnectionPhase.connected && _dataPlaneError != null
          ? ConnectionPhase.recovering
          : _phase;
  ProxyMode get mode => _mode;
  Duration get connectedFor => _connectedFor;

  /// 在线时长单独通知：每秒只重建时钟文本，不让整个首页跟着重建。
  ValueListenable<Duration> get connectedForListenable => _connectedForNotifier;

  /// 日志单独通知，日志变化不触发 AppState 监听者（首页等）。
  ValueListenable<List<ClientLog>> get logListenable => _logNotifier;
  List<ProxyNode> get nodes {
    final kernel = _useKernelTest;
    return List.unmodifiable(_nodes.map((node) => _withTestResult(node, kernel)));
  }
  List<SubscriptionItem> get subscriptions => List.unmodifiable(_profiles);
  bool get isConnected => phase == ConnectionPhase.connected;
  bool get isTransitioning =>
      phase == ConnectionPhase.recovering ||
      _phase == ConnectionPhase.connecting ||
      _phase == ConnectionPhase.disconnecting;
  bool get isInitializing => _initializing;
  bool get isInitialized => _initialized;
  bool get hasSubscription => _profiles.isNotEmpty;
  SubscriptionItem? get activeSubscription =>
      _findProfile(_activeSubscriptionId);
  String? get selectedNodeId => _selectedNodeId;
  ProxyNode? get selectedNode {
    final node = _findNode(_selectedNodeId);
    return node == null ? null : _withTestResult(node, _useKernelTest);
  }
  bool get isTestingAll => _testingAll;
  bool get isTestingAny => _runUsesKernel != null;

  IpInfo? get ipInfo => _ipInfo;
  List<ClientLog> get logs => List.unmodifiable(_logs);
  String? get lastError => _lastError == null ? null : _sanitizeLog(_lastError!);
  bool get reconnectPending => _reconnectTimer?.isActive ?? false;

  /// 还没有任何 IP 结果时的初始加载态（IpChip 显示骨架条）。
  bool get ipLoading => _ipFetching && _ipInfo == null;

  /// 已有结果、正在重新检测（IpChip 刷新按钮旋转）。
  bool get ipRefreshing => _ipFetching && _ipInfo != null;

  /// 重新检测当前出口 / 本地 IP。
  ///
  /// 连接状态切换后系统路由需要一点时间收敛，[settleDelay] 用来错开这段时间。
  Future<void> refreshIpInfo({Duration settleDelay = Duration.zero}) async {
    final seq = ++_ipRequestSeq;
    if (settleDelay > Duration.zero) {
      await Future<void>.delayed(settleDelay);
      if (seq != _ipRequestSeq) return;
    }
    _ipFetching = true;
    notifyListeners();
    try {
      final result = await _ipService.fetch(proxyPort: _service.localProxyPort);
      if (seq != _ipRequestSeq) return;
      if (result != null) {
        _ipInfo = IpInfo(
          ip: result.ip,
          region: result.region,
          isExit: isConnected && _mode != ProxyMode.direct,
        );
      }
    } catch (error) {
      if (seq == _ipRequestSeq) {
        debugPrint('IP lookup failed (${error.runtimeType})');
      }
    } finally {
      if (seq == _ipRequestSeq) {
        _ipFetching = false;
        notifyListeners();
      }
    }
  }

  String? takeFeedback() {
    final message = _feedback;
    _feedback = null;
    return message == null ? null : _sanitizeLog(message);
  }

  KernelCapabilities get capabilities => _service.capabilities;

  Future<String> kernelVersion() => _service.kernelVersion();

  Future<KernelMaintenanceSnapshot?> maintenanceSnapshot() =>
      _service.maintenanceSnapshot();

  /// 按需健康探测：用户点一次才读一次，不做后台持续探测。
  ///
  /// 判定依据是内核/TUN/控制器/DNS 的运行状态与最近转发时间，不依赖任何
  /// 外部测试网址 —— 单个网址不可达不代表 VPN 失效。
  Future<KernelHealthStatus?> healthStatus() => _service.healthStatus();

  KernelHealthStatus? _health;

  /// 最近一次按需健康探测的结果。
  KernelHealthStatus? get health => _health;

  Future<KernelHealthStatus?> probeHealth() async {
    final result = await _service.healthStatus();
    _health = result;
    notifyListeners();
    return result;
  }

  Future<void> flushDnsCache() => _service.flushDnsCache();

  Future<void> flushFakeIpCache() => _service.flushFakeIpCache();

  Future<List<String>> availableRouteOutbounds() =>
      _service.availableOutboundTags();

  void setAutoReconnect(bool value) {
    AppSettings().autoReconnect = value;
    if (!value) _cancelReconnect();
    notifyListeners();
  }

  void setAutoConnectOnLaunch(bool value) {
    AppSettings().autoConnectOnLaunch = value;
    notifyListeners();
  }

  Future<void> reloadVpnForSettings() async {
    try {
      await _service.reloadService();
      _feedback = isConnected ? 'VPN 已重载并应用设置' : '设置已保存';
    } catch (error) {
      _feedback = '应用设置失败：$error';
    }
    notifyListeners();
  }

  Future<void> setSystemHttpProxyEnabled(bool enabled) async {
    try {
      final supported = await _service.setSystemHttpProxyEnabled(enabled);
      if (!supported) {
        _feedback = '当前订阅配置不支持系统 HTTP 代理';
        notifyListeners();
        return;
      }
      await reloadVpnForSettings();
    } catch (error) {
      _feedback = '设置系统 HTTP 代理失败：$error';
      notifyListeners();
    }
  }

  Future<void> setDynamicNotificationEnabled(bool enabled) async {
    if (enabled && !await _deviceService.requestNotificationPermission()) {
      _feedback = '未取得通知权限，无法显示实时速率';
      notifyListeners();
      return;
    }
    _service.platformSettings.dynamicNotificationEnabled = enabled;
    await reloadVpnForSettings();
  }

  void clearLogs() {
    _logs.clear();
    _pendingLogs.clear();
    _logFlush?.cancel();
    _logFlush = null;
    _logNotifier.value = const [];
  }

  /// 日志页打开时切到详细级别；关闭后只保留错误告警，降低后台与运行态开销。
  void setLogDetail(bool detailed) {
    if (_logDetail == detailed) return;
    _logDetail = detailed;
    _service.setLogDetail(detailed);
  }

  Future<String> buildDiagnosticReport() async {
    final service = _service;
    final stage = _waitingForNotifications ? '等待通知权限'
        : service is VpCoreKernelService ? service.startupStage : '';
    String coreVersion;
    try {
      coreVersion = await _service.kernelVersion();
    } catch (_) {
      coreVersion = 'unavailable';
    }
    // 只有版本号看不出是否打了本地补丁队列，诊断报告要单列构建提交与构建配置。
    KernelBuildInfo? buildInfo;
    try {
      buildInfo = await _service.kernelBuildInfo();
    } catch (_) {
      buildInfo = null;
    }
    final abi = await _deviceService.loadSupportedAbis();
    final ruleSetUpdatedAt = AppSettings().ruleSetUpdatedAt;
    final ruleSetTime = ruleSetUpdatedAt == 0
        ? 'built-in'
        : DateTime.fromMillisecondsSinceEpoch(
            ruleSetUpdatedAt,
          ).toIso8601String();
    return <String>[
      'VPsing diagnostic report',
      'Generated: ${DateTime.now().toIso8601String()}',
      'VPN state: ${phase.name}',
      'Native state: ${_service.vpnState.name}',
      if (service is VpCoreKernelService && service.startupTiming.isNotEmpty) ...[
        'Native startup: ${service.startupTiming}',
        'Remote sources: rules=${service.remoteRuleCount ?? "unknown"}, geo=${service.remoteGeoCount ?? "unknown"}',
        if (service.ruleTiming.isNotEmpty) 'Rule loading: ${service.ruleTiming}',
      ],
      if (isConnected && _startupTime.elapsedMilliseconds > 0)
        'Connected after: ${_startupTime.elapsedMilliseconds}ms',
      if (_phase == ConnectionPhase.connecting) ...[
        'Startup stage: ${stage.isEmpty ? "等待内核状态" : stage}',
        'Startup elapsed: ${_startupTime.elapsed.inSeconds}s',
      ],
      if (_lastError != null && service is VpCoreKernelService &&
          service.lastStartupFailureStage.isNotEmpty)
        'Failed startup stage: ${service.lastStartupFailureStage}',
      'Proxy mode: ${_mode.name}',
      'Kernel version: ${buildInfo?.version ?? coreVersion}',
      'Kernel commit: ${buildInfo?.commit ?? 'unknown'}',
      'Kernel build: ${buildInfo?.build ?? 'unknown'}',
      'Kernel patch level: ${buildInfo?.patchLevel ?? 'unknown'}',
      'Kernel patch SHA256: ${buildInfo?.patchFingerprint ?? 'unknown'}',
      'Kernel client commit: ${buildInfo?.appCommit ?? 'unknown'}',
      'Architecture: ${abi.isEmpty ? 'unknown' : abi.join(', ')}',
      '内核: $coreVersion',
      'Active subscription: ${activeSubscription?.name ?? 'none'}',
      'Selected node: ${selectedNode?.name ?? 'none'}',
      'Exit IP: ${_ipInfo?.ip ?? 'unavailable'}',
      'Rule sets: $ruleSetTime',
      'Auto reconnect: ${AppSettings().autoReconnect}',
      if (_dataPlane != null) ...[
        'Data plane: tun=${_dataPlane!.tunRunning ? "up" : "down"} '
            'dns=${_dataPlane!.dnsRunning ? "up" : "down"} '
            'tunFailures=${_dataPlane!.tunFailures}',
        if (_dataPlane!.tunError != null) 'Data plane error: ${_dataPlane!.tunError}',
      ],
      if (_lastError == _jniMessage)
        'Last error: $_jniMismatch'
      else
        'Last error: ${lastError ?? 'none'}',
      'Backend warning count: ${_service.initializationWarnings.length}',
      'Kernel limitations: ${_service.capabilities.unsupportedAdvancedLabels.isEmpty ? 'none' : _service.capabilities.unsupportedAdvancedLabels.join(' | ')}',
    ].join('\n');
  }

  String buildSanitizedLogReport() => <String>[
    'VPsing logs',
    ..._logs.map(
      (log) => '[${_logLevelName(log.level)}] ${_sanitizeLog(log.message)}',
    ),
  ].join('\n');

  String sanitizedLogMessage(String message) => _sanitizeLog(message);

  Future<void> initialize() async {
    if (_initializing || _initialized) return;
    _initializing = true;
    notifyListeners();
    try {
      // 插件/内核初始化失败不等于数据丢失：订阅数据只依赖 MMKV（main()
      // 已初始化），必须照常加载展示，否则用户会误以为订阅全没了。
      Object? serviceError;
      try {
        await _service.initialize();
      } catch (error) {
        serviceError = error;
      }
      try {
        _mode = _modeFromPlugin(_service.preferredMode);
        _reloadProfiles();
        await _loadConfiguredNodes();
      } catch (error) {
        _feedback = '读取订阅数据失败：$error';
      }
      _listenToNativeEvents();
      // The service may already have published its state while Flutter loaded
      // profiles. A resident controller alone does not mean VPN is connected.
      if (serviceError == null && _service.vpnState != ProxyState.stopped) {
        _onProxyState(_service.vpnState);
      }
      _initialized = true;
      if (serviceError != null) {
        _lastError = '内核初始化失败：$serviceError';
        _feedback = '内核初始化失败，连接时将自动重试：$serviceError';
      } else {
        if (_service.initializationWarnings.isNotEmpty) {
          _feedback = _service.initializationWarnings.join('\n');
        }
        if (AppSettings().autoUpdateSubscriptions) {
          unawaited(_refreshStaleSubscriptions());
        }
        if (!isConnected && !isTransitioning && AppSettings().autoConnectOnLaunch &&
            AppSettings().connectionRequested &&
            hasSubscription) {
          unawaited(toggleConnection());
        }
      }
      unawaited(refreshIpInfo());
    } finally {
      _initializing = false;
      notifyListeners();
    }
  }

  Future<void> toggleConnection() async {
    if (_phase == ConnectionPhase.connecting || phase == ConnectionPhase.recovering) {
      _connectionAttempt++;
      _connectionRequested = false;
      AppSettings().connectionRequested = false;
      _cancelReconnect();
      _waitingForNotifications = false;
      _cancelling = true;
      _phase = ConnectionPhase.disconnecting;
      notifyListeners();
      try {
        await _service.stopVpn();
        _phase = ConnectionPhase.disconnected;
        _feedback = null;
      } catch (error) {
        _phase = _service.vpnState == ProxyState.started
            ? ConnectionPhase.connected : ConnectionPhase.error;
        _lastError = _feedback = '取消连接失败：$error';
      } finally {
        _cancelling = false;
        notifyListeners();
      }
      return;
    }
    if (isTransitioning) return;
    final attempt = ++_connectionAttempt;
    if (!isConnected && !hasSubscription) {
      _feedback = '请先导入订阅';
      notifyListeners();
      return;
    }
    // 启动阶段初始化失败（如配置校验、规则集释放）后在这里重试，
    // 成功前不发起连接。
    if (!isConnected && !_service.isInitialized) {
      try {
        await _service.initialize();
        if (_disposed || attempt != _connectionAttempt) return;
        _mode = _modeFromPlugin(_service.preferredMode);
        _lastError = null;
      } catch (error) {
        _lastError = '内核初始化失败：$error';
        _feedback = _lastError;
        notifyListeners();
        return;
      }
    }
    try {
      if (isConnected) {
        _connectionRequested = false;
        AppSettings().connectionRequested = false;
        _cancelReconnect();
        _phase = ConnectionPhase.disconnecting;
        notifyListeners();
        await _service.stopVpn();
      } else {
        _connectionRequested = true;
        _lastError = null;
        _reconnectAttempt = 0;
        AppSettings().connectionRequested = true;
        _cancelReconnect();
        if (_runUsesKernel == true) _cancelNodeTests();
        _startupTime..reset()..start();
        _waitingForNotifications = true;
        _phase = ConnectionPhase.connecting;
        notifyListeners();
        // Android 13+ 没有通知权限时，前台服务通知不会出现在下拉栏。
        // 拒绝授权不影响连接，只提示状态栏不会显示连接状态。
        final notifications = await _deviceService.requestNotificationPermission()
            .timeout(const Duration(seconds: 30), onTimeout: () => false);
        if (attempt != _connectionAttempt) return;
        _waitingForNotifications = false;
        if (_disposed || !_connectionRequested) return;
        if (!notifications) {
          _feedback = '未授予通知权限，下拉栏将不显示 VPN 连接状态';
        }
        // 预选节点直接写进运行配置，内核建组即选中，首次连接不再先走默认节点。
        await _service.startVpn(
          preselectedGroup: _activeGroupTag,
          preselectedNode: _selectedNodeId,
        );
      }
    } catch (error) {
      if (_disposed || attempt != _connectionAttempt) return;
      _waitingForNotifications = false;
      _phase = _service.vpnState == ProxyState.started
          ? ConnectionPhase.connected : ConnectionPhase.error;
      _lastError = _connectionError(error);
      _feedback = _lastError;
      if (!_canRetryConnectionError(error)) {
        _cancelReconnect();
        _connectionRequested = false;
        AppSettings().connectionRequested = false;
      }
      if (_canRetryConnectionError(error)) _scheduleReconnect();
      notifyListeners();
    }
  }

  Future<void> selectMode(ProxyMode mode) async {
    if (mode == _mode) return;
    final previous = _mode;
    _mode = mode;
    notifyListeners();
    final wasConnected = _tunnelActive;
    try {
      await _runConnectedTransition(
        () => _service.setMode(_pluginMode(mode), connected: wasConnected),
      );
      if (isConnected) unawaited(refreshIpInfo());
    } catch (error) {
      _mode = previous;
      _feedback = _modeError(error, mode);
      notifyListeners();
    }
  }

  /// 手动拉取最新规则库。
  Future<void> updateRuleSets() async {
    try {
      await _service.updateRuleSets(connected: isConnected);
      _feedback = '规则库已更新';
    } catch (error) {
      _feedback = '规则库更新失败：$error';
    }
    notifyListeners();
  }

  Future<bool> saveAdvancedNetworkSettings(
    AdvancedNetworkSettings settings,
  ) async {
    try {
      await _service.updateAdvancedNetworkSettings(settings);
      try {
        await _service.reloadService();
        _feedback = isConnected ? '高级网络设置已保存，VPN 已重载' : '高级网络设置已保存';
      } catch (error) {
        _feedback = '高级网络设置已保存，但服务重载失败：$error';
      }
      final warnings = _service.initializationWarnings;
      if (warnings.isNotEmpty) {
        _feedback = '${_feedback ?? ''}\n${warnings.join('\n')}';
      }
      notifyListeners();
      return true;
    } catch (error) {
      _feedback = '高级网络设置未保存：${_configurationError(error)}';
      notifyListeners();
      return false;
    }
  }

  Future<void> selectNode(String id) async {
    if (_activeGroupTag == null || id == _selectedNodeId || _findNode(id) == null) return;
    final previous = _selectedNodeId;
    _selectedNodeId = id;
    // 手动切换优先于连接时尚未应用的预选。
    final sequence = ++_selectionSeq;
    notifyListeners();
    if (!_tunnelActive) {
      _feedback = '节点将在连接后启用';
      notifyListeners();
      return;
    }
    _groupEventSuspensions++;
    try {
      await _runConnectedTransition(
        () => _service.selectOutbound(groupTag: _activeGroupTag!, nodeTag: id),
      );
      if (sequence != _selectionSeq) return;
      unawaited(refreshIpInfo(settleDelay: const Duration(milliseconds: 800)));
    } catch (error) {
      if (sequence != _selectionSeq) return;
      _selectedNodeId = previous;
      _feedback = '切换节点失败：$error';
      notifyListeners();
    } finally {
      _groupEventSuspensions--;
    }
  }

  bool get _useKernelTest =>
      AppSettings().latencyTestMethod == LatencyTestMethod.proxy;

  String get latencyTestLabel => _useKernelTest ? '内核测速' : 'TCP 测速';

  void setLatencyTestMethod(String method) {
    AppSettings().latencyTestMethod = method;
    if (_runUsesKernel != null && _runUsesKernel != _useKernelTest) {
      _cancelNodeTests();
    }
    notifyListeners();
  }

  Future<void> testNode(String id) => _testNodes(single: id);

  Future<void> testAllNodes() => _testNodes();

  void _cancelNodeTests() {
    _testSequence++;
    _pendingTests.clear();
    _testingAll = false;
    _runUsesKernel = null;
  }

  Future<void> _testNodes({String? single}) async {
    if (isTestingAny || _groupEventSuspensions > 0 || _nodes.isEmpty) return;
    final kernel = _useKernelTest;
    if (kernel && (isTransitioning || !isConnected)) {
      _feedback = isTransitioning ? '请在 VPN 状态切换完成后测速' : '请先连接 VPN 后进行内核测速';
      notifyListeners();
      return;
    }
    final group = _activeGroupTag;
    final target = single ?? _selectedNodeId;
    final auto = kernel && _autoGroups.contains(target) ? target : null;
    final candidates = single == null ? _nodes.map((node) => node.id) : [single];
    final ids = candidates
        .where((id) => !_autoGroups.contains(id))
        .where((id) => kernel || _endpoints.containsKey(id))
        .toList();
    if ((ids.isEmpty && auto == null) ||
        (single != null && _findNode(single) == null)) {
      _feedback = '没有可测速的节点或节点缺少地址信息';
      notifyListeners();
      return;
    }
    // 批量探针只接受真实出站；嵌套策略组、DIRECT/REJECT 等仍走分组测速。
    final batchable = kernel &&
        single == null &&
        ids.every(_endpoints.containsKey);
    if (kernel && single == null && group == null && !batchable) {
      _feedback = '找不到要测速的策略组';
      notifyListeners();
      return;
    }

    final sequence = ++_testSequence;
    final results = kernel ? _kernelLatencies : _tcpLatencies;
    final sampled = <String>{...ids};
    _runUsesKernel = kernel;
    _testingAll = single == null;
    _pendingTests.addAll(ids);
    notifyListeners();
    try {
      if (kernel) {
        late final Map<String, int> measured;
        if (auto != null) {
          // 组测速在内核内立即重选，父组仍指向 Auto。只补测组外的节点。
          final samples = await _service.testGroup(auto);
          if (sequence != _testSequence) return;
          for (final entry in samples.entries) {
            if (_autoGroups.contains(entry.key)) continue;
            sampled.add(entry.key);
            results[entry.key] = entry.value > 0 ? entry.value : null;
            _pendingTests.remove(entry.key);
          }
          if (_pendingTests.isEmpty) return;
          notifyListeners();
          measured = await _measureBatches(_pendingTests.toList(), sequence);
        } else if (single != null) {
          measured = {single: await _service.testOutbound(single)};
        } else if (batchable) {
          try {
            measured = await _measureBatches(ids, sequence);
          } on VpCoreApiException catch (error) {
            // 尚未重编译 v1.7.10 内核时接口返回 404，退回旧的分组测速。
            if (error.statusCode != 404 || group == null) rethrow;
            measured = await _service.testGroup(group);
          }
        } else {
          measured = await _service.testGroup(group!);
        }
        if (sequence != _testSequence) return;
        for (final id in _pendingTests) {
          final ms = measured[id];
          results[id] = ms != null && ms > 0 ? ms : null;
        }
      } else {
        final TcpLatencyProbe probe = _customTcpLatencyProbe ?? _deviceService.tcpLatency;
        var next = 0;
        Future<void> worker() async {
          while (sequence == _testSequence && next < ids.length) {
            final id = ids[next++];
            final endpoint = _endpoints[id]!;
            int? ms;
            try {
              ms = await probe(endpoint.host, endpoint.port);
            } catch (_) {
              // 一个地址解析或握手失败时，继续测试队列中的其他节点。
            }
            if (sequence != _testSequence) return;
            results[id] = ms != null && ms >= 0 ? ms : null;
            _pendingTests.remove(id);
            notifyListeners();
          }
        }
        final workers = ids.length < _tcpProbeConcurrency ? ids.length : _tcpProbeConcurrency;
        await Future.wait(List.generate(workers, (_) => worker()));
      }
    } catch (error) {
      if (sequence != _testSequence) return;
      for (final id in _pendingTests) {
        results[id] = null;
      }
      _feedback = '测速失败：${_configurationError(error)}';
    } finally {
      if (sequence == _testSequence) {
        _cancelNodeTests();
        notifyListeners();
      }
    }
  }

  ProxyNode _withTestResult(ProxyNode node, bool kernel) {
    final target = _autoTargets[node.id];
    final results = kernel ? _kernelLatencies : _tcpLatencies;
    final tested = results.containsKey(node.id);
    final pending = _runUsesKernel == kernel && _pendingTests.contains(node.id);
    final history = kernel && _tunnelActive ? node.latency : null;
    final latency = tested ? results[node.id] : history;
    return ProxyNode(
      id: node.id,
      country: node.country,
      flag: node.flag,
      name: target == null ? node.name : '${node.name}（$target）',
      protocol: node.protocol,
      transport: node.transport,
      latency: pending ? null : latency,
      testing: pending,
      testFailed: !pending && tested && latency == null,
    );
  }

  Future<Map<String, int>> _measureBatches(List<String> ids, int sequence) async {
    final measured = <String, int>{};
    for (var offset = 0; offset < ids.length; offset += VpCoreApi.probeWorkers) {
      if (_testSequence != sequence) break;
      final batch = ids.skip(offset).take(VpCoreApi.probeWorkers).toList();
      measured.addAll(await _service.testOutbounds(batch));
    }
    return measured;
  }

  Future<bool> addSubscription({
    required String name,
    required String url,
    String? userAgent,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      _feedback = '订阅链接无效';
      notifyListeners();
      return false;
    }
    try {
      final profile = await _service.importSubscription(
        url: uri,
        name: name,
        userAgent: userAgent,
      );
      _activeSubscriptionId = profile.id.toString();
      await _applyProfileChange(reloadRunning: true);
      _feedback = '订阅已导入';
      notifyListeners();
      return true;
    } catch (error) {
      _feedback = '导入订阅失败：$error';
      notifyListeners();
      return false;
    }
  }

  Future<bool> addSubscriptionFile(File file) async {
    try {
      final profile = await _service.importFile(
        file: file,
        name: file.uri.pathSegments.last,
      );
      _activeSubscriptionId = profile.id.toString();
      await _applyProfileChange(reloadRunning: true);
      _feedback = '配置文件已导入';
      notifyListeners();
      return true;
    } catch (error) {
      _feedback = '导入配置文件失败：$error';
      notifyListeners();
      return false;
    }
  }

  /// 订阅绑定的 User-Agent；null 表示默认。
  String? subscriptionUserAgent(String id) {
    final parsed = int.tryParse(id);
    return parsed == null
        ? null
        : AppSettings().subscriptionUserAgentFor(parsed);
  }

  Future<void> editSubscription(
    String id, {
    required String name,
    required String url,
    String? userAgent,
  }) async {
    final profile = _service.profiles
        .where((item) => item.id.toString() == id)
        .firstOrNull;
    final uri = Uri.tryParse(url);
    if (profile == null || uri == null || !uri.hasScheme) return;
    await _runWithFeedback(() async {
      await _service.updateProfile(
        profile,
        name: name,
        url: uri,
        userAgent: userAgent,
      );
      await _applyProfileChange(reloadRunning: id == _activeSubscriptionId);
    }, failurePrefix: '更新订阅失败');
  }

  Future<bool> refreshSubscription(String id, {bool automatic = false}) async {
    final profile = _service.profiles
        .where((item) => item.id.toString() == id)
        .firstOrNull;
    if (profile == null) return false;
    final retryCount = automatic
        ? AppSettings().subscriptionUpdateRetryCount
        : 0;
    Object? lastError;
    for (var attempt = 0; attempt <= retryCount; attempt++) {
      try {
        await _service.refreshProfile(profile);
        await _applyProfileChange(
          reloadRunning: profile.id.toString() == _activeSubscriptionId,
        );
        AppSettings().lastSubscriptionUpdateError = null;
        if (!automatic) _feedback = '订阅已更新';
        notifyListeners();
        return true;
      } catch (error) {
        lastError = error;
        if (attempt < retryCount) {
          await Future<void>.delayed(Duration(seconds: 2 * (attempt + 1)));
        }
      }
    }
    final message = '更新订阅失败：$lastError';
    AppSettings().lastSubscriptionUpdateError = message;
    if (!automatic) _feedback = message;
    notifyListeners();
    return false;
  }

  Future<void> activateSubscription(String id) async {
    final parsed = int.tryParse(id);
    if (parsed == null || id == _activeSubscriptionId) return;
    await _runWithFeedback(() async {
      await _service.selectProfile(parsed);
      await _applyProfileChange(reloadRunning: true);
    }, failurePrefix: '启用订阅失败');
  }

  Future<void> deleteSubscription(String id) async {
    final parsed = int.tryParse(id);
    if (parsed == null || _profiles.length <= 1) return;
    final wasActive = id == _activeSubscriptionId;
    await _runWithFeedback(() async {
      await _service.deleteProfile(parsed);
      // 删除的是非启用订阅时不打扰运行中的隧道。
      await _applyProfileChange(reloadRunning: wasActive);
    }, failurePrefix: '删除订阅失败');
  }

  /// 订阅集合变化后的统一收尾：重读订阅列表、从新配置载入节点，并在
  /// 需要时重载运行中的内核。全程挂起 groupStream —— 重载完成前旧配置
  /// 仍会推送分组事件（组名与新配置相同），会把节点列表覆盖回旧订阅。
  Future<void> _applyProfileChange({required bool reloadRunning}) async {
    _groupEventSuspensions++;
    try {
      _reloadProfiles();
      await _loadConfiguredNodes();
      if (reloadRunning && _tunnelActive) {
        await _runConnectedTransition(() => _service.reloadService());
        unawaited(refreshIpInfo(settleDelay: const Duration(milliseconds: 1200)));
      } else if (reloadRunning) {
        // Also update a resident core; this never starts a stopped one.
        await _service.reloadService();
      }
      if (_tunnelActive &&
          _selectedNodeId != null &&
          _activeGroupTag != null &&
          _nodes.any((node) => node.id == _selectedNodeId)) {
        await _service.selectOutbound(
          groupTag: _activeGroupTag!,
          nodeTag: _selectedNodeId!,
        );
      }
    } finally {
      _groupEventSuspensions--;
      notifyListeners();
    }
  }

  /// 隧道运行时执行会打断它的操作：先切到 connecting 相位，操作完成后
  /// 仅在控制器依然确认 started 时恢复 connected。
  Future<void> _runConnectedTransition(Future<void> Function() action) async {
    if (!_tunnelActive) {
      await action();
      return;
    }
    _connectedTransitions++;
    _phase = ConnectionPhase.connecting;
    notifyListeners();
    try {
      await action();
    } finally {
      _connectedTransitions--;
      if (_connectedTransitions == 0 && _phase == ConnectionPhase.connecting) {
        _phase = switch (_service.vpnState) {
          ProxyState.started => ConnectionPhase.connected,
          ProxyState.starting => ConnectionPhase.connecting,
          ProxyState.stopping => ConnectionPhase.disconnecting,
          ProxyState.stopped => ConnectionPhase.disconnected,
          ProxyState.unknown => ConnectionPhase.error,
        };
      }
      notifyListeners();
    }
  }

  void _listenToNativeEvents() {
    _subscriptions.add(
      _service.proxyStateStream.listen(_onProxyState, onError: _onNativeError),
    );
    _subscriptions.add(
      _service.groupStream.listen(_onGroups, onError: _onNativeError),
    );
    _subscriptions.add(
      _service.clashModeStream.listen(_onClashMode, onError: _onNativeError),
    );
    _subscriptions.add(
      _service.logStream.listen(_onLogs, onError: _onNativeError),
    );
    _subscriptions.add(
      _service.dataPlaneStream.listen(
        _onDataPlaneStatus,
        onError: _onNativeError,
      ),
    );
    _deviceService.listenNetworkRestored(onNetworkRestored);
  }

  /// 数据面异常上报：TUN 数据面退出或重建失败时，界面不能继续显示"已连接"。
  void _onDataPlaneStatus(KernelDataPlaneStatus status) {
    _dataPlane = status;
    if (_phase != ConnectionPhase.connected) {
      notifyListeners();
      return;
    }
    if (status.tunRunning && status.tunError == null) {
      // 数据面恢复：清掉之前上报的隧道中断提示。_lastError / _feedback 一并清，
      // 否则设置页的"最近错误"和诊断报告的 Last error 会一直停在旧错误上。
      if (_dataPlaneError != null) {
        final previous = _dataPlaneError;
        if (_lastError == previous) _lastError = null;
        if (_feedback == previous) _feedback = null;
        _dataPlaneError = null;
        notifyListeners();
      }
      return;
    }
    final reason = status.tunError ?? 'TUN 数据面已停止';
    final message = '隧道数据面异常：$reason';
    if (_dataPlaneError != message) {
      _dataPlaneError = message;
      _lastError = message;
      _feedback = message;
    }
    notifyListeners();
  }

  void _onProxyState(ProxyState state) {
    if (_cancelling && (state == ProxyState.starting || state == ProxyState.started)) return;
    final previous = _phase;
    switch (state) {
      case ProxyState.starting:
        if (_runUsesKernel == true) _cancelNodeTests();
        _phase = ConnectionPhase.connecting;
      case ProxyState.started:
        _startupTime.stop();
        _phase = ConnectionPhase.connected;
        if (_runUsesKernel == true || (_runUsesKernel == false && _useKernelTest)) {
          _cancelNodeTests();
        }
        _kernelLatencies.clear();
        _lastError = null;
        _reconnectAttempt = 0;
        _cancelReconnect();
        _startTimer();
        // A fast /configs response can precede the started event.
        final health = _dataPlane;
        if (health != null && !health.healthy) _onDataPlaneStatus(health);
        unawaited(_applyModeToRunningService());
        // 隧道建立后路由需要片刻收敛，稍等再检测出口 IP。
        unawaited(
          refreshIpInfo(settleDelay: const Duration(milliseconds: 1200)),
        );
      case ProxyState.stopping:
        _selectionSeq++;
        if (_runUsesKernel == true) _cancelNodeTests();
        _phase = ConnectionPhase.disconnecting;
      case ProxyState.stopped:
      case ProxyState.unknown:
        _stopConnectionTimer();
        _groupsSignature = null;
        _dataPlane = null;
        _dataPlaneError = null;
        _selectionSeq++;
        _autoTargets.clear();
        if (_runUsesKernel == true) _cancelNodeTests();
        _kernelLatencies.clear();
        if (state == ProxyState.unknown && _lastError == null) {
          _lastError = _feedback = 'VPN 服务异常停止';
        }
        _phase = state == ProxyState.unknown ||
                (previous == ConnectionPhase.error && _lastError != null)
            ? ConnectionPhase.error : ConnectionPhase.disconnected;
        if (previous == ConnectionPhase.connected ||
            previous == ConnectionPhase.disconnecting) {
          unawaited(
            refreshIpInfo(settleDelay: const Duration(milliseconds: 800)),
          );
        }
        if (_service is VpCoreKernelService && _service.permissionRevoked) {
          _connectionRequested = false;
          AppSettings().connectionRequested = false;
          _cancelReconnect();
        } else {
          _scheduleReconnect();
        }
    }
    notifyListeners();
  }

  ProxyNode _proxyNode(String tag, {String runtimeType = '', int delay = 0}) {
    final configured = _configuredNodes[tag];
    final type = configured != null && configured.type.isNotEmpty
        ? configured.type
        : runtimeType;
    final protocol = switch (type.toLowerCase()) {
      'static' || 'proxy' => '',
      'ss' || 'shadowsocks' => 'Shadowsocks',
      'ssr' => 'ShadowsocksR',
      'vless' => 'VLESS',
      'vmess' => 'VMess',
      'trojan' => 'Trojan',
      'hysteria' => 'Hysteria',
      'hysteria2' || 'hy2' => 'Hysteria2',
      'wireguard' || 'wg' => 'WireGuard',
      'anytls' => 'AnyTLS',
      'juicity' => 'Juicity',
      'openvpn' => 'OpenVPN',
      'tuic' || 'http' || 'https' || 'socks5' || 'ssh' || 'masque' =>
        type.toUpperCase(),
      _ => type,
    };
    return ProxyNode(
      id: tag,
      country: '',
      flag: '•',
      name: tag,
      protocol: protocol,
      transport: configured?.transport ?? '',
      latency: delay > 0 ? delay : null,
    );
  }

  void _onGroups(List<ClientGroup> groups) {
    if (_groupEventSuspensions > 0) return;
    final populated = groups.where((group) => group.items?.isNotEmpty ?? false);
    final activeGroup = populated.where((g) => g.tag == _activeGroupTag).firstOrNull ??
        populated.where((g) => g.selectable).firstOrNull;
    if (activeGroup == null) return;
    if (_activeGroupTag != activeGroup.tag) {
      _selectionSeq++;
      _cancelNodeTests();
      _kernelLatencies.clear();
    }
    _activeGroupTag = activeGroup.tag;
    final previousTargets = Map<String, String>.of(_autoTargets);
    _autoTargets.clear();
    for (final group in populated) {
      if (group.type != 'url-test') continue;
      _autoGroups.add(group.tag);
      if (group.selected.isNotEmpty && group.selected != group.tag) {
        _autoTargets[group.tag] = group.selected;
      }
    }
    // 首次轮询可能先于 started 到达，此时还需将用户预选的节点应用到内核。
    final keepSelection = _phase == ConnectionPhase.connecting &&
        activeGroup.items!.any((item) => item.tag == _selectedNodeId);
    final nextSelection = keepSelection ? _selectedNodeId : activeGroup.selected;
    final signature = _groupSignature(activeGroup, nextSelection);
    if (signature == _groupsSignature && nextSelection == _selectedNodeId) {
      // Auto can switch exits without changing the parent selector.
      if (!mapEquals(previousTargets, _autoTargets)) notifyListeners();
      return;
    }

    _groupsSignature = signature;
    _selectedNodeId = nextSelection;
    _nodes
      ..clear()
      ..addAll(activeGroup.items!.map((item) => _proxyNode(
        item.tag,
        runtimeType: item.type,
        delay: item.urlTestDelay,
      )));
    notifyListeners();
  }

  /// 策略组轮询的指纹：分组、成员顺序、当前选中项与延迟任一变化才推送。
  static String _groupSignature(ClientGroup group, String? selected) {
    final items = group.items ?? const <ClientGroupItem>[];
    return [
      group.tag,
      group.type,
      selected ?? '',
      for (final item in items) '${item.tag}|${item.type}|${item.urlTestDelay}',
    ].join('\u0000');
  }

  void _onClashMode(ClientClashMode mode) {
    _lastKernelMode = _modeFromPlugin(mode.currentMode);
    if (_modeEventSuspensions > 0) return;
    if (_mode == _lastKernelMode) return;
    _mode = _lastKernelMode!;
    notifyListeners();
  }

  static const _logBatchDelay = Duration(milliseconds: 250);

  void _onLogs(List<ClientLog> entries) {
    if (entries.isEmpty) return;
    _pendingLogs.addAll(entries.map((log) => ClientLog(
      level: log.level, message: _sanitizeLog(log.message),
    )));
    // 内核建连时日志会成串到达，合并成一批再入环形缓冲。
    _logFlush ??= Timer(_logBatchDelay, _flushLogs);
  }

  void _flushLogs() {
    _logFlush?.cancel();
    _logFlush = null;
    if (_pendingLogs.isEmpty) return;
    _logs.addAll(_pendingLogs);
    _pendingLogs.clear();
    if (_logs.length > _maxRetainedLogs) {
      _logs.removeRange(0, _logs.length - _maxRetainedLogs);
    }
    _logNotifier.value = List.unmodifiable(_logs);
  }

  ProxyMode _modeFromPlugin(String value) => switch (value.toLowerCase()) {
    'global' => ProxyMode.global,
    'direct' => ProxyMode.direct,
    _ => ProxyMode.rule,
  };

  /// 打开 app 时静默刷新超过时限未更新的订阅。
  Future<void> _refreshStaleSubscriptions() async {
    final settings = AppSettings();
    if (settings.subscriptionUpdatesOnWifiOnly &&
        !await _deviceService.isWifiConnection()) {
      settings.lastSubscriptionUpdateError = '等待 Wi-Fi 后自动更新';
      notifyListeners();
      return;
    }
    final staleBefore = DateTime.now().subtract(
      Duration(hours: settings.subscriptionStaleHours),
    );
    for (final item in List.of(_profiles)) {
      if (item.updatedAt.isAfter(staleBefore)) continue;
      await refreshSubscription(item.id, automatic: true);
    }
  }

  void _onNativeError(Object error, StackTrace stackTrace) {
    _lastError = '内核服务异常：$error';
    _scheduleReconnect();
    _feedback = '内核服务异常：$error';
    notifyListeners();
  }

  void _scheduleReconnect() {
    if (!_connectionRequested ||
        _reconnectAttempt >= _reconnectDelays.length ||
        !AppSettings().autoReconnect ||
        !hasSubscription ||
        _reconnectTimer?.isActive == true) {
      return;
    }
    final delay = _reconnectDelays[_reconnectAttempt];
    _reconnectAttempt++;
    _reconnectTimer = Timer(delay, _attemptReconnect);
  }

  Future<void> _attemptReconnect() async {
    if (isTransitioning || isConnected || _disposed) return;
    if (!_connectionRequested || !AppSettings().autoReconnect) return;
    final attempt = ++_connectionAttempt;
    _startupTime..reset()..start();
    _phase = ConnectionPhase.connecting;
    notifyListeners();
    try {
      await _service.startVpn(
        preselectedGroup: _activeGroupTag,
        preselectedNode: _selectedNodeId,
      );
    } catch (error) {
      if (_disposed || attempt != _connectionAttempt) return;
      _phase = ConnectionPhase.error;
      _lastError = _connectionError(error);
      if (_canRetryConnectionError(error)) {
        _scheduleReconnect();
      } else {
        _cancelReconnect();
        _connectionRequested = false;
        AppSettings().connectionRequested = false;
      }
      notifyListeners();
    }
  }

  void onNetworkRestored() {
    if (!_connectionRequested ||
        !AppSettings().autoReconnect ||
        !hasSubscription ||
        isConnected || isTransitioning) {
      return;
    }
    _cancelReconnect();
    _reconnectAttempt = 0;
    unawaited(_attemptReconnect());
  }

  void _cancelReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  void _reloadProfiles() {
    final selectedId = _service.selectedProfile?.id.toString();
    _profiles
      ..clear()
      ..addAll(
        _service.profiles.map(
          (profile) => SubscriptionItem(
            id: profile.id.toString(),
            name: profile.name,
            url: profile.typed.subscribeUrl ?? '',
            updatedAt: DateTime.fromMillisecondsSinceEpoch(
              profile.typed.lastUpdated,
            ),
            nodeCount: profile.outboundsCount ?? 0,
            uploadBytes: profile.userInfo?.upload,
            downloadBytes: profile.userInfo?.download,
            totalBytes: profile.userInfo?.total,
            expireAt: profile.userInfo?.expire == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(
                    profile.userInfo!.expire! * 1000,
                  ),
          ),
        ),
      );
    _activeSubscriptionId = _findProfile(selectedId)?.id;
  }

  Future<void> _loadConfiguredNodes() async {
    final seq = ++_nodeLoadSeq;
    _groupsSignature = null;
    _configuredNodes.clear();
    _cancelNodeTests();
    _selectionSeq++;
    _autoTargets.clear();
    _kernelLatencies.clear();
    final id = _activeSubscriptionId;
    final profile = _service.profiles
        .where((item) => item.id.toString() == id)
        .firstOrNull;
    if (id != _latencyProfileId) {
      _autoGroups.clear();
      _tcpLatencies.clear();
      _endpoints.clear();
      _nodes.clear();
      _activeGroupTag = null;
      _selectedNodeId = null;
      _latencyProfileId = id;
    }
    if (profile == null) {
      _activeGroupTag = null;
      _selectedNodeId = null;
      _nodes.clear();
      return;
    }
    final previousSelection = _selectedNodeId;
    final group = await _service.configuredNodeGroup(profile);
    // 期间又发起了新的载入（快速连续切换订阅），丢弃本次结果。
    if (seq != _nodeLoadSeq) return;
    if (group == null) {
      _activeGroupTag = null;
      _selectedNodeId = null;
      _nodes.clear();
      _endpoints.clear();
      _tcpLatencies.clear();
      _autoGroups.clear();
      return;
    }
    _activeGroupTag = group.tag;
    _autoGroups
      ..clear()
      ..addAll(group.autoGroups);
    final previousEndpoints = Map.of(_endpoints);
    _endpoints.clear();
    for (final node in group.nodes) {
      _configuredNodes[node.tag] = node;
      if (node.server != null && node.serverPort != null) {
        _endpoints[node.tag] = (host: node.server!, port: node.serverPort!);
      }
    }
    _tcpLatencies.removeWhere((tag, _) =>
        !_endpoints.containsKey(tag) || _endpoints[tag] != previousEndpoints[tag]);
    _nodes
      ..clear()
      ..addAll(group.nodes.map((node) => _proxyNode(node.tag)));
    _selectedNodeId = _nodes.any((item) => item.id == previousSelection)
        ? previousSelection
        : (_nodes.any((item) => item.id == group.selected)
              ? group.selected
              : _nodes.firstOrNull?.id);
  }

  /// 内核启动 / 重载后的模式来自 default_mode 或 cache.db 恢复值（可能是
  /// 上次连接留下的旧模式），未必等于用户偏好，这里统一推送一次偏好模式。
  Future<void> _applyModeToRunningService() async {
    _modeEventSuspensions++;
    try {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (_disposed || !isConnected) return;
      // A user or the authenticated site may have changed the preference
      // while the controller was starting. Never replay the old mode.
      final preferred = _modeFromPlugin(_service.preferredMode);
      await _service.setMode(_pluginMode(preferred), connected: true);
      _mode = preferred;
    } catch (error) {
      // 推送失败（如订阅配置不含对应 clash_mode 规则）时回退到内核实况。
      _mode = _lastKernelMode ?? _mode;
      _feedback = _modeError(error, _modeFromPlugin(_service.preferredMode));
    } finally {
      _modeEventSuspensions--;
      notifyListeners();
    }
  }

  SubscriptionItem? _findProfile(String? id) {
    for (final item in _profiles) {
      if (item.id == id) return item;
    }
    return null;
  }

  ProxyNode? _findNode(String? id) {
    for (final item in _nodes) {
      if (item.id == id) return item;
    }
    return null;
  }

  Future<void> _runWithFeedback(
    Future<void> Function() action, {
    required String failurePrefix,
  }) async {
    try {
      await action();
    } catch (error) {
      _feedback = '$failurePrefix：$error';
    }
    notifyListeners();
  }

  void _startTimer() {
    // 没有原生时钟时用单调秒表兜底，前后台切换不会把在线时长清零。
    if (_timerWatch == null) {
      _timerBase = _connectedFor;
      _timerWatch = Stopwatch()..start();
    }
    _connectedFor = _timerElapsed();
    _connectedForNotifier.value = _connectedFor;
    _runClockTicker();
  }

  /// 秒级时钟只在连接期间的前台跑，且只驱动时钟控件。
  void _runClockTicker() {
    if (!_foreground || !_tunnelActive || _connectionTimer != null) return;
    _connectionTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _tickConnectedFor(_timerElapsed());
    });
  }

  /// 原生隧道时钟优先，但只接受向前的结果：后台暂停秒级刷新期间原生值
  /// 可能滞后，用单调秒表的读数兜住，回前台时钟不会倒退。
  Duration _timerElapsed() {
    final fallback = _timerBase + (_timerWatch?.elapsed ?? Duration.zero);
    final native = _tunnelElapsed();
    return native != null && native > fallback ? native : fallback;
  }

  Duration? _tunnelElapsed() {
    final source = _service;
    return source is TunnelClock ? (source as TunnelClock).tunnelElapsed : null;
  }

  /// 在线时长只驱动时钟控件，不 notifyListeners（否则整个首页每秒重建）。
  void _tickConnectedFor(Duration value) {
    if (value == _connectedFor) return;
    _connectedFor = value;
    if (_foreground) _connectedForNotifier.value = value;
  }

  void _stopConnectionTimer() {
    _connectionTimer?.cancel();
    _connectionTimer = null;
    _timerWatch?.stop();
    _timerWatch = null;
    _timerBase = Duration.zero;
    _connectedFor = Duration.zero;
    _connectedForNotifier.value = Duration.zero;
  }

  /// 前后台切换：后台停掉秒级时钟、状态与策略组轮询，回到前台立即补偿一次。
  void setAppForeground(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    _service.setAppForeground(foreground);
    if (foreground) {
      // 回来后立刻补齐后台期间错过的时钟与日志批。
      if (_timerWatch != null) {
        _tickConnectedFor(_timerElapsed());
        _connectedForNotifier.value = _connectedFor;
        _runClockTicker();
      }
      _flushLogs();
    } else {
      _connectionTimer?.cancel();
      _connectionTimer = null;
    }
  }

  String _pluginMode(ProxyMode mode) => mode.name;

  String _modeLabel(ProxyMode mode) => switch (mode) {
    ProxyMode.rule => '规则',
    ProxyMode.global => '全局',
    ProxyMode.direct => '直连',
  };

  String _modeError(Object error, ProxyMode mode) {
    if (error is PlatformException && error.code == 'INVALID_CLASH_MODE') {
      return '当前订阅配置不支持「${_modeLabel(mode)}」模式';
    }
    return '切换模式失败：$error';
  }

  String _connectionError(Object error) {
    if (error is PlatformException && error.code == _jniMismatch) return _jniMessage;
    final text = error.toString();
    if (text.contains('VPN_PERMISSION_DENIED')) return 'VPN 授权被拒绝';
    return '连接失败：$text';
  }

  String _configurationError(Object error) {
    if (error is PlatformException) return error.message ?? error.code;
    return error.toString();
  }

  bool _canRetryConnectionError(Object error) =>
      error is! TimeoutException &&
      !(error is PlatformException && error.code == _jniMismatch) &&
      !error.toString().contains('VPN_PERMISSION_DENIED') &&
      !error.toString().contains('VPN_START_CANCELLED') &&
      !error.toString().contains('VPN 启动超时');

  String _logLevelName(int level) => switch (level) {
    0 => 'panic',
    1 => 'fatal',
    2 => 'error',
    3 => 'warn',
    4 => 'info',
    5 => 'debug',
    _ => 'trace',
  };

  static final _credential = RegExp(
    r'''\b(authorization|auth_data|cookie|token|secret|password|passwd|uuid|private[-_]key|subscribe_url)\b["']?\s*[:=]|\bbearer\s+''',
    caseSensitive: false,
  );
  static final _url = RegExp(r'[a-z][a-z0-9+.-]*://\S+', caseSensitive: false);

  String _sanitizeLog(String message) {
    // Drop the entire entry, including wrapped headers and quoted values.
    if (_credential.hasMatch(message)) return '<已隐藏敏感内容>';
    return message.replaceAll(_url, '<url>');
  }

  /// 挂起的异步任务（IP 检测、模式推送等）可能在 dispose 后才完成，
  /// 静默丢弃它们的通知，避免 use-after-dispose 断言。
  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _logFlush?.cancel();
    _logFlush = null;
    _logNotifier.dispose();
    _connectedForNotifier.dispose();
    _connectionTimer?.cancel();
    _reconnectTimer?.cancel();
    _cancelNodeTests();
    _selectionSeq++;
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    super.dispose();
  }
}
