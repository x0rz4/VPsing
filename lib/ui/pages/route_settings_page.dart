import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import '../../data/services/local_rule_pack.dart';

import '../../core/app_messenger.dart';
import '../../core/theme/vpsing_theme.dart';
import '../../data/services/app_settings.dart';
import '../../data/services/route_settings.dart';
import '../../providers/app_state.dart';
import '../widgets/app_surfaces.dart';
import '../widgets/kernel_capability_notice.dart';

class RouteSettingsPage extends StatefulWidget {
  const RouteSettingsPage({super.key});

  @override
  State<RouteSettingsPage> createState() => _RouteSettingsPageState();
}

class _RouteSettingsPageState extends State<RouteSettingsPage> {
  late RouteOverrideSettings _settings;
  List<String> _outbounds = const [];
  bool _saving = false;
  http.Client? _download;
  bool _installed = false;
  int _completed = 0;

  @override
  void dispose() {
    _download?.close();
    super.dispose();
  }

  Future<void> _checkPack() async {
    try {
      final files = await LocalRulePack.installed(
        await getApplicationDocumentsDirectory(),
      );
      if (mounted && _download == null) {
        setState(() => _installed = files.isNotEmpty);
      }
    } catch (_) {
      // Built-in rules are usable even when the optional cache is inaccessible.
    }
  }

  Future<void> _installPack() async {
    final client = http.Client();
    setState(() {
      _download = client;
      _completed = 0;
    });
    try {
      final root = await getApplicationDocumentsDirectory();
      if (!mounted) return;
      await LocalRulePack.install(
        root,
        client,
        progress: (n) {
          if (mounted) setState(() => _completed = n);
        },
      );
      if (mounted) {
        setState(() => _installed = true);
        showAppMessage('规则包已校验，点击保存应用到当前配置');
      }
    } catch (_) {
      if (mounted) showAppMessage('下载未完成，仍可使用内置规则。重试会复用已校验的文件。');
    } finally {
      client.close();
      if (mounted) setState(() => _download = null);
    }
  }

