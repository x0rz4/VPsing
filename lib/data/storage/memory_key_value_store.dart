import 'key_value_store.dart';

/// 测试与降级用的内存实现。
class MemoryKeyValueStore implements KeyValueStore {
  final Map<String, Object> _values = <String, Object>{};

  @override
  String? getString(String key) => _values[key] as String?;

  @override
  bool setString(String key, String? value) {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
    return true;
  }

  @override
  int getInt(String key, {int defaultValue = 0}) =>
      _values[key] as int? ?? defaultValue;

  @override
  bool setInt(String key, int? value) {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
    return true;
  }

  @override
  bool getBool(String key, {bool defaultValue = false}) =>
      _values[key] as bool? ?? defaultValue;

  @override
  bool setBool(String key, bool? value) {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
    return true;
  }

  @override
  double getDouble(String key, {double defaultValue = 0.0}) =>
      _values[key] as double? ?? defaultValue;

  @override
  bool setDouble(String key, double? value) {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
    return true;
  }

  @override
  void removeValue(String key) => _values.remove(key);

  @override
  void removeValues(List<String> keys) {
    for (final key in keys) {
      _values.remove(key);
    }
  }

  @override
  List<String> get allKeys => _values.keys.toList(growable: false);

  @override
  void clearAll() => _values.clear();
}
