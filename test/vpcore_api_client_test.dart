import 'dart:convert';
import 'dart:io';

import 'package:vpsing/data/services/kernel/vpcore_api.dart';
import 'package:vpsing/data/services/kernel/vpcore_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer server;
  late VpCoreApiClient client;
  late List<String> seen;
  late List<String?> auth;
  String? lastBody;
  int? lastContentLength;
  Duration? groupDelayResponse;
  List<String>? members;

  Future<void> handle(HttpRequest request) async {
    final path = request.uri.path;
    seen.add('${request.method} $path?${request.uri.query}');
    auth.add(request.headers.value(HttpHeaders.authorizationHeader));

    if (path == '/version') {
      return _json(request, {'meta': true, 'version': '1.7.4'});
    }
    if (path == '/memory' && request.method == 'GET') {
      return _json(request, {'inuse': 4096, 'oslimit': 0});
    }
    if (path == '/providers/rules' && request.method == 'GET') {
      return _json(request, {
        'providers': {
          'sample.yaml': {'ruleCount': 12},
        },
      });
    }
    if (path == '/rules' && request.method == 'GET') {
      return _json(request, {
        'rules': [
          {'type': 'DOMAIN-SUFFIX', 'payload': 'example.com', 'proxy': 'PROXY'},
        ],
      });
    }
    if ((path == '/dns/flush' && request.method == 'PUT') ||
        (path == '/cache/fakeip/flush' && request.method == 'POST')) {
      request.response.statusCode = 204;
      return request.response.close();
    }
    if (path == '/proxies' && request.method == 'GET') {
      return _json(request, {
        'proxies': {
          'PROXY': {
            'type': 'select',
            'now': 'hk',
            'all': members ?? ['hk', 'ss'],
          },
          'hk': {'type': 'vless'},
        },
      });
    }
    if (path == '/proxies/PROXY' && request.method == 'PUT') {
      lastContentLength = request.contentLength;
      lastBody = await utf8.decoder.bind(request).join();
      request.response.statusCode = 204;
      return request.response.close();
    }
    if (path == '/proxies/delay' && request.method == 'POST') {
      lastContentLength = request.contentLength;
      lastBody = await utf8.decoder.bind(request).join();
      return _json(request, {
        'results': {
          'hk': {'delay': 42},
          'ss': {'delay': 0, 'error': 'Timeout'},
        },
      });
    }
    if (path == '/proxies/hk/delay') {
      return _json(request, {'delay': 42});
    }
    if (path == '/group/PROXY/delay') {
      final delay = groupDelayResponse;
      if (delay != null) await Future<void>.delayed(delay);
      return _json(request, {'hk': 42, 'ss': 0});
    }
    if (path == '/configs' && request.method == 'GET') {
      return _json(request, {'mode': 'rule'});
    }
    if (path == '/configs' && request.method == 'PATCH') {
      lastContentLength = request.contentLength;
      lastBody = await utf8.decoder.bind(request).join();
      request.response.statusCode = 204;
      return request.response.close();
    }
    if (path == '/configs' && request.method == 'PUT') {
      request.response.statusCode = 204;
      return request.response.close();
    }
    if (path == '/connections') {
      return _json(request, {
        'connections': [
          {
            'id': 'c1',
            'chains': ['PROXY', 'hk'],
          },
        ],
        'uploadTotal': 10,
        'downloadTotal': 20,
      });
    }
    if (path == '/proxies/missing/delay') {
      request.response.statusCode = 404;
      return _json(request, {'message': 'not found'});
    }
    if (path == '/traffic' || path == '/logs') {
      final socket = await WebSocketTransformer.upgrade(request);
      if (path == '/traffic') {
        socket.add(jsonEncode({'up': 999999, 'down': 999999}));
        socket.add(jsonEncode({'up': 'invalid'}));
      }
      socket.add(
        jsonEncode(
          path == '/traffic'
              ? {'up': 1, 'down': 2}
              : {'type': 'info', 'payload': 'hello'},
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await socket.close();
      return;
    }
    request.response.statusCode = 404;
    return request.response.close();
  }

  setUp(() async {
    members = null;
    seen = <String>[];
    auth = <String?>[];
    lastBody = null;
    lastContentLength = null;
    groupDelayResponse = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(handle);
    client = VpCoreApiClient(port: server.port, secret: 'secret');
  });

  tearDown(() async {
    client.close(force: true);
    await server.close(force: true);
  });

  test('覆盖版本、分组、选节点、测速、模式与重载', () async {
    expect(await client.version(), '1.7.4');
    expect((await client.getProxies())['proxies'], isA<Map>());
    expect(await client.getMode(), 'rule');

    await client.selectProxy('PROXY', 'hk');
    expect(lastBody, '{"name":"hk"}');
    expect(lastContentLength, utf8.encode('{"name":"hk"}').length);

    expect(await client.testProxy('hk', url: 'https://test'), 42);
    expect(await client.testGroup('PROXY', url: 'https://test'), {
      'hk': 42,
      'ss': 0,
    });

    await client.setMode('global');
    expect(lastBody, '{"mode":"global"}');
    expect(lastContentLength, utf8.encode('{"mode":"global"}').length);

    await client.reloadConfig('/data/vp/using_config.json');
    expect(
      seen,
      contains('PUT /configs?path=%2Fdata%2Fvp%2Fusing_config.json'),
    );
    expect(auth.every((value) => value == 'Bearer secret'), isTrue);
  });

  test('大分组测速为全部批次保留时间', () async {
    client.close(force: true);
    client = VpCoreApiClient(
      port: server.port,
      secret: 'secret',
      timeout: const Duration(milliseconds: 300),
    );
    members = List.generate(129, (i) => 'node-$i');
    await client.getProxies();
    groupDelayResponse = const Duration(milliseconds: 1100);
    expect(
      await client.testGroup('PROXY', url: 'https://test', timeoutMs: 250),
      {'hk': 42, 'ss': 0},
    );
    expect(seen.where((r) => r == 'GET /proxies?'), hasLength(1));
  });

  test('分组测速为主目标和备用目标预留完整请求时间', () async {
    client.close(force: true);
    client = VpCoreApiClient(
      port: server.port,
      secret: 'secret',
      timeout: const Duration(milliseconds: 200),
    );
    groupDelayResponse = const Duration(milliseconds: 900);

    expect(
      await client.testGroup('PROXY', url: 'https://test', timeoutMs: 500),
      {'hk': 42, 'ss': 0},
    );
  });

  test('批量探针使用 POST /proxies/delay 并解析 results', () async {
    final result = await client.testProxies(
      ['hk', 'ss'],
      url: 'https://test',
      timeoutMs: 1234,
    );

    expect(result, {'hk': 42, 'ss': 0});
    expect(
      lastBody,
      '{"names":["hk","ss"],"url":"https://test","timeout":1234}',
    );
    expect(lastContentLength, utf8.encode(lastBody!).length);
    expect(seen, contains('POST /proxies/delay?'));
    expect(auth.every((value) => value == 'Bearer secret'), isTrue);
  });

  test('内存、只读规则及 DNS/FakeIP 缓存维护接口', () async {
    expect(await client.getMemory(), {'inuse': 4096, 'oslimit': 0});
    final rules = await client.getRules();
    expect(rules['rules'], hasLength(1));
    expect((await client.getRuleProviders())['providers'], isA<Map>());
    expect(seen, contains('GET /rules?'));
    expect(seen, contains('GET /providers/rules?'));
    await client.flushDnsCache();
    await client.flushFakeIpCache();
    expect(seen, contains('PUT /dns/flush?'));
    expect(seen, contains('POST /cache/fakeip/flush?'));
    expect(auth.every((value) => value == 'Bearer secret'), isTrue);
  });

  test('流量与日志 WebSocket', () async {
    final traffic = await client.trafficStream().first;
    expect(traffic.up, 1);
    expect(traffic.down, 2);

    final log = await client.logStream().first;
    expect(log.type, 'info');
    expect(log.payload, 'hello');
  });

  test('连接快照', () async {
    final snapshot = await client.getConnections();
    expect(snapshot.connections, hasLength(1));
    expect(snapshot.uploadTotal, 10);
    expect(snapshot.downloadTotal, 20);
  });

  test('非 2xx 抛出带状态码的异常', () async {
    await expectLater(
      client.testProxy('missing', url: 'https://test'),
      throwsA(
        isA<VpCoreApiException>()
            .having((e) => e.statusCode, 'statusCode', 404)
            .having((e) => e.message, 'message', 'not found'),
      ),
    );
  });
}

Future<void> _json(HttpRequest request, Object body) async {
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode(body));
  await request.response.close();
}
