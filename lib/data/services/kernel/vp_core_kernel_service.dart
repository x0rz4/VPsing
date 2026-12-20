import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../../../core/kernel/kernel_capabilities.dart';
import '../../../core/kernel/kernel_models.dart';
import '../../../core/kernel/kernel_service.dart';
import '../../../core/kernel/vpn_controller.dart';
import '../../models/profile_models.dart';
import '../../storage/profile_store.dart';
import '../advanced_network_settings.dart';
import '../advanced_network_settings_validator.dart';
import '../app_settings.dart';
import '../per_app_proxy_service.dart';
import '../platform_settings_service.dart';
import '../rule_set_service.dart';
import '../local_rule_pack.dart';
import '../subscription_parser.dart';
import 'clash_config_builder.dart';
import 'kernel_config_models.dart';
import 'singbox_to_clash.dart';
import 'vpcore_api.dart';
import 'vpcore_api_client.dart';
import 'vpcore_vpn_controller.dart';

/// vp_core 的控制器返回 Clash 风格类型名（Selector/URLTest），
/// 客户端内部统一使用小写连字符形式。
String normalizeVpCoreGroupType(String type) {
  const aliases = {
    'selector': 'select',
    'urltest': 'url-test',
    'loadbalance': 'load-balance',
  };
  final lower = type.toLowerCase();
  return aliases[lower] ?? lower;
}

class KernelSubscriptionException implements Exception {
  const KernelSubscriptionException(this.message);

  final String message;

  @override
  String toString() => message;
}

class KernelConfigException implements Exception {
  const KernelConfigException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// vp_core 后端。宿主 VpnService 通过 [VpnController] 注入，便于测试与
/// 后续 Android 实现替换。
class VpCoreKernelService implements KernelService, TunnelClock {
  VpCoreKernelService({
    required VpnController controller,
    ProfileStore? profiles,
    PlatformSettingsService? platformSettings,
    PerAppProxyService? perAppProxy,
    AppSettings? settings,
    VpCoreApi Function(int port, String secret)? apiFactory,
    Future<int> Function()? allocatePort,
    Future<Map<String, String>> Function()? ruleSetPaths,
    RuleSetService? ruleSets,
  }) : _controller = controller,
       _profiles = profiles ?? ProfileStore(),
       _platformSettings = platformSettings ?? PlatformSettingsService(),
       _perApp = perAppProxy ?? PerAppProxyService(),
       _settings = settings ?? AppSettings(),
       _apiFactory =
           apiFactory ??
           ((port, secret) => VpCoreApiClient(port: port, secret: secret)),
       _allocatePort = allocatePort ?? _freeLoopbackPort,
       _ruleSetPathsProvider = ruleSetPaths,
       _ruleSets = ruleSets {
    _controllerSubscription = _controller.stateStream.listen(
      _onControllerState,
    );
  }

  final VpnController _controller;
  final ProfileStore _profiles;
  final PlatformSettingsService _platformSettings;
  final PerAppProxyService _perApp;
  final AppSettings _settings;
  final VpCoreApi Function(int port, String secret) _apiFactory;
  final Future<int> Function() _allocatePort;
  final Future<Map<String, String>> Function()? _ruleSetPathsProvider;
  final RuleSetService? _ruleSets;

  late final StreamSubscription<VpnControllerState> _controllerSubscription;
  StreamSubscription<VpCoreLogEntry>? _logSubscription;
  StreamSubscription<TrafficSample>? _trafficSubscription;
  Timer? _trafficRetry;
  Timer? _groupTimer;
  Timer? _modeTimer;
  bool _foreground = true;
  bool _logDetail = false;
  bool _pipelineActive = false;
  Timer? _configsInFlight;
  VpCoreApi? _api;
  int? _runningApiPort;
  int? _runningMixedPort;
  _RuntimePlan? _plan;
  String? _planKey;
  /// 当前活的 VpnService 用的那份 Builder 参数签名。用来判断本次设置变更
  /// 到底能不能走内核热重载，还是必须重建 TUN。
  String? _tunnelSignatureOfActive;
  VpnLaunchOptions? _activeOptions;
  Future<void> _lifecycle = Future.value();

  // Serialize only configuration / tunnel changes, not long-running URL tests.
  Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _lifecycle.then((_) => action());
    _lifecycle = result.then<void>((_) {}, onError: (Object error, StackTrace stack) {});
    return result;
  }

  String? _selectedGroupTag;
  String? _selectedNodeTag;
  String? _lastMode;
  bool _restarting = false;
  bool _startingUp = false;
  int _startRevision = 0;
  String _stage = '';
  String lastStartupFailureStage = '';
  String get startupTiming {
    final controller = _controller;
    return controller is VpCoreVpnController ? controller.startupTiming : '';
  }
  // The launch plan is discarded when the running controller is bound.
  // Native counts also survive a Flutter restart with the tunnel still active.
  int? get remoteRuleCount => switch (_controller) {
    VpCoreVpnController c => c.remoteRuleCount ?? _plan?.remoteRuleCount,
    _ => _plan?.remoteRuleCount,
  };
  String get ruleTiming {
    final controller = _controller;
    return controller is VpCoreVpnController ? controller.ruleTiming : '';
  }
  int? get remoteGeoCount => switch (_controller) {
    VpCoreVpnController c => c.remoteGeoCount ?? _plan?.remoteGeoCount,
    _ => _plan?.remoteGeoCount,
  };
  String get startupStage {
    final controller = _controller;
    if (controller is VpCoreVpnController && controller.startupStage.isNotEmpty) {
      return controller.startupStage;
    }
    return _stage;
  }
  String? _lastVersion;
  bool _initialized = false;
  bool _pollingGroups = false;
  final List<String> _warnings = [];

  final _stateController = StreamController<ProxyState>.broadcast();
  final _groupController = StreamController<List<ClientGroup>>.broadcast();
  final _modeController = StreamController<ClientClashMode>.broadcast();
  final _logController = StreamController<List<ClientLog>>.broadcast();
  final _trafficController = StreamController<TrafficSample>.broadcast();
  final _dataPlaneController =
      StreamController<KernelDataPlaneStatus>.broadcast();
  KernelDataPlaneStatus? _lastDataPlane;

  Stream<TrafficSample> get liveTraffic => switch (_controller) {
    VpCoreVpnController c => c.liveTraffic,
    _ => _trafficController.stream,
  };

  @override
  Duration? get tunnelElapsed {
    final controller = _controller;
    return controller is TunnelClock
        ? (controller as TunnelClock).tunnelElapsed
        : null;
  }

  @override
  bool get isInitialized => _initialized;

  @override
  List<String> get initializationWarnings => List.unmodifiable(_warnings);

  @override
  KernelCapabilities get capabilities => KernelCapabilities.vpCore;

  @override
  Stream<ProxyState> get proxyStateStream => _stateController.stream;

  @override
  Stream<List<ClientGroup>> get groupStream => _groupController.stream;

  @override
  Stream<ClientClashMode> get clashModeStream => _modeController.stream;

  @override
  Stream<List<ClientLog>> get logStream => _logController.stream;

  @override
  Stream<KernelDataPlaneStatus> get dataPlaneStream =>
      _dataPlaneController.stream;

  @override
  List<Profile> get profiles => _profiles.getProfiles();

  @override
  Profile? get selectedProfile => _profiles.getSelectedProfile();

  @override
  PlatformSettingsService get platformSettings => _platformSettings;

