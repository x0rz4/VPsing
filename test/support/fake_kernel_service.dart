import 'dart:io';

import 'package:vpsing/core/kernel/kernel_capabilities.dart';
import 'package:vpsing/core/kernel/kernel_models.dart';
import 'package:vpsing/core/kernel/kernel_service.dart';
import 'package:vpsing/data/models/profile_models.dart';
import 'package:vpsing/data/services/advanced_network_settings.dart';
import 'package:vpsing/data/services/platform_settings_service.dart';
import 'package:vpsing/data/storage/memory_key_value_store.dart';

/// 测试用内核门面：默认无副作用，用例按需覆盖。
class FakeKernelService implements KernelService {
  FakeKernelService()
    : platformSettings = PlatformSettingsService(
        storage: MemoryKeyValueStore(),
      );

  bool initialized = true;
  final List<String> warnings = [];

  @override
  final PlatformSettingsService platformSettings;

  @override
  bool get isInitialized => initialized;

  @override
  List<String> get initializationWarnings => warnings;

  @override
  KernelCapabilities get capabilities => KernelCapabilities.vpCore;

  @override
  ProxyState get vpnState => ProxyState.stopped;

  @override
  Stream<ProxyState> get proxyStateStream => const Stream.empty();

  @override
  Stream<List<ClientGroup>> get groupStream => const Stream.empty();

  @override
  Stream<ClientClashMode> get clashModeStream => const Stream.empty();

  @override
  Stream<List<ClientLog>> get logStream => const Stream.empty();

  bool logDetail = false;
  final List<bool> foregroundChanges = [];

  @override
  void setLogDetail(bool detailed) => logDetail = detailed;

  @override
  void setAppForeground(bool foreground) => foregroundChanges.add(foreground);

  @override
  List<Profile> get profiles => const [];

  @override
  Profile? get selectedProfile => null;

  @override
  int? get localProxyPort => null;

  @override
  String get preferredMode => 'rule';

  @override
  Future<void> initialize() async {}

  @override
  Future<Profile> importSubscription({
    required Uri url,
    required String name,
    String? userAgent,
  }) => throw UnimplementedError();

  @override
  Future<Profile> importFile({required File file, required String name}) =>
      throw UnimplementedError();

  @override
  Future<Profile> refreshProfile(Profile profile) async => profile;

  @override
  Future<Profile> updateProfile(
    Profile profile, {
    required String name,
    required Uri url,
    String? userAgent,
  }) async => profile;

  @override
  Future<void> selectProfile(int id) async {}

  @override
  Future<void> deleteProfile(int id) async {}

  @override
  Future<void> startVpn({String? preselectedGroup, String? preselectedNode}) async {}

  @override
  Future<void> stopVpn() async {}

  @override
  Future<void> reloadService() async {}

  @override
  Future<void> selectOutbound({
    required String groupTag,
    required String nodeTag,
  }) async {}

  @override
  Future<Map<String, int>> testGroup(String groupTag) async => {};

  final List<List<String>> batchTests = [];
  Future<Map<String, int>>? batchResponse;

  @override
  Future<Map<String, int>> testOutbounds(List<String> outboundTags) async {
    batchTests.add(List<String>.of(outboundTags));
    final response = batchResponse;
    if (response != null) return response;
    return {for (final tag in outboundTags) tag: 42};
  }

  @override
  Future<int> testOutbound(String outboundTag) async => 0;

  @override
  Future<String> kernelVersion() async => 'fake';

  @override
  Future<List<String>> availableOutboundTags() async => const [];

  @override
  Future<KernelMaintenanceSnapshot?> maintenanceSnapshot() async => null;

  @override
  Future<KernelDataPlaneStatus?> dataPlaneStatus() async => null;

  KernelHealthStatus? health;
  KernelBuildInfo? buildInfo = const KernelBuildInfo(
    version: 'fake',
    commit: 'unknown',
    build: 'debug',
  );

  @override
  Future<KernelHealthStatus?> healthStatus() async => health;

  @override
  Future<KernelBuildInfo?> kernelBuildInfo() async => buildInfo;

  @override
  Stream<KernelDataPlaneStatus> get dataPlaneStream => const Stream.empty();

  @override
  Future<void> flushDnsCache() async {}

  @override
  Future<void> flushFakeIpCache() async {}

  @override
  Future<void> setMode(String mode, {required bool connected}) async {}

  @override
  Future<void> updateRuleSets({required bool connected}) async {}

  @override
  Future<void> updateAdvancedNetworkSettings(
    AdvancedNetworkSettings settings,
  ) async {}

  @override
  Future<bool> setSystemHttpProxyEnabled(bool enabled) async => false;

  @override
  Future<ConfiguredNodeGroup?> configuredNodeGroup(Profile profile) async =>
      null;
}
