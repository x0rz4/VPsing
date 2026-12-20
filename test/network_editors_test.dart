import 'package:vpsing/data/services/advanced_network_settings.dart';
import 'package:vpsing/data/services/advanced_network_settings_validator.dart';
import 'package:vpsing/data/services/app_settings.dart';
import 'package:vpsing/data/storage/memory_key_value_store.dart';
import 'package:vpsing/providers/app_state.dart';
import 'package:vpsing/ui/pages/advanced_network_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/fake_kernel_service.dart';

class _Service extends FakeKernelService {
  @override
  Future<void> updateAdvancedNetworkSettings(
    AdvancedNetworkSettings settings,
  ) async {
    const AdvancedNetworkSettingsValidator().validate(settings);
    AppSettings().advancedNetworkSettings = settings;
  }
}

void main() {
  setUp(() => AppSettings.setStorageForTesting(MemoryKeyValueStore()));
  tearDown(() => AppSettings.setStorageForTesting(null));
  const validator = AdvancedNetworkSettingsValidator();

  test('old profiles keep default pool and new settings round trip', () {
    final old = AdvancedNetworkSettings.fromJson({
      'dnsServer': 'tls://dns.example',
    });
    expect(old.fakeIpRange, '198.18.0.0/16');
    expect(old.dnsHosts, isEmpty);
    final next = old.copyWith(
      extraNameservers: ['1.1.1.1'],
      dnsHosts: {
        '+.home.test': ['192.0.2.3', '::1'],
      },
      fakeIpRange: '198.19.0.0/16',
      fakeIpFilter: ['+.home.test', 'geosite:cn'],
    );
    AppSettings().advancedNetworkSettings = next;
    expect(AppSettings().advancedNetworkSettings.toJson(), next.toJson());
  });

  test(
    'reject invalid pool, bootstrap server, mapping, filters and upstream',
    () {
      for (final settings in const [
        AdvancedNetworkSettings(fakeIpRange: '198.18.1.1/16'),
        AdvancedNetworkSettings(fakeIpRange: '198.18.0.0/31'),
        AdvancedNetworkSettings(fakeIpRange: '::/64'),
        AdvancedNetworkSettings(fakeIpFilter: ['https://bad.test']),
        AdvancedNetworkSettings(
          dnsHosts: {
            'bad.test': ['not-an-ip'],
          },
        ),
        AdvancedNetworkSettings(
          dnsMode: DnsOverrideMode.manual,
          extraNameservers: ['tcp://dns.test'],
        ),
        AdvancedNetworkSettings(
          dnsUpstreamOverrides: {
            'default-nameserver': ['https://dns.test'],
          },
        ),
        AdvancedNetworkSettings(
          dnsUpstreamOverrides: {
            'nameserver-policy': {'a.test': '1.1.1.1:65536'},
          },
        ),
        AdvancedNetworkSettings(
          dnsUpstreamOverrides: {
            'fallback': ['9.9.9.9'],
            'fallback-filter': {'geoip': true, 'geoip-code': 'ABC'},
          },
        ),
      ]) {
        expect(
          () => validator.validate(settings),
          throwsA(isA<AdvancedNetworkSettingsException>()),
          reason: settings.toJson().toString(),
        );
      }
    },
  );

  Future<void> open(WidgetTester t, String name) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 740);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final state = AppState(service: _Service());
    addTearDown(state.dispose);
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: AdvancedNetworkPage()),
      ),
    );
    await t.pumpAndSettle();
    await t.ensureVisible(find.text(name));
    await t.tap(find.text(name));
    await t.pumpAndSettle();
  }

  Finder field(String label) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == label,
  );

  Future<void> scroll(WidgetTester t, Finder f) async {
    if (f.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        f,
        180,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await t.ensureVisible(f);
    await t.pumpAndSettle();
  }

  Future<void> enter(WidgetTester t, String label, String value) async {
    await scroll(t, field(label));
    await t.enterText(field(label), value);
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String label) async {
    await scroll(t, find.text(label));
    await t.tap(find.text(label));
    await t.pumpAndSettle();
  }

  Future<void> save(WidgetTester t) async {
    await t.tap(find.byTooltip('保存'));
    await t.pumpAndSettle();
  }

  testWidgets('manual DNS, fallback and host entries save on small screens', (
    t,
  ) async {
    await open(t, 'DNS');
    await tap(t, '手动');
    await enter(t, '其他主 DNS 服务器', '1.1.1.1\ntls://dns.example');
    await enter(t, '备用 DNS 服务器', '9.9.9.9');
    await enter(t, '引导 DNS', '223.5.5.5');
    await tap(t, '添加 DNS 分流规则');
    await enter(t, '匹配域名', '+.local.test');
    await enter(t, '指定服务器', '192.0.2.1');
    await tap(t, '确定');
    await enter(t, '优先使用备用 DNS 的域名', '+.test');
    await tap(t, '添加 Hosts 映射');
    await enter(t, '匹配域名', 'home.test');
    await enter(t, 'IP 地址', 'bad');
    await tap(t, '确定');
    expect(find.textContaining('需要有效的 IPv4'), findsOneWidget);
    await enter(t, 'IP 地址', '192.0.2.2\n::1');
    await tap(t, '确定');
    await save(t);
    final s = AppSettings().advancedNetworkSettings;
    expect(s.dnsMode, DnsOverrideMode.manual);
    expect(s.extraNameservers, ['1.1.1.1', 'tls://dns.example']);
    expect(s.dnsUpstreamOverrides, {
      'default-nameserver': ['223.5.5.5'],
      'fallback': ['9.9.9.9'],
      'nameserver-policy': {
        '+.local.test': ['192.0.2.1'],
      },
      'fallback-filter': {
        'domain': ['+.test'],
        'geoip': false,
      },
    });
    expect(s.dnsHosts, {
      'home.test': ['192.0.2.2', '::1'],
    });
    await tap(t, 'home.test');
    await enter(t, 'IP 地址', '192.0.2.4');
    await tap(t, '确定');
    await save(t);
    expect(AppSettings().advancedNetworkSettings.dnsHosts['home.test'], [
      '192.0.2.4',
    ]);
    await t.tap(find.byTooltip('移除 home.test'));
    await save(t);
    expect(AppSettings().advancedNetworkSettings.dnsHosts, isEmpty);
  });

  testWidgets('GeoIP, GeoSite and IP filters preserve cache choice', (t) async {
    await open(t, 'DNS');
    await tap(t, '默认');
    await enter(t, '备用 DNS 服务器', '9.9.9.9');
    await enter(t, '需重新查询的 IP 或网段', '192.0.2.0/24');
    await enter(t, 'GeoSite 分类', 'cn');
    await tap(t, 'GeoIP 过滤');
    await enter(t, '国家或地区代码', 'de');
    await tap(t, 'DNS 缓存');
    await save(t);
    final s = AppSettings().advancedNetworkSettings;
    expect(s.dnsCacheEnabled, isFalse);
    expect(s.dnsUpstreamOverrides['fallback-filter'], {
      'geoip': true,
      'geoip-code': 'DE',
      'geosite': ['cn'],
      'ipcidr': ['192.0.2.0/24'],
    });
  });

  testWidgets(
    'subscription uses inherited upstreams while exposing local cache controls',
    (t) async {
      AppSettings().advancedNetworkSettings = const AdvancedNetworkSettings(
        dnsUpstreamOverrides: {
          'fallback': ['9.9.9.9'],
        },
      );
      await open(t, 'DNS');
      expect(find.textContaining('域名分流已支持'), findsOneWidget);
      await scroll(t, find.text('上游与分流跟随订阅'));
      expect(field('备用 DNS 服务器'), findsNothing);
      await tap(t, 'DNS 缓存');
      await save(t);
      final saved = AppSettings().advancedNetworkSettings;
      expect(saved.dnsCacheEnabled, isFalse);
      expect(saved.dnsUpstreamOverrides, {
        'fallback': ['9.9.9.9'],
      });
      expect(saved.dnsMode, DnsOverrideMode.subscription);
    },
  );

  testWidgets('legacy policy opens visually, reset clears overrides only', (
    t,
  ) async {
    AppSettings().advancedNetworkSettings = const AdvancedNetworkSettings(
      dnsMode: DnsOverrideMode.vpsing,
      fakeIpRange: '198.19.0.0/16',
      dnsUpstreamOverrides: {
        'nameserver-policy': {'old.test': '9.9.9.9'},
      },
    );
    await open(t, 'DNS');
    await scroll(t, find.text('old.test'));
    await t.tap(find.byTooltip('恢复默认'));
    await t.pumpAndSettle();
    await save(t);
    final s = AppSettings().advancedNetworkSettings;
    expect(s.dnsMode, DnsOverrideMode.subscription);
    expect(s.dnsUpstreamOverrides, isEmpty);
    expect(s.fakeIpRange, '198.19.0.0/16');
  });

  testWidgets('Fake-IP settings persist independently of DNS mode', (t) async {
    await open(t, 'Fake-IP');
    await enter(t, '虚拟地址池', '198.19.0.0/16');
    await enter(t, '额外排除域名', '+.home.test\n*.local\n*.local');
    await save(t);
    expect(AppSettings().advancedNetworkSettings.fakeIpFilter, [
      '+.home.test',
      '*.local',
    ]);
    await tap(t, '启用 Fake-IP');
    await save(t);
    final s = AppSettings().advancedNetworkSettings;
    expect(s.dnsFakeIpEnabled, isFalse);
    expect(s.fakeIpRange, '198.19.0.0/16');
  });
}
