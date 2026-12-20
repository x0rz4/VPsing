import '../route_settings.dart';

/// Local rules follow user overrides and precede the original subscription.
/// Reuse Android's actual selector instead of referencing desktop group names.
List<String> localRouting({
  required RouteOverrideSettings route,
  required String primary,
  required String? automatic,
  required Map<String, String> files,
  required Map<String, dynamic> providers,
  required Map<String, String> builtIn,
}) {
  final rules = <String>[];
  String target(LocalCategory category) =>
      switch (route.localExits[category] ?? category.fallback) {
        LocalExit.primary => primary,
        LocalExit.automatic => automatic ?? primary,
        LocalExit.direct => 'DIRECT',
        LocalExit.reject => 'REJECT',
      };

  void source(String id, String exit, {bool noResolve = false}) {
    final path = files[id];
    if (path == null) return;
    var tag = 'vpsing-${id.replaceAll("!", "not-").replaceAll("@", "-at-")}';
    while (providers.containsKey(tag)) {
      tag = 'local-$tag';
    }
    providers[tag] = {
      'type': 'file',
      'behavior': id.startsWith('geoip-') ? 'ipcidr' : 'domain',
      'format': 'mrs',
      'path': path,
    };
    rules.add('RULE-SET,$tag,$exit${noResolve ? ",no-resolve" : ""}');
  }

  void suffix(String name, String exit) =>
      rules.add('DOMAIN-SUFFIX,$name,$exit');
  void group(LocalCategory category, List<String> tags, List<String> offline) {
    final exit = target(category);
    for (final tag in tags) {
      source('geosite-$tag', exit);
    }
    if (files.isEmpty) {
      for (final d in offline) {
        suffix(d, exit);
      }
    }
  }

  if (files.containsKey('geoip-private')) {
    source('geoip-private', 'DIRECT', noResolve: true);
  } else {
    rules.addAll(const [
      'IP-CIDR,10.0.0.0/8,DIRECT,no-resolve',
      'IP-CIDR,127.0.0.0/8,DIRECT,no-resolve',
      'IP-CIDR,169.254.0.0/16,DIRECT,no-resolve',
      'IP-CIDR,172.16.0.0/12,DIRECT,no-resolve',
      'IP-CIDR,192.168.0.0/16,DIRECT,no-resolve',
      'IP-CIDR6,::1/128,DIRECT,no-resolve',
      'IP-CIDR6,fc00::/7,DIRECT,no-resolve',
      'IP-CIDR6,fe80::/10,DIRECT,no-resolve',
    ]);
  }
  if (route.blockAds) {
    source('ads-awavenue', 'REJECT');
    source('anti-ad', 'REJECT');
    rules.addAll(const [
      'DOMAIN,fraud-detection.engine.miui.com,REJECT',
      'DOMAIN,flash.sec.miui.com,REJECT',
      'DOMAIN,dm.wo.com.cn,REJECT',
    ]);
  }
  if (route.blockPcdn) {
    for (final domain in const [
      'mcdn.bilivideo.cn',
      'mcdn.bilivideo.com',
      'ppio.bilivideo.com',
      'kodo.bilivideo.com',
      'mountaintoys.cn',
      'szbdyd.com',
      'jdcloudcdn.com',
    ]) {
      suffix(domain, 'REJECT');
    }
  }
  group(
    LocalCategory.ai,
    ['category-ai-chat-!cn'],
    [
      'openai.com',
      'chatgpt.com',
      'oaistatic.com',
      'oaiusercontent.com',
      'claude.ai',
      'anthropic.com',
      'gemini.google.com',
    ],
  );
  group(
    LocalCategory.social,
    ['telegram'],
    ['telegram.org', 't.me', 'telegram.me'],
  );
  source('geoip-telegram', target(LocalCategory.social), noResolve: true);
  group(
    LocalCategory.social,
    ['category-communication', 'category-social-media-!cn'],
    ['discord.com', 'whatsapp.com', 'x.com', 'twitter.com', 'instagram.com'],
  );
  source('geosite-steam@cn', 'DIRECT');
  if (files.isEmpty) suffix('steamchina.com', 'DIRECT');
  group(
    LocalCategory.games,
    ['steam', 'epicgames'],
    [
      'steampowered.com',
      'steamcommunity.com',
      'steamstatic.com',
      'epicgames.com',
    ],
  );
  group(
    LocalCategory.media,
    ['youtube', 'tiktok', 'category-entertainment'],
    [
      'youtube.com',
      'youtu.be',
      'googlevideo.com',
      'ytimg.com',
      'tiktok.com',
      'netflix.com',
      'nflxvideo.net',
    ],
  );

  final domestic = target(LocalCategory.domestic);
  for (final domain in const [
    "115.com",
    "115cdn.com",
    "115img.com",
    "anxia.com",
    "bilivideo.com",
    "biliapi.com",
    "biliapi.net",
    "hdslb.com",
    "zijieapi.com",
    "snssdk.com",
    "bytegecko.com",
    "ecombdapi.com",
    "ecombdimg.com",
    "weixin.qq.com",
    "3g.qq.com",
    "126.com",
    "126.net",
    "127.net",
    "163.com",
    "360buyimg.com",
    "jd.com",
    "taobao.com",
    "tmall.com",
    "amap.com",
    "autonavi.com",
    "bdimg.com",
    "bdstatic.com",
    "qcloud.com",
    "gtimg.com",
    "meituan.com",
    "meituan.net",
    "dianping.com",
    "zhihu.com",
    "zhimg.com",
    "weibo.com",
    "sinaimg.cn",
    "youku.com",
    "ykimg.com",
    "iqiyi.com",
    "qiyipic.com",
    "ximalaya.com",
    "xmcdn.com",
    "youdao.com",
    "csdn.net",
    "smzdm.com",
    "sspai.com",
  ]) {
    suffix(domain, domestic);
  }
  group(
    LocalCategory.domestic,
    ['bilibili', 'bytedance', 'tencent', 'category-dev-cn'],
    ['bilibili.com', 'qq.com', 'douyin.com', 'gitee.com'],
  );
  group(
    LocalCategory.developer,
    ['category-dev'],
    [
      'github.com',
      'githubusercontent.com',
      'githubassets.com',
      'gitlab.com',
      'npmjs.org',
    ],
  );
  group(
    LocalCategory.google,
    ['google'],
    ['google.com', 'googleapis.com', 'gstatic.com'],
  );
  source('geoip-google', target(LocalCategory.google), noResolve: true);
  group(
    LocalCategory.microsoft,
    ['microsoft'],
    ['microsoft.com', 'windows.com', 'office.com', 'live.com'],
  );
  group(
    LocalCategory.apple,
    ['apple'],
    ['apple.com', 'icloud.com', 'mzstatic.com'],
  );
  source('geosite-geolocation-!cn', primary);
  source('geosite-gfw', primary);
  source('geosite-geolocation-cn', domestic);
  suffix('cn', domestic);
  if (files.isEmpty && builtIn.containsKey('geosite-cn')) {
    rules.add('RULE-SET,geosite-cn,$domestic');
  }
  if (files.containsKey('geoip-cn')) {
    source('geoip-cn', domestic);
  } else if (builtIn.containsKey('geoip-cn')) {
    rules.add('RULE-SET,geoip-cn,$domestic');
  }
  return rules;
}
