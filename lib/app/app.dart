import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/app_messenger.dart';
import '../core/theme/app_theme.dart';
import '../providers/app_state.dart';
import '../providers/theme_provider.dart';
import '../ui/pages/home_page.dart';

class VpsingApp extends StatefulWidget {
  const VpsingApp({super.key});

  @override
  State<VpsingApp> createState() => _VpsingAppState();
}

/// 前后台切换上报给 AppState：后台暂停轮询与时钟刷新。
class _VpsingAppState extends State<VpsingApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final app = context.read<AppState>();
    switch (state) {
      case AppLifecycleState.resumed:
        app.setAppForeground(true);
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        app.setAppForeground(false);
      case AppLifecycleState.inactive:
        // 下拉通知栏等短暂失焦不算后台，保持轮询。
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = context.watch<ThemeProvider>().mode;
    return MaterialApp(
      title: 'VPsing',
      debugShowCheckedModeBanner: false,
      navigatorKey: appNavigatorKey,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,
      home: const HomePage(),
      builder: (context, child) {
        final brightness = Theme.of(context).brightness;
        final colors = VpsingColors.of(context);
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value:
              (brightness == Brightness.dark
                      ? SystemUiOverlayStyle.light
                      : SystemUiOverlayStyle.dark)
                  .copyWith(
                    statusBarColor: Colors.transparent,
                    systemNavigationBarColor: colors.page,
                    systemNavigationBarDividerColor: Colors.transparent,
                  ),
          child: child!,
        );
      },
    );
  }
}