  @override
  int? get localProxyPort =>
      _controller.state == VpnControllerState.started ? _runningMixedPort : null;

  @override
  ProxyState get vpnState => _state(_controller.state);

  bool get permissionRevoked =>
      _controller is VpCoreVpnController && _controller.permissionRevoked;

  @override
  String get preferredMode => _settings.clashMode;

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    if (_ruleSets != null) {
      try {
        await _ruleSets.ensureInstalled();
      } catch (error) {
        _addWarning('规则集释放失败：$error');
      }
    }
    await _restoreCore();
    if (_api != null && _controller.state == VpnControllerState.started) {
      _startPipelines();
    }
    _initialized = true;
  }

  /// Flutter can be recreated while either or both Android services survive.
  Future<void> _restoreCore() async {
    final core = await _controller.refreshCore();
    if (core == null || _controller.state != VpnControllerState.started) {
      _stopPipelines();
      _closeApi();
    } else if (_api == null || core.apiPort != _runningApiPort ||
        core.mixedPort != _runningMixedPort) {
      _closeApi();
      _bindApi(core.apiPort, core.mixedPort, _settings.clashApiSecret);
    }
  }

  void _bindApi(int port, int mixedPort, String secret) {
    _api = _apiFactory(port, secret);
    _runningApiPort = port;
    _runningMixedPort = mixedPort;
  }

  @override
  Future<Profile> importSubscription({
    required Uri url,
    required String name,
    String? userAgent,
  }) async {
    final response = await _fetchSubscription(url, userAgent: userAgent);
    return _storeSource(
      body: response.body,
      source: url,
      isLocal: false,
      name: name,
      headers: response.headers,
    );
  }

  @override
  Future<Profile> importFile({required File file, required String name}) async {
    final body = await file.readAsString();
    return _storeSource(
      body: body,
      source: Uri.file(file.path),
      isLocal: true,
      name: name,
    );
  }

  @override
  Future<Profile> refreshProfile(Profile profile) async {
    final userAgent = _settings.subscriptionUserAgentFor(profile.id);
    final link = Uri.tryParse(profile.typed.subscribeUrl ?? '');
    if (link != null && (link.scheme == 'http' || link.scheme == 'https')) {
      final response = await _fetchSubscription(link, userAgent: userAgent);
      return _storeSource(
        body: response.body,
        source: link,
        isLocal: false,
        name: profile.name,
        headers: response.headers,
        existingId: profile.id,
      );
    }
    final file = File(profile.typed.path);
    if (!await file.exists()) {
      throw const KernelSubscriptionException('订阅源文件不存在，请重新导入');
    }
    return _storeSource(
      body: await file.readAsString(),
      source: Uri.file(file.path),
      isLocal: true,
      name: profile.name,
      existingId: profile.id,
    );
  }

  @override
  Future<Profile> updateProfile(
    Profile profile, {
    required String name,
    required Uri url,
    String? userAgent,
  }) async {
    profile.name = name;
    profile.typed.subscribeUrl = url.toString();
    _profiles.saveProfile(profile);
    return refreshProfile(profile);
  }

  @override
  Future<void> selectProfile(int id) async {
    final profile = _profiles.getProfile(id);
    if (profile == null) {
      throw StateError('找不到订阅配置');
    }
    _profiles.setSelectedProfile(id);
  }

  @override
  Future<void> deleteProfile(int id) async {
    _profiles.deleteProfile(id);
  }

  @override
  Future<void> startVpn({String? preselectedGroup, String? preselectedNode}) {
    final revision = _startRevision;
    if (preselectedGroup != null && preselectedNode != null) {
      _selectedGroupTag = preselectedGroup;
      _selectedNodeTag = preselectedNode;
    }
    return _exclusive(() => _startVpn(revision));
  }

  Future<void> _startVpn(int revision) async {
    if (revision != _startRevision) return;
    _startingUp = true;
    lastStartupFailureStage = '';
    _stateController.add(ProxyState.starting);
    try {
      _stage = '读取内核状态';
      await _restoreCore();
      if (revision != _startRevision) return;
      if (_controller.state == VpnControllerState.started) {
        if (_api == null) await _restoreCore();
        if (revision != _startRevision) return;
        if (_api == null) throw StateError('VPN 内核运行中但控制器未就绪');
        if (!_pipelineActive) _startPipelines();
        _stateController.add(ProxyState.started);
        return;
      }
      _checkTunnelSettings();
      _stage = '准备和校验配置';
      final plan = await _prepareCore();
      if (revision != _startRevision) return;
      _stage = '等待 VPN 授权或服务启动';
      await _controller.start(plan.options);
      if (revision != _startRevision) return;
      // The launch config already sets mode. AppState reconciles subsequent
      // changes after the ready event without delaying the UI on PATCH /configs.
      _stage = '确认隧道状态';
      _closeApi();
      _bindApi(plan.apiPort, plan.options.mixedPort, plan.apiSecret);
      if (_controller.state != VpnControllerState.started) {
        throw StateError('确认连接时 VPN 已停止');
      }
      // 预选节点写进了运行配置，这里确认内核真的选中了它；订阅已无该节点时
      // 回退到内核默认选择，避免 UI 与实况不一致。
      await _confirmPreselectedOutbound();
      if (revision != _startRevision) return;
      _tunnelSignatureOfActive = _tunnelSignature(plan);
      _activeOptions = plan.options;
      _startPipelines();
      _stateController.add(ProxyState.started);
    } catch (error) {
      if (revision != _startRevision) return;
      lastStartupFailureStage = startupStage;
      _closeApi();
      _stateController.add(_controller.state == VpnControllerState.started
          ? ProxyState.started
          : ProxyState.stopped);
      rethrow;
    } finally {
      _startingUp = false;
      _stage = '';
    }
  }

  void _checkTunnelSettings() {
    if (_perApp.mode == PerAppProxyMode.include && _perApp.selectedPackages.isEmpty) {
      throw const KernelConfigException('分应用代理为“仅代理所选应用”，但尚未选择任何应用');
    }
  }

  /// 启动后确认策略组的实际选中项：运行配置里的 `default` 让内核建组即选中，
  /// 仅在仍有效的预选节点与内核实况不一致时补选。
  Future<void> _confirmPreselectedOutbound() async {
    final group = _selectedGroupTag;
    final node = _selectedNodeTag;
    final api = _api;
    if (group == null || node == null || api == null) return;
    try {
      final current = await api.getProxies();
      final selected = _asMap(_asMap(current['proxies'])?[group]);
      final actual = _string(selected?['now']);
      if (actual == null || actual == node) return;
      if (_strings(selected?['all']).contains(node)) {
        await api.selectProxy(group, node);
        return;
      }
      // 配置里的节点在订阅更新后可能已经不存在，回读到的才是实况
      _selectedNodeTag = actual;
    } catch (error) {
      _addWarning('确认预选节点失败：$error');
    }
  }

  // Host-only settings are included so every VPN start uses the matching
  // per-app list, DNS policy, MTU and system proxy options.
  String _configurationKey(Profile p) => jsonEncode([
    p.id, p.typed.path, p.typed.lastUpdated, p.name, _settings.clashMode,
    _settings.advancedNetworkSettings.toJson(), _settings.testUrl,
    _settings.urlTestInterval, _settings.urlTestTolerance, _settings.logLevel,
    _settings.ruleSetUpdatedAt, _settings.clashApiSecret,
    _perApp.mode.name, _perApp.selectedPackages,
    _platformSettings.systemHttpProxyEnabled, _platformSettings.dynamicNotificationEnabled,
    // 预选节点写进运行配置，换了节点就必须重建计划
    _selectedGroupTag, _selectedNodeTag,
  ]);

  Future<_RuntimePlan> _prepareCore() async {
    final profile = selectedProfile;
    if (profile == null) throw const KernelConfigException('请先导入订阅');
    final key = _configurationKey(profile);
    final cached = _plan;
    if (cached != null && key == _planKey) {
      if (!await File(cached.options.configPath).exists()) {
        await _activate(cached, key);
      }
      return cached;
    }
    final plan = await _buildRuntime(profile);
    await _validate(plan);
    await _activate(plan, key);
    return plan;
  }

  Future<void> _validate(_RuntimePlan plan) async {
    final validation = await _controller.validate(plan.json);
    if (validation != null) {
      throw KernelConfigException(validation);
    }
  }

  Future<void> _activate(_RuntimePlan plan, String key) async {
    await _writeAtomic(File(plan.options.configPath), plan.json);
    _plan = plan;
    _planKey = key;
  }

  @override
  Future<void> stopVpn() {
    _startRevision++;
    // Do not queue cancellation behind the very permission/start reply it cancels.
    if (_startingUp) {
      final stopping = _stopVpn();
      // Subsequent configuration changes must wait for both operations.
      _lifecycle = Future.wait<void>([_lifecycle, stopping])
          .then<void>((_) {}, onError: (Object error, StackTrace stack) {});
      return stopping;
    }
    return _exclusive(_stopVpn);
  }

  Future<void> _stopVpn() async {
    _restarting = true;
    try {
      await _controller.stop();
      _stopPipelines();
      _closeApi();
      _stateController.add(ProxyState.stopped);
    } finally {
      _restarting = false;
    }
  }

  /// 需要重建 Android TUN 才能生效的设置（`VpnService.Builder` 的入参）。
  ///
  /// 这些字段写进的是 VpnService 的 Builder 调用，内核热重载改不了：
  /// 只有它们变了才值得停内核、释放 TUN、重建 VPN。
  String _tunnelSignature(_RuntimePlan plan) => jsonEncode([
    plan.options.mtu,
    plan.options.addresses,
    plan.options.routes,
    plan.options.excludedRoutes,
    plan.options.dnsServers,
    plan.options.ipv6,
    plan.options.perAppMode,
    plan.options.perAppPackages,
    plan.options.systemHttpProxyEnabled,
    plan.options.dynamicNotification,
    plan.options.profileName,
  ]);

  @override
  Future<void> reloadService() => _reload(forceCore: false);

  Future<void> _reload({required bool forceCore}) => _exclusive(() async {
    await _restoreCore();
    final profile = selectedProfile;
    if (profile == null) return;
    final key = _configurationKey(profile);
    final plan = await _buildRuntime(profile);
    await _validate(plan);
    final connected = _controller.state == VpnControllerState.started;
    if (!connected) {
      await _activate(plan, key);
      return;
    }
    _checkTunnelSettings();

    // Only reuse the active session within the same profile and controller.
    final hotOk = !forceCore &&
        _activeOptions?.configPath == plan.options.configPath &&
        _activeOptions?.apiSecret == plan.apiSecret &&
        _tunnelSignature(plan) == _tunnelSignatureOfActive &&
        await _hotReload(plan, key);
    if (hotOk) return;

    _restarting = true;
    try {
      _stopPipelines();
      await _controller.stop();
      _closeApi();
      await _activate(plan, key);
      await _controller.start(plan.options);
      _bindApi(plan.apiPort, plan.options.mixedPort, plan.apiSecret);
      _tunnelSignatureOfActive = _tunnelSignature(plan);
      _activeOptions = plan.options;
      await _api!.setMode(_settings.clashMode);

      final group = _selectedGroupTag;
      var node = _selectedNodeTag;
      if (group != null && node != null) {
        try {
          await _api!.selectProxy(group, node);
          _selectedNodeTag = node;
        } catch (error) {
          _addWarning('重载后恢复节点失败：$error');
        }
      }
      _startPipelines();
      await _pollGroups();
      if (group != null && node != null) {
        final current = await _api!.getProxies();
        final selected = _asMap(_asMap(current['proxies'])?[group]);
        final actual = _string(selected?['now']);
        if (actual != null) node = actual;
        _selectedNodeTag = node;
        await _pollGroups();
      }
      await _pollMode();
      _stateController.add(ProxyState.started);
    } catch (error) {
      _closeApi();
      _stateController.add(vpnState);
      rethrow;
    } finally {
      _restarting = false;
    }
  });

  /// 返回 false 表示内核要求重建 TUN；失败时回滚原配置并抛出。
  Future<bool> _hotReload(_RuntimePlan plan, String key) async {
    final api = _api;
    if (api == null) throw const KernelConfigException('控制器不可用');
    final file = File(plan.options.configPath);
    String? previous;
    var published = false;
    try {
      previous = await file.readAsString();
      await _writeAtomic(file, plan.json);

      late List<String> restartFields;
      try {
        restartFields = await api.reloadConfig(file.path);
      } catch (_) {
        // 回复可能在内核提交后才丢失；只有 revision 证明本次配置已生效才继续。
        Map<String, dynamic>? status;
        try {
          status = await api.getConfigs().timeout(const Duration(seconds: 3));
        } catch (_) {}
        if (status == null || status['runtime_revision'] != plan.revision) {
          final message = status == null
              ? '无法确认热重载结果，未重启 VPN，请检查连接后重试'
              : '内核热重载失败，未确认新配置生效，已保留 VPN';
          _addWarning(message);
          throw KernelConfigException(message);
        }
        restartFields = _strings(status['restart_required_fields']);
      }
      published = true;
      if (restartFields.isNotEmpty) {
        _addWarning('热重载需要重启内核：${restartFields.join('、')}');
        return false;
      }
      _plan = plan;
      _planKey = key;
      _warnings.clear();
    } finally {
      if (!published && previous != null) await _writeAtomic(file, previous);
    }
    await _confirmPreselectedOutbound();
    await _pollGroups();
    await _pollMode();
    return true;
  }

  @override
  Future<void> selectOutbound({
    required String groupTag,
    required String nodeTag,
  }) async {
    final api = _api;
    if (api == null) throw StateError('内核未连接');
    await api.selectProxy(groupTag, nodeTag);
    _selectedGroupTag = groupTag;
    _selectedNodeTag = nodeTag;
    await _pollGroups();
  }

  @override
  Future<Map<String, int>> testGroup(String groupTag) async {
    final api = await _healthCheckApi();
    final results = await api.testGroup(groupTag, url: _settings.testUrl);
    // 手动测速可能改变 URLTest 的 now，直接读取内核实际出口。
    if (identical(api, _api)) await _pollGroups();
    return results;
  }

  @override
  Future<Map<String, int>> testOutbounds(List<String> outboundTags) async =>
      (await _healthCheckApi()).testProxies(
        outboundTags,
        url: _settings.testUrl,
      );

  @override
  Future<int> testOutbound(String outboundTag) async =>
      (await _healthCheckApi()).testProxy(outboundTag, url: _settings.testUrl);

  Future<VpCoreApi> _healthCheckApi() => _exclusive(() async {
    await _restoreCore();
    if (_controller.state != VpnControllerState.started || _api == null) {
      throw StateError('请先连接 VPN 后进行内核测速');
    }
    return _api!;
  });

  @override
  Future<String> kernelVersion() async {
    final api = _api;
    if (api != null) {
      try {
        _lastVersion = await api.version();
      } catch (_) {
        // 未连接或控制器尚未就绪时返回上次值。
      }
    }
    final controller = _controller;
    if (api == null && controller is VpCoreVpnController) {
      final nativeVersion = await controller.kernelVersion();
      if (nativeVersion.isNotEmpty) return nativeVersion;
    }
    return _lastVersion ?? 'unknown';
  }

  @override
  Future<KernelDataPlaneStatus?> dataPlaneStatus() async {
    final api = await _exclusive(() async {
      await _restoreCore();
      return _api;
    });
    if (api == null) return null;
    try {
      return _dataPlaneFromConfigs(await api.getConfigs());
    } catch (error) {
      _addWarning('读取数据面状态失败：$error');
      return null;
    }
  }

  @override
  Future<KernelHealthStatus?> healthStatus() async {
    final api = await _exclusive(() async {
      await _restoreCore();
      return _api;
    });
    if (api == null) return null;
    try {
      return _healthFromConfigs(await api.getConfigs());
    } catch (error) {
      _addWarning('读取内核健康状态失败：$error');
      return null;
    }
  }

  @override
  Future<KernelBuildInfo?> kernelBuildInfo() async {
    final controller = _controller;
    if (controller is VpCoreVpnController) {
      // 先刷一次原生状态快照，拿最新的构建信息。
      try {
        await controller.kernelVersion();
      } catch (_) {
        // 未连接时退回上次读到的值。
      }
      final parsed = KernelBuildInfo.parse(controller.kernelBuildInfoRaw);
      if (parsed != null) return parsed;
    }
    // 控制器还没起来时，至少给出内核自己报的版本号。
    final version = _lastVersion;
    if (version == null || version.isEmpty) return null;
    return KernelBuildInfo(version: version, commit: 'unknown', build: 'unknown');
  }

  @override
  Future<KernelMaintenanceSnapshot?> maintenanceSnapshot() async {
    final api = await _exclusive(() async {
      await _restoreCore();
      return _api;
    });
    if (api == null) return null;
    final (memory, rules, providers, connections) = await (
      api.getMemory(),
      api.getRules(),
      api.getRuleProviders(),
      api.getConnections(),
    ).wait;
    final providerMap = _asMap(providers['providers']) ?? const {};
    return KernelMaintenanceSnapshot(
      memoryBytes: _int(memory['inuse']) ?? 0,
      rules: _mapList(rules['rules']),
      providers: providerMap.entries
          .map(
            (entry) => <String, dynamic>{
              'name': entry.key,
              ...?_asMap(entry.value),
            },
          )
          .toList(growable: false),
      connections: connections.connections,
      uploadBytes: connections.uploadTotal,
      downloadBytes: connections.downloadTotal,
    );
  }

  @override
  Future<void> flushDnsCache() async {
    final api = _api;
    if (api == null) throw StateError('vp_core 尚未连接');
    await api.flushDnsCache();
  }

  @override
  Future<void> flushFakeIpCache() async {
    final api = _api;
    if (api == null) throw StateError('vp_core 尚未连接');
    await api.flushFakeIpCache();
  }

  @override
  Future<List<String>> availableOutboundTags() async {
    final profile = selectedProfile;
    if (profile == null) return const [];
    try {
      final base = await _baseConfig(profile, await _ruleSetPaths());
      final tags = <String>{};
      for (final proxy in _mapList(base.config['proxies'])) {
        final name = _string(proxy['name']);
        if (name != null && name.isNotEmpty) tags.add(name);
      }
      for (final group in _mapList(base.config['proxy-groups'])) {
        final name = _string(group['name']);
        if (name != null && name.isNotEmpty) tags.add(name);
      }
      tags.addAll(const ['DIRECT', 'REJECT']);
      return tags.toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<void> setMode(String mode, {required bool connected}) async {
    _settings.clashMode = mode;
    if (_api != null) {
      await _exclusive(() async {
        await _restoreCore();
        await _api?.setMode(mode);
      });
    }
  }

  @override
  Future<void> updateRuleSets({required bool connected}) async {
    await _ruleSets?.update();
    if (connected || _api != null) await _reload(forceCore: true);
  }

  @override
  Future<void> updateAdvancedNetworkSettings(
    AdvancedNetworkSettings settings,
  ) async {
    const AdvancedNetworkSettingsValidator().validate(settings);
    _settings.advancedNetworkSettings = settings;
  }

  @override
  Future<bool> setSystemHttpProxyEnabled(bool enabled) async {
    _platformSettings.systemHttpProxyEnabled = enabled;
    return true;
  }

  // 到代理服务器的传输层。udp 开关通常只表示允许转发 UDP 流量，
  // 例如开启 UDP 的 VLESS WebSocket 仍使用 TCP 连接服务器。
  String _nodeTransport(Map<String, dynamic>? proxy) {
    if (proxy == null) return '';
    final type = _string(proxy['type'])?.toLowerCase();
    final network = _string(proxy['network'])?.toLowerCase();
    return switch (type) {
      'hysteria' || 'hysteria2' || 'hy2' || 'tuic' || 'juicity' ||
      'wireguard' || 'wg' || 'masque' => 'UDP',
      'ss' || 'shadowsocks' || 'ssr' || 'socks5' =>
        proxy['udp'] == true && proxy['udp-over-tcp'] != true ? 'TCP/UDP' : 'TCP',
      'vless' || 'vmess' || 'trojan' => network == 'quic' ? 'UDP' : 'TCP',
      'anytls' || 'snell' || 'ssh' || 'http' || 'https' || 'openvpn' ||
      'brook' || 'mieru' || 'naive' => 'TCP',
      _ => switch (network) {
        'tcp' => 'TCP',
        'udp' || 'quic' => 'UDP',
        _ => '',
      },
    };
  }

  @override
  Future<ConfiguredNodeGroup?> configuredNodeGroup(Profile profile) async {
    final base = await _baseConfig(profile, await _ruleSetPaths());
    final proxies = _mapList(base.config['proxies']);
    final groups = _mapList(base.config['proxy-groups']);
    final autoGroups = groups
        .where(
          (item) =>
              normalizeVpCoreGroupType(_string(item['type']) ?? '') ==
              'url-test',
        )
        .map((item) => _string(item['name']))
        .whereType<String>()
        .toSet();
    final byName = <String, Map<String, dynamic>>{};
    for (final proxy in proxies) {
      final name = _string(proxy['name']);
      if (name != null && name.isNotEmpty) byName[name] = proxy;
    }

    Map<String, dynamic> group;
    if (groups.isEmpty) {
      final names = proxies
          .map((proxy) => _string(proxy['name']))
          .whereType<String>()
          .where((name) => name.isNotEmpty)
          .toList(growable: false);
      if (names.isEmpty) return null;
      group = <String, dynamic>{
        'name': 'PROXY',
        'type': 'select',
        'proxies': names,
      };
    } else {
      var selected = <String, dynamic>{};
      for (final item in groups) {
        if (normalizeVpCoreGroupType(_string(item['type']) ?? '') == 'select' &&
            _strings(item['proxies']).isNotEmpty) {
          selected = item;
          break;
        }
      }
      if (selected.isEmpty) {
        selected = groups.firstWhere(
          (item) => _strings(item['proxies']).isNotEmpty,
          orElse: () => <String, dynamic>{},
        );
      }
      if (selected.isEmpty) return null;
      group = selected;
    }

    final members = _strings(group['proxies']);
    if (members.isEmpty) return null;
    return ConfiguredNodeGroup(
      tag: _string(group['name']) ?? '',
      autoGroups: autoGroups,
      selected: members.first,
      nodes: members
          .map((tag) {
            final proxy = byName[tag];
            return ConfiguredNode(
              tag: tag,
              type: _string(proxy?['type']) ?? '',
              transport: _nodeTransport(proxy),
              server: _string(proxy?['server']),
              serverPort: _int(proxy?['port']),
            );
          })
          .toList(growable: false),
    );
  }

  // ---------------------------------------------------------------------------
  // 配置构建
  // ---------------------------------------------------------------------------

  Future<_RuntimePlan> _buildRuntime(Profile profile) async {
    final dir = await _profiles.storageDirectory();
    final paths = await _ruleSetPaths();
    final base = await _baseConfig(profile, paths);
    final advanced = _settings.advancedNetworkSettings;
    _warnUnsupportedAdvancedOnVpCore(advanced);

    // 运行中的热重载必须复用原端口：控制器客户端仍连着旧 API，
    // 系统代理也仍指向旧 mixed 端口。
    final apiPort = _runningApiPort ?? await _allocatePort();
    var mixedPort = _runningMixedPort ?? await _allocatePort();
    if (mixedPort == apiPort) {
      mixedPort = await _allocatePort();
    }

    final options = KernelRuntimeOptions(
      apiPort: apiPort,
      apiSecret: _settings.clashApiSecret,
      mixedPort: mixedPort,
      mode: _settings.clashMode,
      logLevel: _settings.logLevel,
      testUrl: _settings.testUrl,
      urlTestInterval: _settings.urlTestInterval,
      urlTestTolerance: _settings.urlTestTolerance,
      ipv6: advanced.dnsStrategy.enablesIpv6,
      tunMtu: advanced.tunEnabled ? advanced.tunMtu : 1400,
      tunAddress: _tunAddress(advanced),
      tunPrefix: _tunPrefix(advanced),
      fakeIpRange: advanced.fakeIpRange,
      fakeIpFilter: advanced.fakeIpFilter,
      dnsHosts: advanced.dnsHosts,
      nameservers: _nameservers(advanced, base.config),
      fakeIpEnabled: advanced.dnsFakeIpEnabled,
      dnsCacheEnabled: advanced.dnsCacheEnabled,
      dnsIndependentCache: advanced.dnsIndependentCache,
      route: advanced.route,
      defaultOutboundGroup: _selectedGroupTag,
      defaultOutboundNode: _selectedNodeTag,
      dnsUpstreamOverrides: advanced.dnsMode == DnsOverrideMode.subscription
          ? null
          : parseDnsUpstreamOverrides(advanced.dnsUpstreamOverrides),
    );

    final enhanced = advanced.route.enabled && advanced.route.enhanced;
    final localFiles = enhanced
        ? await LocalRulePack.installed(await _profiles.storageDirectory())
        : const <String,String>{};
    final config = const ClashConfigBuilder().build(
      localFiles: localFiles,
      base: base.config,
      options: options,
      ruleSetPaths: paths,
      providerCacheDir: p.join(dir.path, 'rule_provider_cache'),
      onWarning: _addWarning,
    );
    final revision = DateTime.now().microsecondsSinceEpoch;
    // JNI GetStringUTFChars uses modified UTF-8. Escape UTF-16 surrogate
    // pairs in JSON so emoji in node names survive validation and reload.
    final json = jsonEncode({...config, 'runtime_revision': revision})
        .replaceAllMapped(RegExp(r'[\uD800-\uDFFF]'),
            (m) => '\\u${m[0]!.codeUnitAt(0).toRadixString(16)}');
    final file = await _profiles.runtimeConfig();
    final perApp = _perApp;
    return _RuntimePlan(
      revision: revision,
      json: json,
      remoteRuleCount: _asMap(config['rule-providers'])?.values
          .where((item) => _asMap(item)?['url'] != null).length ?? 0,
      remoteGeoCount: const ['geosite', 'geoip', 'asn'].where((name) =>
          config['$name-url'] != null || config['${name}_url'] != null).length,
      apiPort: apiPort,
      apiSecret: options.apiSecret,
      options: VpnLaunchOptions(
        configPath: file.path,
        apiPort: apiPort,
        apiSecret: options.apiSecret,
        mixedPort: mixedPort,
        mtu: options.tunMtu,
        addresses: advanced.tunEnabled && advanced.tunAddresses.isNotEmpty
            ? advanced.tunAddresses
            : const ['172.19.0.1/30'],
        routes: options.ipv6
            ? const ['0.0.0.0/0', '::/0']
            : const ['0.0.0.0/0'],
        excludedRoutes: advanced.tunEnabled ? advanced.tunRouteExclusions : const [],
        dnsServers: const ['172.19.0.2'],
        ipv6: options.ipv6,
        perAppMode: perApp.mode.name,
        perAppPackages: perApp.selectedPackages,
        systemHttpProxyEnabled: _platformSettings.systemHttpProxyEnabled,
        dynamicNotification: _platformSettings.dynamicNotificationEnabled,
        profileName: profile.name,
        logLevel: options.logLevel,
      ),
    );
  }

  Future<ClashConversionResult> _baseConfig(
    Profile profile,
    Map<String, String> paths,
  ) async {
    final file = File(profile.typed.path);
    if (!await file.exists()) {
      throw const KernelSubscriptionException('订阅源文件不存在，请重新导入');
    }
    final raw = await file.readAsString();
    final format =
        profile.typed.format ?? _inferFormat(profile.typed.path, raw);

    return _decodeSource(raw, format, paths);
  }

  ClashConversionResult _decodeSource(
    String raw,
    ProfileFormat format,
    Map<String, String> paths,
  ) {
    final result = _convertSource(raw, format, paths);
    _rememberConversion(result);
    return result;
  }

  ClashConversionResult _convertSource(
    String raw,
    ProfileFormat format,
    Map<String, String> paths,
  ) {
    switch (format) {
      case ProfileFormat.links:
        final nodes = SubscriptionParser.parse(raw);
        if (nodes == null || nodes.isEmpty) {
          throw const KernelSubscriptionException('订阅中没有可识别的节点');
        }
        final tags = nodes
            .map((node) => _string(node['tag']) ?? '')
            .where((tag) => tag.isNotEmpty)
            .toList(growable: false);
        final synthetic = <String, dynamic>{
          'outbounds': [
            {
              'tag': 'proxy',
              'type': 'selector',
              'outbounds': ['auto', ...tags],
              'default': 'auto',
            },
            {
              'tag': 'auto',
              'type': 'urltest',
              'outbounds': tags,
              'url': _settings.testUrl,
            },
            ...nodes,
            {'tag': 'direct', 'type': 'direct'},
          ],
          'route': {'final': 'proxy'},
        };
        return const SingBoxToClash().convert(
          synthetic,
          ruleSetPaths: paths,
        );
      case ProfileFormat.singbox:
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) {
          throw const KernelSubscriptionException('sing-box 配置不是 JSON 对象');
        }
        return const SingBoxToClash().convert(
          decoded,
          ruleSetPaths: paths,
        );
      case ProfileFormat.clash:
        return ClashConversionResult(config: _parseClash(raw));
      case ProfileFormat.unknown:
        throw const KernelSubscriptionException('无法识别订阅格式，请重新导入');
    }
  }

  Future<Map<String, String>> _ruleSetPaths() async {
    final custom = _ruleSetPathsProvider;
    if (custom != null) return custom();
    final docs = await _profiles.storageDirectory();
    final dir = Directory(p.join(docs.path, 'rule_sets'));
    final paths = <String, String>{};
    for (final tag in const ['geoip-cn', 'geosite-cn']) {
      final file = File(p.join(dir.path, '$tag.srs'));
      if (await file.exists()) paths[tag] = file.path;
    }
    return paths;
  }

  Future<Profile> _storeSource({
    required String body,
    required Uri source,
    required bool isLocal,
    required String name,
    Map<String, String> headers = const {},
    int? existingId,
  }) async {
    final detected = _detect(body);
    final id = existingId ?? _profiles.generateProfileId;
    final extension = _extension(detected.format);
    final path = await _profiles.profilePath(id, extension: extension);
    await File(path).writeAsString(body, flush: true);

    final resolvedName = name.trim().isNotEmpty
        ? name.trim()
        : _nameFromHeaders(headers) ??
              (source.host.isNotEmpty
                  ? source.host
                  : (source.pathSegments.isEmpty
                        ? '本地配置'
                        : source.pathSegments.last));
    final existing = existingId == null
        ? null
        : _profiles.getProfile(existingId);
    final profile = Profile(
      id: id,
      order: existing?.order ?? id,
      name: resolvedName,
      outboundsCount: detected.count,
      typed: TypedProfile(
        type: isLocal ? ProfileType.local : ProfileType.remote,
        path: path,
        lastUpdated: DateTime.now().millisecondsSinceEpoch,
        subscribeUrl: source.toString(),
        webPageUrl: headers['profile-web-page-url'] ?? source.host,
        format: detected.format,
      ),
      userInfo: _userInfoFromHeaders(headers),
    );
    _profiles.saveProfile(profile);
    // 刷新已有订阅不能改变当前选中项；只有新导入才自动激活。
    if (existingId == null) _profiles.setSelectedProfile(id);
    return profile;
  }

  _DetectedSource _detect(String body) {
    final nodes = SubscriptionParser.parse(body);
    if (nodes != null && nodes.isNotEmpty) {
      return _DetectedSource(ProfileFormat.links, nodes.length);
    }
    final trimmed = body.trimLeft();
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map<String, dynamic>) {
          if (decoded['outbounds'] is List) {
            return _DetectedSource(
              ProfileFormat.singbox,
              _countSingBoxNodes(decoded),
            );
          }
          if (decoded['proxies'] is List) {
            return _DetectedSource(
              ProfileFormat.clash,
              (decoded['proxies'] as List).length,
            );
          }
        }
      } catch (_) {
        // 继续尝试 YAML。
      }
    }
    try {
      final yaml = loadYaml(body);
      final map = _jsonSafe(yaml);
      if (map is Map) {
        if (map['outbounds'] is List) {
          return _DetectedSource(
            ProfileFormat.singbox,
            _countSingBoxNodes(Map<String, dynamic>.from(map)),
          );
        }
        if (map['proxies'] is List) {
          return _DetectedSource(
            ProfileFormat.clash,
            (map['proxies'] as List).length,
          );
        }
      }
    } catch (_) {
      // 交给调用方抛出统一错误。
    }
    throw const KernelSubscriptionException('无法识别订阅格式');
  }

  int _countSingBoxNodes(Map<String, dynamic> config) {
    var count = 0;
    for (final item in _mapList(config['outbounds'])) {
      final type = _string(item['type'])?.toLowerCase();
      if (type == null) continue;
      if (const {
        'selector',
        'urltest',
        'direct',
        'block',
        'dns',
      }.contains(type)) {
        continue;
      }
      count++;
    }
    return count;
  }

  ProfileFormat _inferFormat(String path, String raw) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.yaml') || lower.endsWith('.yml')) {
      return ProfileFormat.clash;
    }
    if (lower.endsWith('.txt')) return ProfileFormat.links;
    final trimmed = raw.trimLeft();
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          if (decoded['outbounds'] is List) return ProfileFormat.singbox;
          if (decoded['proxies'] is List) return ProfileFormat.clash;
        }
      } catch (_) {
        // 继续按后缀判断。
      }
      return ProfileFormat.singbox;
    }
    if (trimmed.contains('://')) return ProfileFormat.links;
    return ProfileFormat.clash;
  }

  Map<String, dynamic> _parseClash(String raw) {
    final trimmed = raw.trimLeft();
    if (trimmed.startsWith('{')) {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw const KernelSubscriptionException('Clash 配置不是对象');
      }
      return Map<String, dynamic>.from(decoded);
    }
    final decoded = _jsonSafe(loadYaml(raw));
    if (decoded is! Map) {
      throw const KernelSubscriptionException('Clash 配置不是对象');
    }
    return Map<String, dynamic>.from(decoded);
  }

  List<String> _nameservers(
    AdvancedNetworkSettings advanced,
    Map<String, dynamic> base,
  ) {
    if (advanced.dnsMode == DnsOverrideMode.manual) {
      return {advanced.dnsServer.trim(), ...advanced.extraNameservers}.toList();
    }
    if (advanced.dnsMode == DnsOverrideMode.subscription) {
      final dns = _asMap(base['dns']);
      final list = _strings(dns?['nameserver']);
      if (list.isNotEmpty) return list;
    }
    return const ['https://doh.pub/dns-query', '223.5.5.5'];
  }

  String _tunAddress(AdvancedNetworkSettings settings) {
    if (!settings.tunEnabled || settings.tunAddresses.isEmpty) {
      return '172.19.0.1';
    }
    return settings.tunAddresses.first.split('/').first;
  }

  int _tunPrefix(AdvancedNetworkSettings settings) {
    if (!settings.tunEnabled || settings.tunAddresses.isEmpty) return 30;
    final parts = settings.tunAddresses.first.split('/');
    return parts.length == 2 ? int.tryParse(parts[1]) ?? 30 : 30;
  }

  void _rememberConversion(ClashConversionResult result) {
    for (final warning in result.warnings) {
      _addWarning(warning);
    }
    for (final item in result.unsupported) {
      _addWarning('不支持：$item');
    }
  }

  void _warnUnsupportedAdvancedOnVpCore(AdvancedNetworkSettings advanced) {
    final caps = capabilities;
    if (!caps.dnsClientSubnet && advanced.dnsClientSubnet.trim().isNotEmpty) {
      _addWarning('当前 vp_core 尚未支持 DNS 客户端子网');
    }
    if (!caps.dnsCacheControl &&
        (!advanced.dnsCacheEnabled || !advanced.dnsIndependentCache)) {
      _addWarning('当前 vp_core 尚未支持 DNS 缓存/独立缓存开关');
    }
    if (!caps.dnsStrategy && advanced.dnsStrategy != DnsStrategy.preferIpv4) {
      _addWarning('当前 vp_core 尚未支持 DNS 解析策略切换');
    }
    if (advanced.tunEnabled && !caps.tunStack && advanced.tunStack != TunStack.system) {
      _addWarning('当前 vp_core 尚未支持 TUN 协议栈切换');
    }
    if (!caps.structuredRoute && advanced.route.enabled) {
      _addWarning('当前 vp_core 尚未支持结构化路由覆写');
    }
  }

  void _addWarning(String message) {
    if (_warnings.contains(message)) return;
    _warnings.add(message);
    if (_warnings.length > 50) _warnings.removeAt(0);
  }

  // ---------------------------------------------------------------------------
  // 事件管线
  // ---------------------------------------------------------------------------

  static const _syncInterval = Duration(seconds: 3);

  void _startPipelines() {
    _stopPipelines();
    final api = _api;
    if (api == null) return;
    _pipelineActive = true;
    // Android already exposes the notification's measured B/s over state IPC.
    if (_controller is! VpCoreVpnController) _listenTraffic(api);
    _syncLogSubscription();
    _startSyncTimers();
    unawaited(_pollGroups());
    unawaited(_pollMode());
  }

  /// 日志订阅：前台常驻（未打开日志页时只留告警），后台断开 /logs WebSocket。
  void _syncLogSubscription() {
    final api = _api;
    if (api == null || !_pipelineActive || !_foreground) {
      _logSubscription?.cancel();
      _logSubscription = null;
      return;
    }
    _logSubscription ??= api.logStream().listen(
      _onLogEntry,
      onError: (Object error) => _addWarning('日志流断开：$error'),
    );
  }

  /// vp_core 的 /logs 把所有事件都标成 info，只能按文本识别告警级别。
  static final _alertText = RegExp(
    r'error|fail(?:ed|ure)?|refused|timeout|timed out|denied|unreachable|reset by peer',
    caseSensitive: false,
  );

  /// 未打开日志页时丢弃普通连接日志（每次 TCP/UDP 建连都会产生一条），
  /// 只把告警/错误送进环形缓冲；日志页打开后才逐条保留。
  void _onLogEntry(VpCoreLogEntry entry) {
    final level = _logLevelOf(entry.type);
    final alert = level <= 3 || _alertText.hasMatch(entry.payload);
    if (!_logDetail && !alert) return;
    if (!_logController.hasListener) return;
    _logController.add([
      ClientLog(level: alert && level > 3 ? 3 : level, message: entry.payload),
    ]);
  }

  static int _logLevelOf(String type) => switch (type.toLowerCase()) {
    'panic' => 0,
    'fatal' => 1,
    'error' => 2,
    'warn' || 'warning' => 3,
    'debug' => 5,
    'trace' => 6,
    _ => 4,
  };

  /// 策略组与模式的兜底轮询：前台连接期间低频同步，后台暂停。
  void _startSyncTimers() {
    _stopSyncTimers();
    if (!_foreground || _groupTimer != null) return;
    _groupTimer = Timer.periodic(
      _syncInterval,
      (_) => unawaited(_pollGroups()),
    );
    _modeTimer = Timer.periodic(
      _syncInterval,
      (_) => unawaited(_pollMode()),
    );
  }

  void _stopSyncTimers() {
    _groupTimer?.cancel();
    _modeTimer?.cancel();
    _groupTimer = null;
    _modeTimer = null;
    _configsInFlight = null;
  }

  @override
  void setAppForeground(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    final controller = _controller;
    if (controller is VpCoreVpnController) controller.setForeground(foreground);
    if (foreground) {
      if (_api != null) {
        _startSyncTimers();
        unawaited(_pollGroups());
        unawaited(_pollMode());
      }
    } else {
      _stopSyncTimers();
    }
    _syncLogSubscription();
  }

  @override
  void setLogDetail(bool detailed) {
    if (_logDetail == detailed) return;
    _logDetail = detailed;
    _syncLogSubscription();
  }

  void _listenTraffic(VpCoreApi api) {
    _trafficSubscription = api.trafficStream().listen(
      (sample) {
        if (identical(api, _api)) _trafficController.add(sample);
      },
      onError: (Object _) => _addWarning('内核实时流量流断开'),
      onDone: () {
        if (!identical(api, _api) || !_pipelineActive) return;
        _trafficRetry = Timer(const Duration(seconds: 3), () {
          if (identical(api, _api)) _listenTraffic(api);
        });
      },
    );
  }

  void _stopPipelines() {
    _pipelineActive = false;
    _trafficRetry?.cancel();
    _trafficRetry = null;
    _trafficSubscription?.cancel();
    _trafficSubscription = null;
    _stopSyncTimers();
    _configsInFlight = null;
    _lastMode = null;
    _lastDataPlane = null;
    _logSubscription?.cancel();
    _logSubscription = null;
  }

  Future<void> _pollGroups() async {
    final api = _api;
    if (api == null || _pollingGroups) return;
    _pollingGroups = true;
    try {
      final json = await api.getProxies();
      if (!identical(api, _api) || !_pipelineActive) return;
      final proxies = _asMap(json['proxies']);
      if (proxies == null) return;
      final groups = <ClientGroup>[];
      for (final entry in proxies.entries) {
        final item = _asMap(entry.value);
        if (item == null) continue;
        final type = normalizeVpCoreGroupType(_string(item['type']) ?? '');
        final members = _strings(item['all']);
        if (members.isEmpty) continue;
        if (!const {
          'select',
          'url-test',
          'fallback',
          'load-balance',
          'relay',
        }.contains(type)) {
          continue;
        }
        final items = <ClientGroupItem>[];
        for (final member in members) {
          final memberItem = _asMap(proxies[member]);
          final delay = _lastDelay(memberItem);
          items.add(
            ClientGroupItem(
              tag: member,
              type: _string(memberItem?['type']) ?? 'proxy',
              urlTestDelay: delay,
            ),
          );
        }
        groups.add(
          ClientGroup(
            tag: entry.key,
            type: type,
            selectable: type == 'select',
            selected: _string(item['now']) ?? members.first,
            items: items,
          ),
        );
      }
      if (groups.isNotEmpty) _groupController.add(groups);
    } catch (error) {
      _addWarning('读取策略组失败：$error');
    } finally {
      _pollingGroups = false;
    }
  }

  int _lastDelay(Map<String, dynamic>? item) {
    final history = item?['history'];
    if (history is! List || history.isEmpty) return 0;
    final last = _asMap(history.last);
    return _int(last?['delay']) ?? 0;
  }

  Future<void> _pollMode() async {
    final api = _api;
    final timer = _modeTimer;
    if (api == null || timer == null || identical(_configsInFlight, timer)) return;
    _configsInFlight = timer;
    try {
      final configs = await api.getConfigs();
      if (!identical(api, _api) || !identical(timer, _modeTimer)) return;
      _publishDataPlane(configs);
      final mode = configs['mode']?.toString() ?? '';
      if (mode.isEmpty || mode == _lastMode) return;
      _lastMode = mode;
      _modeController.add(
        ClientClashMode(
          modes: const ['rule', 'global', 'direct'],
          currentMode: mode,
        ),
      );
    } catch (error) {
      if (identical(timer, _modeTimer)) _addWarning('读取内核状态失败：$error');
    } finally {
      if (identical(timer, _configsInFlight)) _configsInFlight = null;
    }
  }

  void _publishDataPlane(Map<String, dynamic> configs) {
    final status = _dataPlaneFromConfigs(configs);
    if (status == null) return;
    final previous = _lastDataPlane;
    if (previous != null &&
        previous.tunRunning == status.tunRunning &&
        previous.tunFailures == status.tunFailures &&
        previous.tunError == status.tunError &&
        previous.dnsRunning == status.dnsRunning &&
        previous.dnsError == status.dnsError) {
      return;
    }
    _lastDataPlane = status;
    _dataPlaneController.add(status);
  }

  /// 把 `/configs` 的响应解析成按需健康状态。
  ///
  /// 只做字段读取，不发额外探测请求：单个测试网址不可达时不能判定 VPN 失效。
  bool _tunDns(Map<String, dynamic> configs, Map<String, dynamic> tun) =>
      tun['running'] == true && (configs['tun_dns'] ?? tun['dns_hijack']) == true;

  KernelHealthStatus? _healthFromConfigs(Map<String, dynamic> configs) {
    final tun = _asMap(configs['tun']);
    final dns = _asMap(configs['dns']);
    if (tun == null || tun['running'] is! bool) return null;
    return KernelHealthStatus(
      // 能拿到 /configs 响应就说明内核与控制器都活着。
      kernelRunning: true,
      tunRunning: tun['running'] == true,
      tunError: _string(tun['error']),
      tunFailures: _int(tun['failures']) ?? 0,
      dnsRunning: _tunDns(configs, tun) || dns?['running'] == true,
      tunDnsRunning: _tunDns(configs, tun),
      standaloneDnsRunning: dns?['running'] == true,
      dnsError: _string(dns?['error']),
      mode: _string(configs['mode']) ?? '',
      exitOutbound: _string(configs['exit_outbound']),
      activeConnections: _int(configs['active_connections']) ?? 0,
      lastForwardMs: _int(configs['last_forward_ms']) ?? 0,
      idleSeconds: _int(configs['idle_seconds']),
      restartRequiredFields: _strings(configs['restart_required_fields']),
    );
  }

  KernelDataPlaneStatus? _dataPlaneFromConfigs(Map<String, dynamic> configs) {
    final tun = _asMap(configs['tun']);
    final dns = _asMap(configs['dns']);
    if (tun == null || tun['running'] is! bool) return null;
    return KernelDataPlaneStatus(
      tunRunning: tun['running'] == true,
      tunError: _string(tun['error']),
      tunFailures: _int(tun['failures']) ?? 0,
      dnsRunning: _tunDns(configs, tun) || dns?['running'] == true,
      dnsError: _string(dns?['error']),
    );
  }

  void _onControllerState(VpnControllerState state) {
    if (!_initialized || _restarting || _startingUp) return;
    if (state == VpnControllerState.started) {
      // Android can redeliver the VPN intent without a Flutter start request.
      unawaited(_exclusive(() async {
        await _restoreCore();
        if (_api == null || _pipelineActive ||
            _controller.state != VpnControllerState.started) {
          return;
        }
        _startPipelines();
        _stateController.add(ProxyState.started);
      }).catchError((Object error) { _addWarning('恢复 VPN 控制器失败：$error'); }));
      return;
    }
    _stateController.add(_state(state));
    if (state == VpnControllerState.stopped ||
        state == VpnControllerState.error) {
      _stopPipelines();
      _closeApi();
    }
  }

  ProxyState _state(VpnControllerState state) => switch (state) {
    VpnControllerState.starting => ProxyState.starting,
    VpnControllerState.started => ProxyState.started,
    VpnControllerState.stopping => ProxyState.stopping,
    VpnControllerState.stopped => ProxyState.stopped,
    VpnControllerState.error => ProxyState.unknown,
  };

  void _closeApi() {
    _api?.close();
    _api = null;
    _plan = null;
    _planKey = null;
    _runningApiPort = null;
    _runningMixedPort = null;
    // TUN 已经没了，下次启动要重新记录签名。
    _tunnelSignatureOfActive = null;
    _activeOptions = null;
  }

  Future<http.Response> _fetchSubscription(Uri url, {String? userAgent}) async {
    final response = await http
        .get(
          url,
          headers: {
            'Accept':
                'application/json, application/yaml;q=0.9, text/plain;q=0.8',
            'User-Agent': userAgent ?? 'VPsing/1.0',
          },
        )
        .timeout(const Duration(seconds: 20));
    final content = response.body.trimLeft().toLowerCase();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw KernelSubscriptionException('订阅服务器返回 HTTP ${response.statusCode}');
    }
    if (content.startsWith('<!doctype html') || content.startsWith('<html')) {
      throw const KernelSubscriptionException('订阅服务器返回了网页');
    }
    if (content.isEmpty) {
      throw const KernelSubscriptionException('订阅服务器返回了空内容');
    }
    return response;
  }

  String? _nameFromHeaders(Map<String, String> headers) {
    try {
      final disposition = headers['content-disposition'];
      if (disposition != null) {
        const marker = "''";
        final index = disposition.lastIndexOf(marker);
        if (index != -1) {
          return Uri.decodeFull(disposition.substring(index + marker.length));
        }
      }
      final title = headers['profile-title'];
      if (title != null) {
        const prefix = 'base64:';
        if (title.startsWith(prefix)) {
          return utf8.decode(base64Decode(title.substring(prefix.length)));
        }
        return title;
      }
    } catch (_) {
      // 头部不规范时回退到 host。
    }
    return null;
  }

  UserInfo? _userInfoFromHeaders(Map<String, String> headers) {
    final raw = headers['subscription-userinfo'];
    if (raw == null) return null;
    final values = <String, int>{};
    for (final pair in raw.split(';')) {
      final parts = pair.trim().split('=');
      if (parts.length != 2) continue;
      final value = int.tryParse(parts[1]);
      if (value != null) values[parts[0].toLowerCase()] = value;
    }
    if (values.isEmpty) return null;
    return UserInfo(
      upload: values['upload'],
      download: values['download'],
      total: values['total'],
      expire: values['expire'],
    );
  }

  String _extension(ProfileFormat format) => switch (format) {
    ProfileFormat.links => 'txt',
    ProfileFormat.clash => 'yaml',
    ProfileFormat.singbox => 'json',
    ProfileFormat.unknown => 'txt',
  };

  Future<void> _writeAtomic(File file, String content) async {
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(content, flush: true);
    // Android rename replaces the old regular file atomically. Never leave a
    // gap in which a recovering service could observe a missing launch plan.
    await temp.rename(file.path);
  }

  Future<void> dispose() async {
    await _controllerSubscription.cancel();
    await _lifecycle;
    _stopPipelines();
    _closeApi();
    await _stateController.close();
    await _groupController.close();
    await _modeController.close();
    await _logController.close();
    await _trafficController.close();
    await _dataPlaneController.close();
  }

  static Future<int> _freeLoopbackPort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }
}

class _DetectedSource {
  const _DetectedSource(this.format, this.count);

  final ProfileFormat format;
  final int count;
}

class _RuntimePlan {
  const _RuntimePlan({
    required this.json,
    required this.revision,
    required this.remoteRuleCount,
    required this.remoteGeoCount,
    required this.apiPort,
    required this.apiSecret,
    required this.options,
  });

  final String json;
  final int revision;
  final int remoteRuleCount;
  final int remoteGeoCount;
  final int apiPort;
  final String apiSecret;
  final VpnLaunchOptions options;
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

Object? _jsonSafe(Object? value) {
  if (value == null || value is String || value is num || value is bool) {
    return value;
  }
  if (value is Map) {
    return value.map((key, item) => MapEntry('$key', _jsonSafe(item)));
  }
  if (value is Iterable) return value.map(_jsonSafe).toList();
  return value.toString();
}