  @override
  void initState() {
    super.initState();
    _settings = AppSettings().advancedNetworkSettings.route;
    _checkPack();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadOutbounds());
  }

  Future<void> _loadOutbounds() async {
    final values = await context.read<AppState>().availableRouteOutbounds();
    if (!mounted) return;
    setState(() => _outbounds = values);
  }

  bool get _routeSupported =>
      context.read<AppState>().capabilities.structuredRoute;
  bool get _canEdit => _routeSupported && _settings.enabled;

  List<String> get _outboundOptions {
    final values = <String>{..._outbounds};
    final finalOutbound = _settings.finalOutbound.trim();
    if (finalOutbound.isNotEmpty) values.add(finalOutbound);
    for (final rule in _settings.rules) {
      final outbound = rule.outbound.trim();
      if (outbound.isNotEmpty) values.add(outbound);
    }
    return values.toList(growable: false);
  }

  @override
  Widget build(BuildContext context) => _PageFrame(
    title: '路由策略',
    actions: [
      IconButton(
        tooltip: '恢复默认',
        onPressed: _saving ? null : _reset,
        icon: const Icon(Icons.restore),
      ),
      IconButton(
        tooltip: '保存',
        onPressed: _saving || _download != null || !_routeSupported
            ? null
            : _save,
        icon: _saving
            ? const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.save_outlined),
      ),
    ],
    child: ListView(
      children: [
        const KernelCapabilityNotice(
          labels: ['结构化路由覆写'],
          message: '结构化路由暂不可编辑',
        ),
        const _SectionLabel('覆写'),
        _SettingsGroup(
          children: [
            SwitchListTile.adaptive(
              title: const Text('自定义路由策略'),
              subtitle: Text(
                _routeSupported ? '关闭时完整保留订阅配置' : '当前 vp_core 尚未支持',
                style: _subtle(context),
              ),
              value: _settings.enabled,
              onChanged: _routeSupported
                  ? (value) => setState(
                      () => _settings = _settings.copyWith(enabled: value),
                    )
                  : null,
            ),
          ],
        ),
        const _SectionLabel('本地分流'),
        _SettingsGroup(
          children: [
            SwitchListTile.adaptive(
              title: const Text('增强本地规则'),
              subtitle: Text(
                '开启后同时启用自定义路由。先匹配手动规则，再匹配私网直连和本地分类，最后沿用订阅规则与默认出口。',
                style: _subtle(context),
              ),
              value: _canEdit && _settings.enhanced,
              onChanged: _routeSupported
                  ? (v) => setState(
                      () => _settings = _settings.copyWith(
                        enabled: v || _settings.enabled,
                        enhanced: v,
                      ),
                    )
                  : null,
            ),
            if (_canEdit && _settings.enhanced) ...[
              ListTile(
                title: Text(
                  _installed
                      ? '分类规则包已就绪'
                      : _download == null
                      ? '下载完整分类规则包'
                      : '正在校验 $_completed / ${LocalRulePack.sources.length}',
                ),
                subtitle: Text(
                  _installed
                      ? '已固定版本，保存在本机。点击保存应用。'
                      : '内置常用域名。可从 jsDelivr 或 GitHub 下载约 1.3 MB 的分类及广告规则，连接时无需下载。',
                  style: _subtle(context),
                ),
                trailing: _download != null
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        _installed
                            ? Icons.check_circle_outline
                            : Icons.download_outlined,
                      ),
                onTap: _download == null && !_installed && !_saving
                    ? _installPack
                    : null,
              ),
              SwitchListTile.adaptive(
                title: const Text('广告拦截'),
                subtitle: Text(
                  _installed
                      ? 'AWAvenue、anti-AD 和内置域名'
                      : '内置指定域名，完整规则包另含 AWAvenue 和 anti-AD',
                  style: _subtle(context),
                ),
                value: _settings.blockAds,
                onChanged: (v) =>
                    setState(() => _settings = _settings.copyWith(blockAds: v)),
              ),
              SwitchListTile.adaptive(
                title: const Text('拦截 PCDN'),
                subtitle: Text(
                  '屏蔽指定 CDN 域名，若视频加载异常可单独关闭',
                  style: _subtle(context),
                ),
                value: _settings.blockPcdn,
                onChanged: (v) => setState(
                  () => _settings = _settings.copyWith(blockPcdn: v),
                ),
              ),
              ExpansionTile(
                title: const Text('分类出口'),
                subtitle: Text(
                  '自动选择使用订阅测速组，无测速组时跟随主策略组',
                  style: _subtle(context),
                ),
                children: [
                  for (final category in LocalCategory.values)
                    ListTile(
                      title: Text(category.label),
                      trailing: DropdownButton<LocalExit>(
                        value:
                            _settings.localExits[category] ?? category.fallback,
                        items: const [
                          DropdownMenuItem(
                            value: LocalExit.primary,
                            child: Text('主策略组'),
                          ),
                          DropdownMenuItem(
                            value: LocalExit.automatic,
                            child: Text('自动选择'),
                          ),
                          DropdownMenuItem(
                            value: LocalExit.direct,
                            child: Text('直连'),
                          ),
                          DropdownMenuItem(
                            value: LocalExit.reject,
                            child: Text('拒绝'),
                          ),
                        ],
                        onChanged: (v) {
                          if (v != null) {
                            setState(
                              () => _settings = _settings.copyWith(
                                localExits: {
                                  ..._settings.localExits,
                                  category: v,
                                },
                              ),
                            );
                          }
                        },
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
        const _SectionLabel('基础策略'),
        _SettingsGroup(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: DropdownButtonFormField<String>(
                key: ValueKey(
                  '${_settings.finalOutbound}:${_outboundOptions.join(',')}',
                ),
                initialValue: _settings.finalOutbound,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '默认出口'),
                items: [
                  const DropdownMenuItem(value: '', child: Text('沿用订阅')),
                  ..._outboundOptions.map(
                    (outbound) => DropdownMenuItem(
                      value: outbound,
                      child: Text(outbound, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ],
                onChanged: _canEdit
                    ? (value) => setState(
                        () => _settings = _settings.copyWith(
                          finalOutbound: value ?? '',
                        ),
                      )
                    : null,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: DropdownButtonFormField<RouteIpMode>(
                initialValue: _settings.ipMode,
                decoration: const InputDecoration(
                  labelText: '目标 IP 版本',
                  helperText: '仅匹配已知的目标 IP。',
                ),
                items: const [
                  DropdownMenuItem(
                    value: RouteIpMode.dualStack,
                    child: Text('IPv4 + IPv6'),
                  ),
                  DropdownMenuItem(
                    value: RouteIpMode.ipv4Only,
                    child: Text('仅 IPv4'),
                  ),
                  DropdownMenuItem(
                    value: RouteIpMode.ipv6Only,
                    child: Text('仅 IPv6'),
                  ),
                ],
                onChanged: _canEdit
                    ? (value) {
                        if (value == null) return;
                        setState(
                          () => _settings = _settings.copyWith(ipMode: value),
                        );
                      }
                    : null,
              ),
            ),
            SwitchListTile.adaptive(
              title: const Text('自动探测出口接口'),
              subtitle: const Text('由 Android VPN 管理'),
              value: _settings.autoDetectInterface,
              onChanged: null,
            ),
          ],
        ),
        const _SectionLabel('常用规则'),
        _SettingsGroup(
          children: [
            SwitchListTile.adaptive(
              title: const Text('私有网络直连'),
              value: _settings.enhanced || _settings.privateNetworkDirect,
              onChanged: _canEdit && !_settings.enhanced
                  ? (value) => setState(
                      () => _settings = _settings.copyWith(
                        privateNetworkDirect: value,
                      ),
                    )
                  : null,
            ),
            SwitchListTile.adaptive(
              title: Text(_settings.enhanced ? '国内服务由分类出口管理' : '中国大陆规则直连'),
              value: _settings.enhanced
                  ? (_settings.localExits[LocalCategory.domestic] ??
                            LocalExit.direct) ==
                        LocalExit.direct
                  : _settings.chinaRulesDirect,
              onChanged: _canEdit && !_settings.enhanced
                  ? (value) => setState(
                      () => _settings = _settings.copyWith(
                        chinaRulesDirect: value,
                      ),
                    )
                  : null,
            ),
            SwitchListTile.adaptive(
              title: const Text('阻止 UDP 443'),
              subtitle: const Text('用于限制常见的 QUIC 流量'),
              value: _settings.blockQuic,
              onChanged: _canEdit
                  ? (value) => setState(
                      () => _settings = _settings.copyWith(blockQuic: value),
                    )
                  : null,
            ),
          ],
        ),
        _SectionLabelWithAction(
          label: '自定义规则',
          onAdd: _canEdit ? _addRule : null,
        ),
        _SettingsGroup(
          children: [
            if (_settings.rules.isEmpty)
              ListTile(
                leading: const Icon(Icons.rule_outlined),
                title: const Text('暂无自定义规则'),
                enabled: false,
              )
            else
              ReorderableListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                itemCount: _settings.rules.length,
                onReorder: _canEdit ? _reorderRules : (_, _) {},
                itemBuilder: (context, index) {
                  final rule = _settings.rules[index];
                  return ListTile(
                    key: ValueKey(rule),
                    leading: Checkbox(
                      value: rule.enabled,
                      onChanged: _canEdit
                          ? (value) => _replaceRule(
                              index,
                              rule.copyWith(enabled: value ?? false),
                            )
                          : null,
                    ),
                    title: Text('${index + 1}. ${_matchLabel(rule.match)}'),
                    subtitle: Text(
                      '${rule.values.join('、')} → ${_actionLabel(rule)}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: _subtle(context),
                    ),
                    trailing: ReorderableDragStartListener(
                      index: index,
                      enabled: _canEdit,
                      child: const Padding(
                        padding: EdgeInsets.all(12),
                        child: Icon(Icons.drag_handle),
                      ),
                    ),
                    enabled: _canEdit,
                    onTap: _canEdit ? () => _editRule(index) : null,
                  );
                },
              ),
          ],
        ),
      ],
    ),
  );

  String _actionLabel(CustomRouteRule rule) =>
      rule.action == RouteRuleAction.reject
      ? '拒绝'
      : (rule.outbound.isEmpty ? '默认出口' : rule.outbound);

  Future<void> _addRule() async {
    final result = await Navigator.of(context).push<_RouteRuleEditResult>(
      MaterialPageRoute(
        builder: (_) => _RouteRuleEditorPage(
          rule: const CustomRouteRule(),
          outbounds: _outboundOptions,
          allowDelete: false,
        ),
      ),
    );
    if (result?.rule == null || !mounted) return;
    setState(
      () => _settings = _settings.copyWith(
        rules: [..._settings.rules, result!.rule!],
      ),
    );
  }

  Future<void> _editRule(int index) async {
    final result = await Navigator.of(context).push<_RouteRuleEditResult>(
      MaterialPageRoute(
        builder: (_) => _RouteRuleEditorPage(
          rule: _settings.rules[index],
          outbounds: _outboundOptions,
          allowDelete: true,
        ),
      ),
    );
    if (result == null || !mounted) return;
    if (result.deleted) {
      final rules = [..._settings.rules]..removeAt(index);
      setState(() => _settings = _settings.copyWith(rules: rules));
    } else if (result.rule != null) {
      _replaceRule(index, result.rule!);
    }
  }

  void _replaceRule(int index, CustomRouteRule rule) {
    final rules = [..._settings.rules]..[index] = rule;
    setState(() => _settings = _settings.copyWith(rules: rules));
  }

  void _reorderRules(int oldIndex, int newIndex) {
    final rules = [..._settings.rules];
    if (newIndex > oldIndex) newIndex--;
    final rule = rules.removeAt(oldIndex);
    rules.insert(newIndex, rule);
    setState(() => _settings = _settings.copyWith(rules: rules));
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final state = context.read<AppState>();
    final candidate = AppSettings().advancedNetworkSettings.copyWith(
      route: _settings,
    );
    await state.saveAdvancedNetworkSettings(candidate);
    final message = state.takeFeedback();
    if (message != null) showAppMessage(message);
    if (mounted) setState(() => _saving = false);
  }

  void _reset() {
    setState(() => _settings = const RouteOverrideSettings());
  }
}

class _RouteRuleEditorPage extends StatefulWidget {
  const _RouteRuleEditorPage({
    required this.rule,
    required this.outbounds,
    required this.allowDelete,
  });

  final CustomRouteRule rule;
  final List<String> outbounds;
  final bool allowDelete;

  @override
  State<_RouteRuleEditorPage> createState() => _RouteRuleEditorPageState();
}

class _RouteRuleEditorPageState extends State<_RouteRuleEditorPage> {
  final _formKey = GlobalKey<FormState>();
  late bool _enabled;
  late RouteRuleMatch _match;
  late RouteRuleAction _action;
  late String _outbound;
  late TextEditingController _valuesController;

  @override
  void initState() {
    super.initState();
    _enabled = widget.rule.enabled;
    _match = widget.rule.match;
    _action = widget.rule.action;
    _outbound = widget.rule.outbound;
    _valuesController = TextEditingController(
      text: widget.rule.values.join('\n'),
    );
  }

  @override
  void dispose() {
    _valuesController.dispose();
    super.dispose();
  }

  List<String> get _outboundOptions {
    final values = <String>{...widget.outbounds};
    if (_outbound.isNotEmpty) values.add(_outbound);
    return values.toList(growable: false);
  }

  @override
  Widget build(BuildContext context) => _PageFrame(
    title: '路由规则',
    actions: [
      if (widget.allowDelete)
        IconButton(
          tooltip: '删除',
          onPressed: () =>
              Navigator.pop(context, const _RouteRuleEditResult(deleted: true)),
          icon: const Icon(Icons.delete_outline),
        ),
      IconButton(
        tooltip: '保存',
        onPressed: _save,
        icon: const Icon(Icons.save_outlined),
      ),
    ],
    child: Form(
      key: _formKey,
      child: ListView(
        children: [
          const _SectionLabel('状态'),
          _SettingsGroup(
            children: [
              SwitchListTile.adaptive(
                title: const Text('启用规则'),
                value: _enabled,
                onChanged: supportsVpCoreAndroidMatch(_match) || _enabled
                    ? (value) => setState(() => _enabled = value)
                    : null,
              ),
            ],
          ),
          const _SectionLabel('匹配条件'),
          _SettingsGroup(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: DropdownButtonFormField<RouteRuleMatch>(
                  initialValue: _match,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: '类型'),
                  items: RouteRuleMatch.values
                      .map(
                        (match) => DropdownMenuItem(
                          value: match,
                          enabled: supportsVpCoreAndroidMatch(match),
                          child: Text(
                            supportsVpCoreAndroidMatch(match)
                                ? _matchLabel(match)
                                : '${_matchLabel(match)}（Android 暂不支持）',
                          ),
                        ),
                      )
                      .toList(growable: false),
                  onChanged: (value) {
                    if (value != null) setState(() => _match = value);
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: TextFormField(
                  controller: _valuesController,
                  minLines: 2,
                  maxLines: 6,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: '匹配值',
                    hintText: _matchHint(_match),
                  ),
                  validator: (value) =>
                      _values(value ?? '').isEmpty ? '至少需要一个匹配值' : null,
                ),
              ),
            ],
          ),
          const _SectionLabel('处理方式'),
          _SettingsGroup(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<RouteRuleAction>(
                    segments: const [
                      ButtonSegment(
                        value: RouteRuleAction.route,
                        label: Text('出口'),
                      ),
                      ButtonSegment(
                        value: RouteRuleAction.reject,
                        label: Text('拒绝'),
                      ),
                    ],
                    selected: {_action},
                    onSelectionChanged: (value) =>
                        setState(() => _action = value.first),
                  ),
                ),
              ),
              if (_action == RouteRuleAction.route)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  child: DropdownButtonFormField<String>(
                    key: ValueKey('$_outbound:${_outboundOptions.join(',')}'),
                    initialValue: _outbound,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: '出口'),
                    items: [
                      const DropdownMenuItem(value: '', child: Text('默认出口')),
                      ..._outboundOptions.map(
                        (outbound) => DropdownMenuItem(
                          value: outbound,
                          child: Text(
                            outbound,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                    onChanged: (value) =>
                        setState(() => _outbound = value ?? ''),
                  ),
                ),
            ],
          ),
        ],
      ),
    ),
  );

  void _save() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    Navigator.pop(
      context,
      _RouteRuleEditResult(
        rule: widget.rule.copyWith(
          enabled: _enabled,
          match: _match,
          values: _values(_valuesController.text),
          action: _action,
          outbound: _action == RouteRuleAction.route ? _outbound : '',
        ),
      ),
    );
  }
}

