import 'dart:async';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// Immutable MRS snapshots. Only an explicit settings action accesses the network.
class LocalRulePack {
  static const sources = <String, (String, String)>{
    'ads-awavenue': (
      'TG-Twilight/AWAvenue-Ads-Rule@b70d71b65b83e0c152641bb6bb4dcf5375e286b7/Filters/AWAvenue-Ads-Rule-Clash.mrs',
      'd993b0e9cbbc1c4507ab93837c02a1d904adf78071a58e4f8cb0a3faf83c42ac',
    ),
    'anti-ad': (
      'privacy-protection-tools/anti-ad.github.io@6fb976827ccf0ef033e019a111f1b742ed9ac922/docs/mihomo.mrs',
      'eb882f7892df055b386a0761670727b6a26f095d098ee0ed7d2022fe8b1774d7',
    ),
    'geoip-cn': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geoip/cn.mrs',
      'aa4ca144d92cb78fe57d5dec51a18968e09513cbd56e525cb994808ab272eab7',
    ),
    'geoip-google': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geoip/google.mrs',
      'e21cf316f6b80ca670b41d52dce8eacd89c100e8da39cecde81411087055e7be',
    ),
    'geoip-private': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geoip/private.mrs',
      '65027bee3076ec49024935c0eb9e4b85a447687db384d4b8d2763b6c2566ec1f',
    ),
    'geoip-telegram': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geoip/telegram.mrs',
      'd121af95b9aeca3d8c29b2112d5e6685b2a6716383df8ae31b5fbb3408c527b3',
    ),
    'geosite-apple': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/apple.mrs',
      '10bda6205fb14ee11341ecd8dd0b4fc51f4b3b347b4296da3c9c5f1cafc431ef',
    ),
    'geosite-bilibili': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/bilibili.mrs',
      '5f5329b62eb0f4f27d900f15b085e1d89dd01f21c2613835fbc76fcecf86e0b8',
    ),
    'geosite-bytedance': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/bytedance.mrs',
      '84f7ab048709e619f26c2d65781f23242135e92c2326f906175353b95abddb27',
    ),
    'geosite-category-ai-chat-!cn': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/category-ai-chat-!cn.mrs',
      '4172d7fd0133ac7ab400f32a8781025d4476734cadea6b50304a4da847a1bceb',
    ),
    'geosite-category-communication': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/category-communication.mrs',
      '602abd3a600a13200c8b10957d57fcef2ac7121c87894bfa996383b017d4a390',
    ),
    'geosite-category-dev-cn': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/category-dev-cn.mrs',
      '58628a9741f57799fc23646562a43f51ab5a617c145859ea2e8f1468a7de7cdd',
    ),
    'geosite-category-dev': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/category-dev.mrs',
      'cbedf4b048a5d609209314508466d52a825c71fe2d157a6a305df4750a550bdf',
    ),
    'geosite-category-entertainment': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/category-entertainment.mrs',
      '3b928d3715f72f0ed4e760b7287d4af697776c105e0a88383ff7290f532d8d37',
    ),
    'geosite-category-social-media-!cn': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/category-social-media-!cn.mrs',
      '15391fcc889380e301da6aebc08972a675d9336f06e839f654ed5de98f4ed096',
    ),
    'geosite-epicgames': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/epicgames.mrs',
      '87096a7c01ded9ac4cd8639dbd6871663c1df60b534c78cee34cace1e3b7bd3e',
    ),
    'geosite-geolocation-!cn': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/geolocation-!cn.mrs',
      '58f98525bea5e8eec6efcada11ce12dfa2cf4d7a7918233b912dc6a6668a651f',
    ),
    'geosite-geolocation-cn': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/geolocation-cn.mrs',
      '2a7afa943515597905f24afbd9660585c630598d33f984e76ca086dbc9572d61',
    ),
    'geosite-gfw': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/gfw.mrs',
      '67681102bc1d58a702289eea4ca7e5ca1e1b5b82d6a7098d3f292cd32bb26cea',
    ),
    'geosite-google': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/google.mrs',
      '9ce4574d0e1077a565feef3c3f33de5ab50ac686c62738b039f5849c8db8a3e3',
    ),
    'geosite-microsoft': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/microsoft.mrs',
      '06cff380c68739a6702a2e8f63cc97821291a3817fc8a1f580dedd7dbd884ab5',
    ),
    'geosite-steam': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/steam.mrs',
      'edfe30eb85f9e6b2b480b0a251bf4f72ace6a1b0d63aff584cb8f69698c7ee48',
    ),
    'geosite-steam@cn': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/steam@cn.mrs',
      'fd88dd091178deb2881b1f3be35d0bd0d0e92d912104e989b8b348e9d607e8d9',
    ),
    'geosite-telegram': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/telegram.mrs',
      'ffa4d1d3e8649965e529c1c570d8add75a0d6f70aa8503ece8add841ce48c0e7',
    ),
    'geosite-tencent': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/tencent.mrs',
      '8f22ae5c1eb0ecf5dd5fe0ecf0b7c5ae93f1c798f950904409f054385feb2355',
    ),
    'geosite-tiktok': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/tiktok.mrs',
      '00db2983b3cb4365e56ae8bcdc7f6085caa12d9c4358dbcbb0c75f00ecf4f7bd',
    ),
    'geosite-youtube': (
      'MetaCubeX/meta-rules-dat@13d3b149e3000c7cc9c63101414ffaf77469b8f9/geo/geosite/youtube.mrs',
      'f26438652435269e553a000aea4470288f75b2364169d652c4cdaa8019c436d6',
    ),
  };

  static File _file(Directory root, String name) =>
      File('${root.path}/rule_sets/vpsing/${sources[name]!.$2}.mrs');

  static Future<bool> _valid(File f, String digest) async =>
      await f.exists() &&
      (await sha256.bind(f.openRead()).first).toString() == digest;

  static Future<Map<String, String>> installed(Directory root) async {
    final paths = <String, String>{};
    for (final entry in sources.entries) {
      final f = _file(root, entry.key);
      if (!await _valid(f, entry.value.$2)) return const {};
      paths[entry.key] = f.path;
    }
    return paths;
  }

  static Future<void> install(
    Directory root,
    http.Client client, {
    void Function(int)? progress,
  }) async {
    final entries = sources.entries.toList(growable: false);
    var next = 0;
    var completed = 0;
    Object? firstError;
    MapEntry<String, (String, String)>? takeNext() {
      if (firstError != null || next >= entries.length) return null;
      return entries[next++];
    }

    Future<void> worker() async {
      while (true) {
        final entry = takeNext();
        if (entry == null) return;
        final (source, digest) = entry.value;
        final target = _file(root, entry.key);
        if (!await _valid(target, digest)) {
          await target.parent.create(recursive: true);
          final tmp = File(
            '${target.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
          );
          try {
            for (final url in [
              'https://testingcf.jsdelivr.net/gh/$source',
              'https://raw.githubusercontent.com/${source.replaceFirst("@", "/")}',
            ]) {
              try {
                final response = await client
                    .get(Uri.parse(url))
                    .timeout(const Duration(seconds: 15));
                if (response.statusCode != 200 ||
                    sha256.convert(response.bodyBytes).toString() != digest) {
                  continue;
                }
                await tmp.writeAsBytes(response.bodyBytes, flush: true);
                await tmp.rename(target.path);
                break;
              } on http.ClientException {
                continue;
              } on SocketException {
                continue;
              } on TimeoutException {
                continue;
              }
            }
            if (!await _valid(target, digest)) {
              throw FormatException('规则下载或校验失败：${entry.key}');
            }
          } catch (error) {
            firstError ??= error;
            rethrow;
          } finally {
            if (await tmp.exists()) await tmp.delete();
          }
        }
        progress?.call(++completed);
      }
    }

    try {
      await Future.wait(List.generate(4, (_) => worker()));
    } catch (_) {
      for (final entry in sources.keys) {
        final file = _file(root, entry);
        if (await file.exists()) await file.delete();
      }
      rethrow;
    }
  }
}
