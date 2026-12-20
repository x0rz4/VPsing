import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'vpcore_api.dart';

/// vp_core 内嵌 Clash 兼容控制器的客户端。
///
/// 只允许访问 127.0.0.1；请求必须绕过系统 HTTP 代理（`findProxy = DIRECT`），
/// 否则开启系统代理后回环请求会被转发到 mixed 入站，出现 502/空响应。
class VpCoreApiClient implements VpCoreApi {
  VpCoreApiClient({
    required this.port,
    required this.secret,
    HttpClient? httpClient,
    Duration timeout = const Duration(seconds: 5),
  }) : _http = httpClient ?? HttpClient(),
       _ownsHttpClient = httpClient == null,
       _timeout = timeout {
    _http.findProxy = (_) => 'DIRECT';
    _http.connectionTimeout = _timeout;
  }

  final int port;
  final String secret;
  final HttpClient _http;
  final bool _ownsHttpClient;
  final Duration _timeout;

  Uri _uri(String path, {Map<String, String>? query}) => Uri(
    scheme: 'http',
    host: InternetAddress.loopbackIPv4.address,
    port: port,
    path: path,
    queryParameters: query,
  );

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    Duration? timeout,
  }) async {
    final response = await _send(method, path, query: query, body: body, timeout: timeout);
    return response.body;
  }

  Future<({Map<String, dynamic> body, HttpHeaders headers})> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    Duration? timeout,
  }) async {
    final limit = timeout ?? _timeout;
    final request = await _http
        .openUrl(method, _uri(path, query: query))
        .timeout(limit);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
    if (body != null) {
      final encoded = utf8.encode(jsonEncode(body));
      request.headers.contentType = ContentType.json;
      // vp_core 的控制器只按 Content-Length 读 body；直接 write 会使用
      // Transfer-Encoding: chunked，导致 PUT/PATCH 的 body 被当成空对象。
      request.contentLength = encoded.length;
      request.add(encoded);
    }

    final response = await request.close().timeout(limit);
    final text = await response.transform(utf8.decoder).join().timeout(limit);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw VpCoreApiException(response.statusCode, _errorMessage(text));
    }
    final headers = response.headers;
    if (text.isEmpty) {
      return (body: <String, dynamic>{}, headers: headers);
    }
    final decoded = jsonDecode(text);
    if (decoded is Map<String, dynamic>) {
      return (body: decoded, headers: headers);
    }
    throw VpCoreApiException(
      response.statusCode,
      '期望 JSON 对象，实际为 ${decoded.runtimeType}',
    );
  }

  final _groupSizes = <String, int>{};

  // 新内核每批共享单次超时，旧内核的主备探测可能需要两次。
  Duration _delayRequestTimeout(int timeoutMs, [int count = 1]) {
    const workers = VpCoreApi.probeWorkers;
    final waves = (count + workers - 1) ~/ workers;
    return Duration(milliseconds: timeoutMs * (waves < 2 ? 2 : waves)) +
        _timeout;
  }

  String _errorMessage(String text) {
    if (text.isEmpty) return 'empty response';
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map && decoded['message'] != null) {
        return decoded['message'].toString();
      }
    } catch (_) {
      // 非 JSON 错误体直接返回原文。
    }
    return text;
  }

  @override
  Future<String> version() async {
    final json = await _request('GET', '/version');
    return json['version']?.toString() ?? '';
  }

  @override
  Future<Map<String, dynamic>> getConfigs() => _request('GET', '/configs');

  @override
  Future<String> getMode() async {
    final configs = await getConfigs();
    return configs['mode']?.toString() ?? '';
  }

  @override
  Future<void> setMode(String mode) =>
      _request('PATCH', '/configs', body: {'mode': mode});

  @override
  Future<Map<String, dynamic>> getProxies() async {
    final response = await _request('GET', '/proxies');
    final proxies = response['proxies'];
    _groupSizes.clear();
    if (proxies is Map) {
      for (final entry in proxies.entries) {
        final proxy = entry.value;
        final members = proxy is Map ? proxy['all'] : null;
        if (members is List) _groupSizes[entry.key.toString()] = members.length;
      }
    }
    return response;
  }

  @override
  Future<Map<String, dynamic>> getRules() => _request('GET', '/rules');

  @override
  Future<Map<String, dynamic>> getRuleProviders() =>
      _request('GET', '/providers/rules');

  @override
  Future<Map<String, dynamic>> getMemory() => _request('GET', '/memory');

  @override
  Future<void> flushDnsCache() async {
    await _request('PUT', '/dns/flush');
  }

  @override
  Future<void> flushFakeIpCache() async {
    await _request('POST', '/cache/fakeip/flush');
  }

  @override
  Future<void> selectProxy(String group, String name) => _request(
    'PUT',
    '/proxies/${Uri.encodeComponent(group)}',
    body: {'name': name},
  );

  @override
  Future<int> testProxy(
    String name, {
    required String url,
    int timeoutMs = 5000,
  }) async {
    final json = await _request(
      'GET',
      '/proxies/${Uri.encodeComponent(name)}/delay',
      query: {'url': url, 'timeout': '$timeoutMs'},
      timeout: _delayRequestTimeout(timeoutMs),
    );
    final delay = json['delay'];
    if (delay is! num) {
      throw VpCoreApiException(200, '响应缺少 delay 字段');
    }
    return delay.toInt();
  }

  @override
  Future<Map<String, int>> testGroup(
    String group, {
    required String url,
    int timeoutMs = 5000,
  }) async {
    if (!_groupSizes.containsKey(group)) {
      try {
        await getProxies();
      } on VpCoreApiException {
        // Older controllers may only expose the delay endpoint.
      } on TimeoutException {
        // Fall back to the compatibility timeout.
      }
    }
    final json = await _request(
      'GET',
      '/group/${Uri.encodeComponent(group)}/delay',
      query: {'url': url, 'timeout': '$timeoutMs'},
      timeout: _delayRequestTimeout(timeoutMs, _groupSizes[group] ?? 1),
    );
    return json.map(
      (key, value) => MapEntry(key, value is num ? value.toInt() : 0),
    );
  }

  @override
  Future<Map<String, int>> testProxies(
    List<String> names, {
    required String url,
    int timeoutMs = 5000,
  }) async {
    final json = await _request(
      'POST',
      '/proxies/delay',
      body: {'names': names, 'url': url, 'timeout': timeoutMs},
      timeout: _delayRequestTimeout(timeoutMs, names.length),
    );
    final results = json['results'];
    if (results is! Map) {
      throw VpCoreApiException(200, '响应缺少 results 字段');
    }
    return results.map<String, int>(
      (key, value) => MapEntry(
        key.toString(),
        value is Map && value['delay'] is num
            ? (value['delay'] as num).toInt()
            : 0,
      ),
    );
  }

  /// 从运行时配置文件热重载。必须传绝对路径：vp_core 的 base_dir 在
  /// Android 上是 `/`，相对路径不可用。
  ///
  /// 返回内核报告的"需要重启才能生效"的字段：端口 / 密钥 / 监听类字段变了
  /// 时热重载只对路由与 DNS/hosts 生效，其余得重建内核。
  @override
  Future<List<String>> reloadConfig(String absolutePath) async {
    final response = await _send(
      'PUT',
      '/configs',
      query: {'path': absolutePath},
    );
    final joined = response.headers.value('x-vp-restart-fields');
    if (joined == null || joined.trim().isEmpty) return const [];
    return joined
        .split(',')
        .map((field) => field.trim())
        .where((field) => field.isNotEmpty)
        .toList(growable: false);
  }

  @override
  Future<ConnectionsSnapshot> getConnections() async {
    final json = await _request('GET', '/connections');
    final raw = json['connections'];
    final connections = raw is List
        ? raw
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList()
        : <Map<String, dynamic>>[];
    return ConnectionsSnapshot(
      connections: connections,
      uploadTotal: _int(json['uploadTotal']),
      downloadTotal: _int(json['downloadTotal']),
    );
  }

  @override
  Stream<TrafficSample> trafficStream() async* {
    // vp_core initializes its WebSocket counters to zero per subscriber. The
    // first frame can therefore contain an entire previous connection period.
    await for (final frame in _websocket('/traffic').skip(1)) {
      final up = frame['up'];
      final down = frame['down'];
      if (up is int && down is int && up >= 0 && down >= 0) {
        yield TrafficSample(up: up, down: down);
      }
    }
  }

  @override
  Stream<VpCoreLogEntry> logStream() => _websocket('/logs').map(
    (json) => VpCoreLogEntry(
      type: json['type']?.toString() ?? 'info',
      payload: json['payload']?.toString() ?? '',
    ),
  );

  Stream<Map<String, dynamic>> _websocket(String path) async* {
    final uri = Uri(
      scheme: 'ws',
      host: InternetAddress.loopbackIPv4.address,
      port: port,
      path: path,
    );
    final socket = await WebSocket.connect(
      uri.toString(),
      headers: {HttpHeaders.authorizationHeader: 'Bearer $secret'},
      customClient: _http,
    ).timeout(_timeout);
    try {
      await for (final frame in socket) {
        if (frame is! String || frame.isEmpty) continue;
        final decoded = jsonDecode(frame);
        if (decoded is Map<String, dynamic>) yield decoded;
      }
    } finally {
      await socket.close();
    }
  }

  @override
  void close({bool force = false}) {
    if (_ownsHttpClient) _http.close(force: force);
  }
}

int _int(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}
