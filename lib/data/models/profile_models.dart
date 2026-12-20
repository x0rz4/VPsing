/// 与旧插件 `cs_profile` JSON 兼容的订阅模型。
enum ProfileType { local, remote }

enum ProfileFormat {
  links,
  clash,
  singbox,
  unknown;

  static ProfileFormat? fromWire(Object? value) {
    if (value is! String || value.isEmpty) return null;
    return ProfileFormat.values.firstWhere(
      (item) => item.name == value,
      orElse: () => ProfileFormat.unknown,
    );
  }
}

class UserInfo {
  UserInfo({this.upload, this.download, this.total, this.expire});

  int? upload;
  int? download;
  int? total;
  int? expire;

  factory UserInfo.fromJson(Map<String, dynamic> json) => UserInfo(
    upload: _int(json['upload']),
    download: _int(json['download']),
    total: _int(json['total']),
    expire: _int(json['expire']),
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'upload': upload,
    'download': download,
    'total': total,
    'expire': expire,
  };
}

class TypedProfile {
  TypedProfile({
    required this.type,
    required this.path,
    required this.lastUpdated,
    this.autoUpdateInterval,
    this.subscribeUrl,
    this.webPageUrl,
    this.format,
  });

  ProfileType type;
  String path;
  int lastUpdated;
  int? autoUpdateInterval;
  String? subscribeUrl;
  String? webPageUrl;

  /// 原始订阅格式；旧数据没有该字段时为 null，由迁移逻辑推断。
  ProfileFormat? format;

  factory TypedProfile.fromJson(Map<String, dynamic> json) => TypedProfile(
    type: _profileType(json['type']),
    path: json['path']?.toString() ?? '',
    lastUpdated: _int(json['lastUpdated']) ?? 0,
    autoUpdateInterval: _int(json['autoUpdateInterval']),
    subscribeUrl: _string(json['subscribeUrl']),
    webPageUrl: _string(json['webPageUrl']),
    format: ProfileFormat.fromWire(json['format']),
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': type.name,
    'path': path,
    'lastUpdated': lastUpdated,
    'autoUpdateInterval': autoUpdateInterval,
    'subscribeUrl': subscribeUrl,
    'webPageUrl': webPageUrl,
    if (format != null) 'format': format!.name,
  };
}

class Profile {
  Profile({
    required this.id,
    required this.order,
    required this.name,
    required this.typed,
    this.outboundsCount,
    this.userInfo,
  });

  int id;
  int order;
  String name;
  int? outboundsCount;
  TypedProfile typed;
  UserInfo? userInfo;

  factory Profile.fromJson(Map<String, dynamic> json) => Profile(
    id: _int(json['id']) ?? 0,
    order: _int(json['order']) ?? 0,
    name: json['name']?.toString() ?? '',
    outboundsCount: _int(json['outboundsCount']),
    typed: TypedProfile.fromJson(_map(json['typed'])),
    userInfo: _mapOrNull(json['userInfo']) == null
        ? null
        : UserInfo.fromJson(_map(json['userInfo'])),
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'order': order,
    'name': name,
    'outboundsCount': outboundsCount,
    'typed': typed.toJson(),
    if (userInfo != null) 'userInfo': userInfo!.toJson(),
  };

  Profile copyWith({
    int? order,
    String? name,
    int? outboundsCount,
    TypedProfile? typed,
    UserInfo? userInfo,
  }) => Profile(
    id: id,
    order: order ?? this.order,
    name: name ?? this.name,
    outboundsCount: outboundsCount ?? this.outboundsCount,
    typed: typed ?? this.typed,
    userInfo: userInfo ?? this.userInfo,
  );
}

ProfileType _profileType(Object? value) {
  if (value is String && value == ProfileType.remote.name) {
    return ProfileType.remote;
  }
  return ProfileType.local;
}

Map<String, dynamic> _map(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.map((key, item) => MapEntry('$key', item));
  return <String, dynamic>{};
}

Map<String, dynamic>? _mapOrNull(Object? value) {
  final map = _map(value);
  return map.isEmpty ? null : map;
}

String? _string(Object? value) {
  if (value is String) return value;
  if (value is num || value is bool) return '$value';
  return null;
}

int? _int(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(_string(value) ?? '');
}
