/// 应用自有的键值存储抽象。
///
/// 与旧插件 `KeyValueStorage` 保持同名方法，便于后续替换时最小化改动。
abstract class KeyValueStore {
  String? getString(String key);

  bool setString(String key, String? value);

  int getInt(String key, {int defaultValue = 0});

  bool setInt(String key, int? value);

  bool getBool(String key, {bool defaultValue = false});

  bool setBool(String key, bool? value);

  double getDouble(String key, {double defaultValue = 0.0});

  bool setDouble(String key, double? value);

  void removeValue(String key);

  void removeValues(List<String> keys);

  List<String> get allKeys;

  void clearAll();
}