class _RouteRuleEditResult {
  const _RouteRuleEditResult({this.rule, this.deleted = false});

  final CustomRouteRule? rule;
  final bool deleted;
}

class _PageFrame extends StatelessWidget {
  const _PageFrame({required this.title, required this.child, this.actions});

  final String title;
  final Widget child;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 660),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
            child: Column(
              children: [
                Row(
                  children: [
                    CircleIconButton(
                      icon: Icons.arrow_back,
                      tooltip: '返回',
                      onPressed: () => Navigator.pop(context),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        title,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    ...?actions,
                  ],
                ),
                const SizedBox(height: 16),
                Expanded(child: child),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
    child: Text(
      label,
      style: TextStyle(color: VpsingColors.of(context).text4, fontSize: 13),
    ),
  );
}

class _SectionLabelWithAction extends StatelessWidget {
  const _SectionLabelWithAction({required this.label, required this.onAdd});

  final String label;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 4, 0, 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              color: VpsingColors.of(context).text4,
              fontSize: 13,
            ),
          ),
        ),
        IconButton(
          tooltip: '新增规则',
          onPressed: onAdd,
          icon: const Icon(Icons.add),
        ),
      ],
    ),
  );
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = VpsingColors.of(context);
    return Material(
      color: colors.surface1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: colors.border1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }
}

