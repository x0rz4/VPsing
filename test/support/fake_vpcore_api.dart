import 'dart:async';

import 'package:vpsing/data/services/kernel/vpcore_api.dart';

class FakeVpcoreApi implements VpCoreApi {
  FakeVpcoreApi({Map<String, dynamic>? proxies, this.versionValue = '1.7.4'})
    : proxies = proxies ?? _defaultProxies();

  final Map<String, dynamic> proxies;
  final String versionValue;
  final List<String> selected = [];
  final List<String> modes = [];
  final List<String> reloads = [];
  final List<String> maintenanceCalls = [];
  final List<String> tested = [];
  final List<String> groupsTested = [];
  final List<List<String>> batchTests = [];
  final List<String> batchUrls = [];
  final _logs = StreamController<VpCoreLogEntry>.broadcast();
  final _traffic = StreamController<TrafficSample>.broadcast();

  String mode = 'rule';
  int testDelay = 42;
  Map<String, int>? batchResponse;
  bool closed = false;
  Object? versionError;

  @override
  Future<String> version() async {
    final error = versionError;
    if (error != null) throw error;
    return versionValue;
  }

  /// `/configs` 的额外字段（健康检查读的那些）。
  Map<String, dynamic> configsExtra = const {};

  @override
  Future<Map<String, dynamic>> getConfigs() async => {
    'mode': mode,
    ...configsExtra,
  };

  @override
  Future<String> getMode() async => mode;

  @override
  Future<void> setMode(String mode) async {
    this.mode = mode;
    modes.add(mode);
  }

  @override
  Future<Map<String, dynamic>> getProxies() async => {'proxies': proxies};

  @override
  Future<Map<String, dynamic>> getRules() async {
    maintenanceCalls.add('rules');
    return {
      'rules': [
        {'type': 'MATCH', 'payload': '', 'proxy': 'PROXY'},
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> getRuleProviders() async {
    maintenanceCalls.add('providers');
    return {'providers': {}};
  }

  @override
  Future<Map<String, dynamic>> getMemory() async {
    maintenanceCalls.add('memory');
    return {'inuse': 1024, 'oslimit': 0};
  }

  @override
  Future<void> flushDnsCache() async {
    maintenanceCalls.add('dns');
  }

  @override
  Future<void> flushFakeIpCache() async {
    maintenanceCalls.add('fakeip');
  }

  @override
  Future<void> selectProxy(String group, String name) async {
    selected.add('$group/$name');
    final item = proxies[group];
    if (item is Map) item['now'] = name;
  }

  @override
  Future<int> testProxy(
    String name, {
    required String url,
    int timeoutMs = 5000,
  }) async {
    tested.add(name);
    return testDelay;
  }

  @override
  Future<Map<String, int>> testGroup(
    String group, {
    required String url,
    int timeoutMs = 5000,
  }) async {
    groupsTested.add(group);
    return {'Node A': testDelay};
  }

  @override
  Future<Map<String, int>> testProxies(
    List<String> names, {
    required String url,
    int timeoutMs = 5000,
  }) async {
    batchTests.add(List<String>.of(names));
    batchUrls.add(url);
    final response = batchResponse;
    if (response != null) return response;
    return {for (final name in names) name: testDelay};
  }

  /// 内核报告的"需要重启才能生效"字段；空表示全部热生效。
  List<String> restartFieldsOnReload = const [];
  Object? reloadError;
  Future<void> Function(String path)? beforeReload;

  @override
  Future<List<String>> reloadConfig(String absolutePath) async {
    await beforeReload?.call(absolutePath);
    final error = reloadError;
    if (error != null) throw error;
    reloads.add(absolutePath);
    return restartFieldsOnReload;
  }

  @override
  Future<ConnectionsSnapshot> getConnections() async =>
      const ConnectionsSnapshot(
        connections: [],
        uploadTotal: 0,
        downloadTotal: 0,
      );

  @override
  Stream<TrafficSample> trafficStream() => _traffic.stream;

  @override
  Stream<VpCoreLogEntry> logStream() => _logs.stream;

  @override
  void close({bool force = false}) {
    closed = true;
  }

  void addLog(VpCoreLogEntry entry) => _logs.add(entry);
}

Map<String, dynamic> _defaultProxies() => {
  'proxy': {
    'type': 'Selector',
    'now': 'Node A',
    'all': ['Node A'],
  },
  'Node A': {
    'type': 'Static',
    'history': [
      {'delay': 42},
    ],
  },
};
