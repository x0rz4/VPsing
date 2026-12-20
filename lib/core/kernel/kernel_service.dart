import 'dart:io';

import '../../data/models/profile_models.dart';
import '../../data/services/advanced_network_settings.dart';
import '../../data/services/platform_settings_service.dart';
import 'kernel_capabilities.dart';
import 'kernel_models.dart';

class KernelMaintenanceSnapshot {
  const KernelMaintenanceSnapshot({
    required this.memoryBytes,
    required this.rules,
    required this.providers,
    required this.connections,
    required this.uploadBytes,
    required this.downloadBytes,
  });

  final int memoryBytes;
  final List<Map<String, dynamic>> rules;
  final List<Map<String, dynamic>> providers;
  final List<Map<String, dynamic>> connections;
  final int uploadBytes;
  final int downloadBytes;
}

/// 内核数据面健康状态：区分"内核在跑 / TUN 数据面在跑 / DNS 在跑"。
///
/// 之前只有一份"已连接"，TUN 数据面异常退出时界面仍显示已连接而流量全断。
class KernelDataPlaneStatus {
  const KernelDataPlaneStatus({
    this.tunRunning = false,
    this.tunError,
    this.tunFailures = 0,
    this.dnsRunning = false,
    this.dnsError,
  });

  /// TUN 数据面当前是否在跑
  final bool tunRunning;

  /// TUN 数据面最近一次异常退出的原因
  final String? tunError;

  /// TUN 数据面累计异常退出次数
  final int tunFailures;
  final bool dnsRunning;
  final String? dnsError;

  bool get healthy => tunRunning && tunError == null;
}

/// 代理内核门面。UI/AppState 只依赖该接口，Android 实现为 vp_core。
abstract class KernelService {
  bool get isInitialized;

  List<String> get initializationWarnings;

  KernelCapabilities get capabilities;

  ProxyState get vpnState;

  Stream<ProxyState> get proxyStateStream;

  Stream<List<ClientGroup>> get groupStream;

  Stream<ClientClashMode> get clashModeStream;

  Stream<List<ClientLog>> get logStream;

  List<Profile> get profiles;

  Profile? get selectedProfile;

  PlatformSettingsService get platformSettings;

  /// 本地 mixed 入站端口；没有可用端口时返回 null。
  int? get localProxyPort;

  /// rule / global / direct 的字符串常量。
  String get preferredMode;

  Future<void> initialize();

  Future<Profile> importSubscription({
    required Uri url,
    required String name,
    String? userAgent,
  });

  Future<Profile> importFile({required File file, required String name});

  Future<Profile> refreshProfile(Profile profile);

  Future<Profile> updateProfile(
    Profile profile, {
    required String name,
    required Uri url,
    String? userAgent,
  });

  Future<void> selectProfile(int id);

  Future<void> deleteProfile(int id);

  /// 启动 VPN。
  ///
  /// [preselectedGroup]/[preselectedNode] 是用户在 UI 上选中的节点：内核应把
  /// 它写进运行配置，在建组时就选中，而不是启动后再补一次 select。
  Future<void> startVpn({String? preselectedGroup, String? preselectedNode});

  Future<void> stopVpn();

  /// Reload the VPN-owned kernel; a disconnected VPN only refreshes the saved plan.
  Future<void> reloadService();

  Future<void> selectOutbound({
    required String groupTag,
    required String nodeTag,
  });

  /// 本次健康检查的成员延迟，单位为毫秒。0 表示该成员探测失败。
  Future<Map<String, int>> testGroup(String groupTag);

  /// 批量探测真实出站，单位为毫秒。0 表示该出站探测失败。
  Future<Map<String, int>> testOutbounds(List<String> outboundTags);

  Future<int> testOutbound(String outboundTag);

  Future<String> kernelVersion();

  Future<List<String>> availableOutboundTags();

  Future<KernelMaintenanceSnapshot?> maintenanceSnapshot();

  /// 读取数据面健康状态；内核未运行或后端不支持时返回 null。
  Future<KernelDataPlaneStatus?> dataPlaneStatus();

  /// 按需健康探测：一次读取内核/TUN/控制器/DNS/出口节点/最近转发时间。
  ///
  /// 只在用户或诊断需要时调用一次，不做周期探测：持续探测既耗电，也容易
  /// 因为单个测试网址不可达就误判 VPN 失效。
  Future<KernelHealthStatus?> healthStatus();

  /// 内核构建信息（版本 / 构建提交 / 构建配置）。
  Future<KernelBuildInfo?> kernelBuildInfo();

  /// 数据面状态变化流：TUN 数据面异常退出/恢复时推送，界面据此上报而不是
  /// 一直显示"已连接"。
  Stream<KernelDataPlaneStatus> get dataPlaneStream;

  Future<void> flushDnsCache();

  Future<void> flushFakeIpCache();

  Future<void> setMode(String mode, {required bool connected});

  /// 前后台切换：后台暂停策略组 / 模式轮询与状态轮询，回到前台立即同步一次。
  void setAppForeground(bool foreground);

  /// 日志页打开时才详细订阅内核日志流，关闭后停止订阅。
  void setLogDetail(bool detailed);

  Future<void> updateRuleSets({required bool connected});

  Future<void> updateAdvancedNetworkSettings(AdvancedNetworkSettings settings);

  Future<bool> setSystemHttpProxyEnabled(bool enabled);

  Future<ConfiguredNodeGroup?> configuredNodeGroup(Profile profile);
}