List<String> _values(String value) => value
    .split(RegExp(r'[,\n]'))
    .map((item) => item.trim())
    .where((item) => item.isNotEmpty)
    .toSet()
    .toList(growable: false);

String _matchLabel(RouteRuleMatch match) => switch (match) {
  RouteRuleMatch.domain => '完整域名',
  RouteRuleMatch.domainSuffix => '域名后缀',
  RouteRuleMatch.domainKeyword => '域名关键字',
  RouteRuleMatch.ipCidr => 'IP 地址',
  RouteRuleMatch.port => '目标端口',
  RouteRuleMatch.processName => '进程名称',
  RouteRuleMatch.packageName => '应用包名',
  RouteRuleMatch.wifiSsid => 'Wi-Fi SSID',
  RouteRuleMatch.networkType => '网络类型',
  RouteRuleMatch.ipVersion => 'IP 版本',
};

String _matchHint(RouteRuleMatch match) => switch (match) {
  RouteRuleMatch.domain => 'example.com',
  RouteRuleMatch.domainSuffix => '.example.com',
  RouteRuleMatch.domainKeyword => 'example',
  RouteRuleMatch.ipCidr => '203.0.113.0/24',
  RouteRuleMatch.port => '443\n8000-9000',
  RouteRuleMatch.processName => 'example.exe',
  RouteRuleMatch.packageName => 'com.example.app',
  RouteRuleMatch.wifiSsid => 'Office WiFi',
  RouteRuleMatch.networkType => 'wifi\ncellular',
  RouteRuleMatch.ipVersion => '4\n6',
};

TextStyle _subtle(BuildContext context) =>
    TextStyle(color: VpsingColors.of(context).text4, fontSize: 13);
