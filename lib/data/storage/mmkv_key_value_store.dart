import 'package:mmkv/mmkv.dart';

import 'key_value_store.dart';

/// MMKV 实现。默认多进程模式，与旧插件 `cs_profile` / `cs_settings` 一致。
class MmkvKeyValueStore implements KeyValueStore {
  MmkvKeyValueStore(String id, {MMKVMode mode = MMKVMode.MULTI_PROCESS_MODE})
    : _mmkv = MMKV(id, mode: mode);

  final MMKV _mmkv;

  @override
  String? getString(String key) => _mmkv.decodeString(key);

  @override
  bool setString(String key, String? value) {
    if (value == null) {
      _mmkv.removeValue(key);
      return true;
    }
    return _mmkv.encodeString(key, value);
  }

  @override
  int getInt(String key, {int defaultValue = 0}) =>
      _mmkv.decodeInt(key, defaultValue: defaultValue);

  @override
  bool setInt(String key, int? value) {
    if (value == null) {
      _mmkv.removeValue(key);
      return true;
    }
    return _mmkv.encodeInt(key, value);
  }

  @override
  bool getBool(String key, {bool defaultValue = false}) =>
      _mmkv.decodeBool(key, defaultValue: defaultValue);

  @override
  bool setBool(String key, bool? value) {
    if (value == null) {
      _mmkv.removeValue(key);
      return true;
    }
    return _mmkv.encodeBool(key, value);
  }

  @override
  double getDouble(String key, {double defaultValue = 0.0}) =>
      _mmkv.decodeDouble(key, defaultValue: defaultValue);

  @override
  bool setDouble(String key, double? value) {
    if (value == null) {
      _mmkv.removeValue(key);
      return true;
    }
    return _mmkv.encodeDouble(key, value);
  }

  @override
  void removeValue(String key) => _mmkv.removeValue(key);

  @override
  void removeValues(List<String> keys) => _mmkv.removeValues(keys);

  @override
  List<String> get allKeys => _mmkv.allKeys;

  @override
  void clearAll() => _mmkv.clearAll();
}
