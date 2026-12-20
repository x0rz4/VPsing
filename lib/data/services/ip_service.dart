import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// 出口 / 本地 IP 查询。
///
/// 依次尝试多个免 key 服务，任一成功即返回：
/// 1. ip-api.com —— 支持中文地区名，但仅 http（已在网络安全配置中单独放行）；
/// 2. ipwho.is —— https，英文地区名，兜底。
///
/// vp_core 宿主会把自己排除出 VPN，因此连接后需要显式走本地 mixed 代理，
/// 才能测得真实出口 IP。
class IpService {
  IpService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static const _timeout = Duration(seconds: 8);

  Future<({String ip, String region})?> fetch({int? proxyPort}) async {
    if (proxyPort != null && proxyPort > 0) {
      final httpClient = HttpClient()
        ..findProxy = ((_) => 'PROXY 127.0.0.1:$proxyPort');
      final client = IOClient(httpClient);
      try {
        return await _fromIpApi(client) ?? await _fromIpWhoIs(client);
      } finally {
        client.close();
      }
    }
    return await _fromIpApi(_client) ?? await _fromIpWhoIs(_client);
  }

  Future<({String ip, String region})?> _fromIpApi([
    http.Client? client,
  ]) async {
    try {
      final response = await (client ?? _client)
          .get(
            Uri.parse(
              'http://ip-api.com/json/?lang=zh-CN&fields=status,query,country,city',
            ),
          )
          .timeout(_timeout);
      final data = jsonDecode(response.body);
      if (data is! Map<String, dynamic> || data['status'] != 'success') {
        return null;
      }
      final ip = data['query'] as String?;
      if (ip == null || ip.isEmpty) return null;
      return (
        ip: ip,
        region: _joinRegion(
          data['country'] as String?,
          data['city'] as String?,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  Future<({String ip, String region})?> _fromIpWhoIs([
    http.Client? client,
  ]) async {
    try {
      final response = await (client ?? _client)
          .get(Uri.parse('https://ipwho.is/'))
          .timeout(_timeout);
      final data = jsonDecode(response.body);
      if (data is! Map<String, dynamic> || data['success'] != true) return null;
      final ip = data['ip'] as String?;
      if (ip == null || ip.isEmpty) return null;
      return (
        ip: ip,
        region: _joinRegion(
          data['country'] as String?,
          data['city'] as String?,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  String _joinRegion(String? country, String? city) {
    final parts = <String>[
      if (country != null && country.trim().isNotEmpty) country,
      if (city != null && city.trim().isNotEmpty && city != country) city,
    ];
    return parts.join(' · ');
  }
}
