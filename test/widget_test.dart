import 'package:vpsing/data/services/app_settings.dart';
import 'package:vpsing/data/storage/memory_key_value_store.dart';
import 'package:vpsing/providers/app_state.dart';
import 'package:vpsing/providers/theme_provider.dart';
import 'package:vpsing/ui/pages/home_page.dart';
import 'package:vpsing/ui/widgets/control_card.dart';
import 'package:vpsing/ui/widgets/globe/connection_globe.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/fake_kernel_service.dart';

Widget _app(AppState state) => MultiProvider(
  providers: [
    ChangeNotifierProvider<AppState>.value(value: state),
    ChangeNotifierProvider(create: (_) => ThemeProvider()),
  ],
  child: const MaterialApp(home: HomePage()),
);

void main() {
  setUp(() => AppSettings.setStorageForTesting(MemoryKeyValueStore()));
  tearDown(() => AppSettings.setStorageForTesting(null));

  testWidgets('empty subscription shows an idle home page', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final app = AppState(service: FakeKernelService());
    await tester.pumpWidget(_app(app));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('VPsing'), findsOneWidget);
    expect(find.text('未连接'), findsOneWidget);
    expect(find.text('已连接'), findsNothing);
    expect(find.byType(ConnectionGlobe), findsOneWidget);
    expect(find.byType(ControlCard), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    app.dispose();
  });

  testWidgets('globe waits for the controller and exposes the failure state', (tester) async {
    var taps = 0;
    Future<void> show(ConnState state) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ConnectionGlobe(
        state: state, elapsed: const Duration(seconds: 81), onTap: () => taps++,
      ))));
      await tester.pump(const Duration(milliseconds: 350));
    }
    await show(ConnState.connecting);
    await tester.tap(find.text('连接中'));
    await tester.pump(const Duration(seconds: 5));
    expect(taps, 1);
    expect(find.text('已连接'), findsNothing);
    await show(ConnState.idle);
    await show(ConnState.connected);
    expect(find.text('00:01:21'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('globe clock follows its own notifier', (tester) async {
    final clock = ValueNotifier<Duration>(const Duration(seconds: 5));
    addTearDown(clock.dispose);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ConnectionGlobe(
      state: ConnState.connected, elapsed: Duration.zero,
      clock: clock, onTap: () {},
    ))));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('00:00:05'), findsOneWidget);
    clock.value = const Duration(seconds: 61);
    await tester.pump(const Duration(milliseconds: 260));
    expect(find.text('00:01:01'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('home sections rebuild only when their own slice changes', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final app = AppState(service: FakeKernelService());
    addTearDown(app.dispose);
    await tester.pumpWidget(_app(app));
    await tester.pump(const Duration(seconds: 2));
    final globe = tester.widget<ConnectionGlobe>(find.byType(ConnectionGlobe));
    final card = tester.widget<ControlCard>(find.byType(ControlCard));

    await tester.pump(const Duration(milliseconds: 400));
    expect(identical(tester.widget<ConnectionGlobe>(find.byType(ConnectionGlobe)), globe),
        isTrue);
    expect(identical(tester.widget<ControlCard>(find.byType(ControlCard)), card), isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
