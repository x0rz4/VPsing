import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:provider/provider.dart';

import '../../core/app_messenger.dart';
import '../../core/theme/vpsing_theme.dart';
import '../../models/app_models.dart';
import '../../providers/app_state.dart';
import '../widgets/app_surfaces.dart';
import '../widgets/control_card.dart';
import '../widgets/globe/connection_globe.dart';
import '../widgets/ip_chip.dart';
import 'node_management_page.dart';
import 'settings_page.dart';
import 'subscription_sheet.dart';

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final c = VpsingColors.of(context);
    return Scaffold(
      backgroundColor: c.page,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 660),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Header(
                  onSubscriptions: () => showSubscriptionSheet(context),
                  onSettings: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
                  ),
                ),
                const _IpSection(),
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      children: [
                        const SizedBox(height: 8),
                        const _GlobeSection(),
                        const SizedBox(height: 8),
                        const _ControlSection(),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.onSubscriptions, required this.onSettings});

  final VoidCallback onSubscriptions;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final c = VpsingColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: c.surface1,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: c.border1),
            ),
            child: Image.asset('assets/logo.png', fit: BoxFit.contain),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'VPsing',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: c.text1,
                  ),
                ),
                Text(
                  '安静、可靠的 Android 代理客户端',
                  style: TextStyle(fontSize: 11.5, color: c.text5),
                ),
              ],
            ),
          ),
          CircleIconButton(
            icon: Icons.layers_outlined,
            tooltip: '订阅管理',
            onPressed: onSubscriptions,
          ),
          const SizedBox(width: 8),
          CircleIconButton(
            icon: Icons.settings_outlined,
            tooltip: '设置',
            onPressed: onSettings,
          ),
        ],
      ),
    );
  }
}

class _IpSection extends StatelessWidget {
  const _IpSection();

  @override
  Widget build(BuildContext context) => Selector<AppState, _IpView>(
    selector: (_, app) => _IpView(app.ipInfo, app.ipLoading, app.ipRefreshing),
    builder: (context, view, _) => IpChip(
      info: view.info,
      loading: view.loading,
      refreshing: view.refreshing,
      onRefresh: () => context.read<AppState>().refreshIpInfo(),
    ),
  );
}

class _IpView {
  const _IpView(this.info, this.loading, this.refreshing);
  final IpInfo? info;
  final bool loading;
  final bool refreshing;

  @override
  bool operator ==(Object other) =>
      other is _IpView &&
      other.info == info &&
      other.loading == loading &&
      other.refreshing == refreshing;

  @override
  int get hashCode => Object.hash(info, loading, refreshing);
}

class _GlobeSection extends StatelessWidget {
  const _GlobeSection();

  @override
  Widget build(BuildContext context) => Selector<AppState, _GlobeView>(
    selector: (_, app) => _GlobeView(app.phase, app.connectedForListenable),
    builder: (context, view, _) => ConnectionGlobe(
      state: switch (view.phase) {
        ConnectionPhase.connected => ConnState.connected,
        ConnectionPhase.connecting ||
        ConnectionPhase.recovering ||
        ConnectionPhase.disconnecting => ConnState.connecting,
        ConnectionPhase.disconnected || ConnectionPhase.error => ConnState.idle,
      },
      elapsed: context.read<AppState>().connectedFor,
      clock: view.clock,
      onTap: () => _toggleConnection(context),
      maxSize: 320,
    ),
  );
}

class _GlobeView {
  const _GlobeView(this.phase, this.clock);
  final ConnectionPhase phase;
  final ValueListenable<Duration> clock;

  @override
  bool operator ==(Object other) =>
      other is _GlobeView && other.phase == phase && other.clock == clock;

  @override
  int get hashCode => Object.hash(phase, clock);
}

class _ControlSection extends StatelessWidget {
  const _ControlSection();

  @override
  Widget build(BuildContext context) => Selector<AppState, _ControlView>(
    selector: (_, app) =>
        _ControlView(app.mode, app.selectedNode, app.hasSubscription),
    builder: (context, view, _) => ControlCard(
      mode: view.mode,
      onModeChanged: (mode) => context.read<AppState>().selectMode(mode),
      node: view.node,
      onOpenNodes: () => _openNodes(context, hasSubscription: view.hasSubscription),
    ),
  );
}

class _ControlView {
  const _ControlView(this.mode, this.node, this.hasSubscription);
  final ProxyMode mode;
  final ProxyNode? node;
  final bool hasSubscription;

  @override
  bool operator ==(Object other) =>
      other is _ControlView &&
      other.mode == mode &&
      other.node?.id == node?.id &&
      other.node?.latency == node?.latency &&
      other.node?.testing == node?.testing &&
      other.node?.name == node?.name &&
      other.hasSubscription == hasSubscription;

  @override
  int get hashCode => Object.hash(
    mode,
    node?.id,
    node?.latency,
    node?.testing,
    node?.name,
    hasSubscription,
  );
}

Future<void> _toggleConnection(BuildContext context) async {
  final app = context.read<AppState>();
  if (!app.hasSubscription && !app.isConnected) {
    showAppMessage('请先导入订阅');
    await showSubscriptionSheet(context);
    return;
  }
  await app.toggleConnection();
  final message = app.takeFeedback();
  if (context.mounted && message != null) {
    showAppMessage(app.sanitizedLogMessage(message));
  }
}

Future<void> _openNodes(
  BuildContext context, {
  required bool hasSubscription,
}) async {
  if (!hasSubscription) {
    await showSubscriptionSheet(context);
    return;
  }
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => const NodeManagementPage()),
  );
}
