/// vp_core 控制器的最小接口，便于用 fake 做纯 Dart 测试。
abstract class VpCoreApi {
  // Keep in sync with vp_router::group::PROBE_WORKERS.
  static const probeWorkers = 32;

  Future<String> version();

  Future<Map<String, dynamic>> getConfigs();

  Future<String> getMode();

  Future<void> setMode(String mode);

  Future<Map<String, dynamic>> getProxies();

  Future<Map<String, dynamic>> getRules();

  Future<Map<String, dynamic>> getRuleProviders();

  Future<Map<String, dynamic>> getMemory();

  Future<void> flushDnsCache();

  Future<void> flushFakeIpCache();

  Future<void> selectProxy(String group, String name);

  Future<int> testProxy(
    String name, {
    required String url,
    int timeoutMs = 5000,
  });

  Future<Map<String, int>> testGroup(
    String group, {
    required String url,
    int timeoutMs = 5000,
  });

  /// v1.7.10 新增的批量探针；只接受真实出站名，不接受策略组名。
  Future<Map<String, int>> testProxies(
    List<String> names, {
    required String url,
    int timeoutMs = 5000,
  });

  /// 从配置文件热重载。返回内核报告的"需要重启才能生效"的字段列表
  /// （端口 / 密钥 / 监听类变更）；空列表表示全部已热生效。
  Future<List<String>> reloadConfig(String absolutePath);

  Future<ConnectionsSnapshot> getConnections();

  Stream<TrafficSample> trafficStream();

  Stream<VpCoreLogEntry> logStream();

  void close({bool force = false});
}

class VpCoreApiException implements Exception {
  const VpCoreApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'VpCoreApiException($statusCode): $message';
}

/// Per-direction VPN payload rates, in bytes per second.
class TrafficSample {
  const TrafficSample({required this.up, required this.down});

  final int up;
  final int down;
}

class VpCoreLogEntry {
  const VpCoreLogEntry({required this.type, required this.payload});

  final String type;
  final String payload;
}

class ConnectionsSnapshot {
  const ConnectionsSnapshot({
    required this.connections,
    required this.uploadTotal,
    required this.downloadTotal,
  });

  final List<Map<String, dynamic>> connections;
  final int uploadTotal;
  final int downloadTotal;
}
