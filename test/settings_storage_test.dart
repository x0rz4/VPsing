import 'package:vpsing/data/services/per_app_proxy_service.dart';
import 'package:vpsing/data/services/platform_settings_service.dart';
import 'package:vpsing/data/storage/memory_key_value_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('分应用设置沿用旧键与整数枚举', () {
    final store = MemoryKeyValueStore();
    final service = PerAppProxyService(storage: store);
    expect(service.mode, PerAppProxyMode.disabled);

    service.save(mode: PerAppProxyMode.include, packages: ['b', 'a', 'a']);
    expect(store.getInt('per_app_proxy_mode'), 1);
    expect(store.getString('per_app_proxy_include_list'), '["a","b"]');
    expect(service.mode, PerAppProxyMode.include);
    expect(service.selectedPackages, ['a', 'b']);

    service.save(mode: PerAppProxyMode.exclude, packages: ['c']);
    expect(store.getInt('per_app_proxy_mode'), 2);
    expect(service.packagesFor(PerAppProxyMode.include), ['a', 'b']);
    expect(service.packagesFor(PerAppProxyMode.exclude), ['c']);

    service.save(mode: PerAppProxyMode.disabled, packages: const []);
    expect(store.getInt('per_app_proxy_mode'), 0);
    expect(service.selectedPackages, isEmpty);
  });

  test('损坏的应用列表按空处理', () {
    final store = MemoryKeyValueStore()
      ..setInt('per_app_proxy_mode', 1)
      ..setString('per_app_proxy_include_list', 'not-json');

    final service = PerAppProxyService(storage: store);
    expect(service.mode, PerAppProxyMode.include);
    expect(service.selectedPackages, isEmpty);
  });

  test('平台设置默认值与键保持不变', () {
    final store = MemoryKeyValueStore();
    final service = PlatformSettingsService(storage: store);

    expect(service.systemHttpProxyEnabled, isTrue);
    expect(service.dynamicNotificationEnabled, isTrue);

    service.systemHttpProxyEnabled = false;
    service.dynamicNotificationEnabled = false;
    expect(store.getBool('system_proxy_enabled'), isFalse);
    expect(store.getBool('dynamic_notification'), isFalse);
  });
}
