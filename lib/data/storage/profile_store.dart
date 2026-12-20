import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/profile_models.dart';
import 'key_value_store.dart';
import 'mmkv_key_value_store.dart';

/// 旧插件 `cs_profile` 使用的键与文件名，必须保持不变。
class ProfileStorageKeys {
  static const String maxId = 'max_id';
  static const String profilePrefix = 'profile_';
  static const String selectedProfileId = 'selected_profile_id';
  static const String runtimeConfigFilename = 'using_config.json';
  static const String runtimeConfigDir = 'vp';
}

/// 订阅元数据与源文件存储，保持 `cs_profile` 的键与文件格式。
class ProfileStore {
  ProfileStore({
    KeyValueStore? storage,
    Future<Directory> Function()? documentsDirectory,
  }) : _storage = storage,
       _documentsDirectory =
           documentsDirectory ?? getApplicationDocumentsDirectory;

  KeyValueStore? _storage;
  final Future<Directory> Function() _documentsDirectory;

  KeyValueStore get storage => _storage ??= MmkvKeyValueStore('cs_profile');

  Future<Directory> storageDirectory() => _documentsDirectory();

  String _profileKey(int id) => '${ProfileStorageKeys.profilePrefix}$id';

  int? get selectedProfileId =>
      storage.getInt(ProfileStorageKeys.selectedProfileId, defaultValue: -1) < 0
      ? null
      : storage.getInt(ProfileStorageKeys.selectedProfileId);

  Profile? getSelectedProfile() {
    final id = selectedProfileId;
    return id == null ? null : getProfile(id);
  }

  bool setSelectedProfile(int id) =>
      storage.setInt(ProfileStorageKeys.selectedProfileId, id);

  int get generateProfileId {
    final id = storage.getInt(ProfileStorageKeys.maxId) + 1;
    storage.setInt(ProfileStorageKeys.maxId, id);
    return id;
  }

  Future<String> profilePath(int id, {String extension = 'json'}) async {
    final dir = Directory(p.join((await storageDirectory()).path, 'profiles'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return p.join(dir.path, '${_profileKey(id)}.$extension');
  }

  Profile? getProfile(int id) {
    final raw = storage.getString(_profileKey(id));
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return Profile.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  List<Profile> getProfiles() {
    final profiles = <Profile>[];
    for (final key in storage.allKeys) {
      if (!key.startsWith(ProfileStorageKeys.profilePrefix)) continue;
      final id = int.tryParse(
        key.substring(ProfileStorageKeys.profilePrefix.length),
      );
      if (id == null) continue;
      final profile = getProfile(id);
      if (profile != null) profiles.add(profile);
    }
    profiles.sort((a, b) => a.order.compareTo(b.order));
    return profiles;
  }

  List<int> getProfileIds() => getProfiles().map((item) => item.id).toList();

  void saveProfile(Profile profile) {
    if (!storage.setString(_profileKey(profile.id), jsonEncode(profile.toJson()))) {
      throw StateError('无法保存订阅索引');
    }
    final maxId = storage.getInt(ProfileStorageKeys.maxId);
    if (profile.id > maxId) {
      storage.setInt(ProfileStorageKeys.maxId, profile.id);
    }
    if (selectedProfileId == null) {
      setSelectedProfile(profile.id);
    }
  }

  void deleteProfile(int id) {
    final profile = getProfile(id);
    storage.removeValue(_profileKey(id));
    if (profile != null) {
      final file = File(profile.typed.path);
      if (file.existsSync()) {
        try {
          file.deleteSync();
        } catch (_) {
          // 源文件可能被外部清理；不阻塞元数据删除。
        }
      }
    }
    if (selectedProfileId == id) {
      final remaining = getProfiles();
      if (remaining.isEmpty) {
        storage.removeValue(ProfileStorageKeys.selectedProfileId);
      } else {
        setSelectedProfile(remaining.first.id);
      }
    }
  }

  void sort(List<Profile> profiles) {
    for (var index = 0; index < profiles.length; index++) {
      final profile = profiles[index];
      profile.order = index;
      storage.setString(_profileKey(profile.id), jsonEncode(profile.toJson()));
    }
  }

  /// vp_core 运行时配置：documents/vp/using_config.json。
  Future<File> runtimeConfig() async {
    final dir = Directory(
      p.join(
        (await storageDirectory()).path,
        ProfileStorageKeys.runtimeConfigDir,
      ),
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File(p.join(dir.path, ProfileStorageKeys.runtimeConfigFilename));
  }

  void clear() => storage.clearAll();
}
