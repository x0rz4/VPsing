import 'dart:convert';

import '../storage/key_value_store.dart';
import '../storage/mmkv_key_value_store.dart';

enum PerAppProxyMode { disabled, include, exclude }

/// 分应用代理设置，沿用旧插件 `cs_settings` 的键与整数枚举。
class PerAppProxyService {
  PerAppProxyService({KeyValueStore? storage})
    : _storage = storage ?? MmkvKeyValueStore('cs_settings');

  static const _disabled = 0;
  static const _include = 1;
  static const _exclude = 2;

  static const _modeKey = 'per_app_proxy_mode';
  static const _includeKey = 'per_app_proxy_include_list';
  static const _excludeKey = 'per_app_proxy_exclude_list';

  final KeyValueStore _storage;

  PerAppProxyMode get mode => switch (_storage.getInt(_modeKey)) {
    _include => PerAppProxyMode.include,
    _exclude => PerAppProxyMode.exclude,
    _ => PerAppProxyMode.disabled,
  };

  List<String> get selectedPackages {
    final current = mode;
    return current == PerAppProxyMode.disabled
        ? const []
        : packagesFor(current);
  }

  List<String> packagesFor(PerAppProxyMode mode) => switch (mode) {
    PerAppProxyMode.disabled => const [],
    PerAppProxyMode.include => _readList(_includeKey),
    PerAppProxyMode.exclude => _readList(_excludeKey),
  };

  void save({
    required PerAppProxyMode mode,
    required Iterable<String> packages,
  }) {
    if (mode == PerAppProxyMode.disabled) {
      _storage.setInt(_modeKey, _disabled);
      return;
    }
    final key = mode == PerAppProxyMode.include ? _includeKey : _excludeKey;
    final sorted = packages.toSet().toList()..sort();
    _storage.setString(key, jsonEncode(sorted));
    _storage.setInt(
      _modeKey,
      mode == PerAppProxyMode.include ? _include : _exclude,
    );
  }

  List<String> _readList(String key) {
    final raw = _storage.getString(key);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded.whereType<String>().toList();
    } catch (_) {
      return const [];
    }
  }
}
