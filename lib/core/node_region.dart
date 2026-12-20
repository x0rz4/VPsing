import 'package:country_flags/country_flags.dart' as flags;
import 'package:flutter/material.dart';

/// 从订阅节点名称推断地区，仅用于界面标识，不代表实际出口位置。
class NodeRegion {
  const NodeRegion._(this.code, this.name, this.english, [this.aliases = '']);

  final String code, name, english, aliases;

  static const unknown = NodeRegion._('', '未知地区', '');
  static const _regions = [
    NodeRegion._('HK', '香港', 'Hong Kong', 'HongKong|HKG|港岛|港島'),
    NodeRegion._('MO', '澳门', 'Macao', '澳門|Macau'),
    NodeRegion._('TW', '台湾', 'Taiwan', '臺灣|台灣|台北|臺北|高雄|Taipei|TPE'),
    NodeRegion._('JP', '日本', 'Japan', '东京|東京|大阪|Tokyo|Osaka|JPN|NRT'),
    NodeRegion._('SG', '新加坡', 'Singapore', '狮城|獅城|新国|SGP|SIN'),
    NodeRegion._('US', '美国', 'United States', '美國|美国西部|美西|美东|美東|USA|LAX|SFO|NYC|洛杉矶|洛杉磯|西雅图|纽约|紐約|圣何塞|旧金山|Los Angeles|San Jose|New York|Seattle|San Francisco'),
    NodeRegion._('KR', '韩国', 'South Korea', '韓國|首尔|首爾|釜山|Seoul|Korea|Busan|KOR'),
    NodeRegion._('GB', '英国', 'United Kingdom', '英國|伦敦|倫敦|London|UK|GBR'),
    NodeRegion._('DE', '德国', 'Germany', '德國|法兰克福|Frankfurt|DEU'),
    NodeRegion._('FR', '法国', 'France', '法國|巴黎|Paris|FRA'),
    NodeRegion._('NL', '荷兰', 'Netherlands', '荷蘭|阿姆斯特丹|Amsterdam'),
    NodeRegion._('RU', '俄罗斯', 'Russia', '俄羅斯|莫斯科|Moscow'),
    NodeRegion._('CA', '加拿大', 'Canada', '多伦多|温哥华|Toronto|Vancouver'),
    NodeRegion._('AU', '澳大利亚', 'Australia', '澳大利亞|澳洲|悉尼|Sydney|Melbourne'),
    NodeRegion._('ID', '印度尼西亚', 'Indonesia', '印度尼西亞|印尼|雅加达|Jakarta'),
    NodeRegion._('IN', '印度', 'India', '孟买|Mumbai|Delhi'),
    NodeRegion._('TR', '土耳其', 'Turkey', 'Türkiye|Istanbul'),
    NodeRegion._('MY', '马来西亚', 'Malaysia', '馬來西亞|大马|吉隆坡|Kuala Lumpur'),
    NodeRegion._('TH', '泰国', 'Thailand', '泰國|曼谷|Bangkok'),
    NodeRegion._('VN', '越南', 'Vietnam', '河内|胡志明'),
    NodeRegion._('PH', '菲律宾', 'Philippines', '菲律賓|马尼拉|Manila'),
    NodeRegion._('BR', '巴西', 'Brazil', '圣保罗'),
    NodeRegion._('AR', '阿根廷', 'Argentina'),
    NodeRegion._('NZ', '新西兰', 'New Zealand', '新西蘭|紐西蘭|奥克兰|Auckland'),
    NodeRegion._('CH', '瑞士', 'Switzerland', '苏黎世|Zurich'),
    NodeRegion._('SE', '瑞典', 'Sweden', '斯德哥尔摩|Stockholm'),
    NodeRegion._('NO', '挪威', 'Norway', '奥斯陆|Oslo'),
    NodeRegion._('FI', '芬兰', 'Finland', '芬蘭|Helsinki'),
    NodeRegion._('DK', '丹麦', 'Denmark', '丹麥'),
    NodeRegion._('IT', '意大利', 'Italy', '義大利|米兰|Milan'),
    NodeRegion._('ES', '西班牙', 'Spain', '马德里|Madrid'),
    NodeRegion._('PT', '葡萄牙', 'Portugal'),
    NodeRegion._('IE', '爱尔兰', 'Ireland', '愛爾蘭|都柏林|Dublin'),
    NodeRegion._('PL', '波兰', 'Poland', '波蘭|华沙|Warsaw'),
    NodeRegion._('UA', '乌克兰', 'Ukraine', '烏克蘭'),
    NodeRegion._('AE', '阿联酋', 'UAE', '阿聯酋|迪拜|Dubai|United Arab Emirates'),
    NodeRegion._('ZA', '南非', 'South Africa'),
    NodeRegion._('MX', '墨西哥', 'Mexico'),
    NodeRegion._('CN', '中国大陆', 'China', '中国|中國|大陆|大陸|北京|上海|广州|深圳|Beijing|Shanghai'),
  ];

  static final _flag = RegExp(r'[\u{1F1E6}-\u{1F1FF}]{2}', unicode: true);
  static final _byLabel = {
    for (final region in _regions)
      for (final label in [region.code, region.name, region.english, ...region.aliases.split('|')])
        if (label.isNotEmpty) label.toLowerCase(): region,
  };
  // Match independent English words / ISO codes (HK01, not "us" in "Busan").
  static final _labels = RegExp(
    _byLabel.keys.map((label) {
      final escaped = RegExp.escape(label);
      return RegExp('[a-z]').hasMatch(label)
          ? '(?<![a-z])$escaped(?![a-z])'
          : escaped;
    }).join('|'),
  );

  static String cleanName(String name) => name.replaceAll(_flag, '').trim();

  static NodeRegion identify(String name) {
    final flag = _flag.firstMatch(name)?.group(0);
    if (flag != null) {
      final code = String.fromCharCodes(flag.runes.map((r) => r - 0x1F1E6 + 97));
      final region = _byLabel[code];
      if (region != null) return region;
    }
    var result = unknown;
    for (final match in _labels.allMatches(name.toLowerCase())) {
      result = _byLabel[match.group(0)] ?? unknown;
      // 中国香港 / China · Taiwan / CN → JP: prefer the exit label.
      if (result.code != 'CN') break;
    }
    return result;
  }

  Widget badge(double size) => Semantics(
    label: name,
    image: true,
    child: switch (code) {
      '' => Icon(Icons.public, size: size, color: const Color(0xff00e5ff)),
      _ => flags.CountryFlag.fromCountryCode(
        code,
        theme: flags.ImageTheme(width: size, height: size, shape: const flags.Circle()),
      ),
    },
  );
}
