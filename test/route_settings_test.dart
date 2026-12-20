import 'dart:io';
import 'package:vpsing/data/services/advanced_network_settings.dart';
import 'package:vpsing/data/services/local_rule_pack.dart';
import 'package:vpsing/data/services/route_settings.dart';
import 'package:vpsing/data/services/app_settings.dart';
import 'package:vpsing/data/storage/memory_key_value_store.dart';
import 'package:vpsing/providers/app_state.dart';
import 'package:vpsing/ui/pages/route_settings_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'support/fake_kernel_service.dart';

class _Service extends FakeKernelService {
  @override
  Future<void> updateAdvancedNetworkSettings(AdvancedNetworkSettings s) async {
    AppSettings().advancedNetworkSettings = s;
  }
}

void main() {
  setUp(() => AppSettings.setStorageForTesting(MemoryKeyValueStore()));
  tearDown(() => AppSettings.setStorageForTesting(null));
  test('local rules settings persist and old configs remain disabled', () {
    const value = RouteOverrideSettings(
      enabled: true,
      enhanced: true,
      blockAds: false,
      localExits: {LocalCategory.ai: LocalExit.reject},
    );
    expect(
      RouteOverrideSettings.fromJson(value.toJson()).toJson(),
      value.toJson(),
    );
    final old = RouteOverrideSettings.fromJson({'enabled': true});
    expect(old.enhanced, false);
    expect(old.blockAds, true);
  });
  test('pinned rules reject incomplete download', () async {
    expect(LocalRulePack.sources.length, greaterThan(20));
    expect(
      LocalRulePack.sources.values.every(
        (v) => RegExp(r'^[a-f0-9]{64}$').hasMatch(v.$2),
      ),
      true,
    );
    final root = await Directory.systemTemp.createTemp('rules-');
    final client = MockClient((_) async => http.Response('bad', 404));
    addTearDown(() async {
      client.close();
      await root.delete(recursive: true);
    });
    await expectLater(
      LocalRulePack.install(root, client),
      throwsFormatException,
    );
    expect(await LocalRulePack.installed(root), isEmpty);
  });
  testWidgets('attachment rule controls follow the enhancement switch', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(400, 760);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          channel,
          (call) async => Directory.systemTemp.path,
        );
    final app = AppState(service: _Service());
    addTearDown(app.dispose);
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: app,
        child: const MaterialApp(home: RouteSettingsPage()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('增强本地规则'), findsOneWidget);
    expect(find.text('广告拦截'), findsNothing);
    await t.tap(find.text('增强本地规则'));
    await t.pumpAndSettle();
    expect(find.text('广告拦截'), findsOneWidget);
    expect(find.text('拦截 PCDN'), findsOneWidget);
  });
}
