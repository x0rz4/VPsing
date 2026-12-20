import '../storage/key_value_store.dart';
import '../storage/mmkv_key_value_store.dart';

/// Android settings consumed directly by the VPN service.
///
/// Keys stay identical to the old plugin (`cs_settings`), so existing users
/// keep their system-proxy and dynamic-notification preferences.
class PlatformSettingsService {
  PlatformSettingsService({KeyValueStore? storage})
    : _store = storage ?? MmkvKeyValueStore('cs_settings');

  static const _systemHttpProxyKey = 'system_proxy_enabled';
  static const _dynamicNotificationKey = 'dynamic_notification';

  final KeyValueStore _store;

  bool get systemHttpProxyEnabled =>
      _store.getBool(_systemHttpProxyKey, defaultValue: true);
  set systemHttpProxyEnabled(bool value) =>
      _store.setBool(_systemHttpProxyKey, value);

  bool get dynamicNotificationEnabled =>
      _store.getBool(_dynamicNotificationKey, defaultValue: true);
  set dynamicNotificationEnabled(bool value) =>
      _store.setBool(_dynamicNotificationKey, value);
}
