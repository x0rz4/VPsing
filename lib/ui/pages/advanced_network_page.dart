import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_messenger.dart';
import '../../core/theme/vpsing_theme.dart';
import '../../data/services/advanced_network_settings.dart';
import '../../data/services/advanced_network_settings_validator.dart';
import '../../data/services/app_settings.dart';
import '../../providers/app_state.dart';
import '../widgets/app_surfaces.dart';
import '../widgets/kernel_capability_notice.dart';
import 'route_settings_page.dart';

part 'network_editors.dart';

class AdvancedNetworkPage extends StatefulWidget {
  const AdvancedNetworkPage({super.key});

  @override
  State<AdvancedNetworkPage> createState() => _AdvancedNetworkPageState();
}

class _AdvancedNetworkPageState extends State<AdvancedNetworkPage> {
  @override
  Widget build(BuildContext context) {
    final settings = AppSettings().advancedNetworkSettings;
    return _PageFrame(
      title: '高级网络',
      child: ListView(
        children: [
          const KernelCapabilityNotice(),
          const _SectionLabel('配置覆写'),
          _SettingsGroup(
            children: [
              ListTile(
                leading: const Icon(Icons.dns_outlined),
                title: const Text('DNS'),
                subtitle: Text(_dnsSummary(settings), style: _subtle(context)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _open(const _DnsSettingsPage()),
              ),
              ListTile(
                leading: const Icon(Icons.layers_outlined),
                title: const Text('Fake-IP'),
                subtitle: Text(
                  settings.dnsFakeIpEnabled ? settings.fakeIpRange : '已关闭',
                  style: _subtle(context),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _open(const _FakeIpPage()),
              ),
              ListTile(
                leading: const Icon(Icons.hub_outlined),
                title: const Text('TUN 参数'),
                subtitle: Text(
                  settings.tunEnabled
                      ? '自定义 MTU ${settings.tunMtu}'
                      : '使用应用默认参数',
                  style: _subtle(context),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _open(const _TunSettingsPage()),
              ),
              ListTile(
                leading: const Icon(Icons.alt_route),
                title: const Text('路由策略'),
                subtitle: Text(
                  settings.route.enabled
                      ? '${settings.route.rules.where((rule) => rule.enabled).length} 条自定义规则'
                      : '使用订阅配置',
                  style: _subtle(context),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _open(const RouteSettingsPage()),
              ),
            ],
          ),
          const _SectionLabel('生效方式'),
          _SettingsGroup(
            children: [
              ListTile(
                leading: const Icon(Icons.bolt),
                title: const Text('DNS 与分流规则：热重载'),
                subtitle: Text(
                  '通常可以直接应用。更改 IPv6、地址池网段或内核监听参数可能需要重连。',
                  style: _subtle(context),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.restart_alt),
                title: const Text('TUN 参数：重连后生效'),
                subtitle: Text(
                  context.watch<AppState>().isConnected
                      ? 'MTU、接口地址、排除路由由 Android VPN 建立，保存会重连并短暂中断'
                      : 'MTU、接口地址、排除路由在下次连接时生效',
                  style: _subtle(context),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _open(Widget page) async {
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) setState(() {});
  }

  String _dnsSummary(AdvancedNetworkSettings settings) =>
      switch (settings.dnsMode) {
        DnsOverrideMode.subscription => '使用订阅配置',
        DnsOverrideMode.vpsing => 'VPsing 默认',
        DnsOverrideMode.manual =>
          '手动 · ${1 + settings.extraNameservers.length} 个主 DNS',
      };
}

class _DnsSettingsPage extends StatefulWidget {
  const _DnsSettingsPage();

  @override
  State<_DnsSettingsPage> createState() => _DnsSettingsPageState();
}

class _DnsSettingsPageState extends State<_DnsSettingsPage> {
  late DnsOverrideMode _mode;
  late DnsTransport _transport;
  late DnsStrategy _strategy;
  late bool _cacheEnabled;
  late bool _independentCache;
  final _draft = _DnsDraft();
  bool _resetUpstreams = false;
  static const _examples = {
    DnsTransport.https: 'https://1.1.1.1/dns-query',
    DnsTransport.tls: 'tls://1.1.1.1:853',
    DnsTransport.udp: 'udp://1.1.1.1:53',
    DnsTransport.tcp: 'tcp://1.1.1.1:53',
  };
  late TextEditingController _serverController;
  late TextEditingController _clientSubnetController;
  bool _saving = false;

  bool get _overridden => _mode != DnsOverrideMode.subscription;
  bool get _strategyCapable =>
      context.read<AppState>().capabilities.dnsStrategy;
  bool get _cacheCapable =>
      context.read<AppState>().capabilities.dnsCacheControl;
  bool get _subnetCapable =>
      context.read<AppState>().capabilities.dnsClientSubnet;

  @override
  void initState() {
    super.initState();
    _load(AppSettings().advancedNetworkSettings);
  }

  void _load(AdvancedNetworkSettings settings) {
    _mode = settings.dnsMode;
    _transport = settings.dnsTransport;
    _strategy = settings.dnsStrategy;
    _cacheEnabled = settings.dnsCacheEnabled;
    _independentCache = settings.dnsIndependentCache;
    _draft.load(settings);
    _serverController = TextEditingController(text: settings.dnsServer);
    _clientSubnetController = TextEditingController(
      text: settings.dnsClientSubnet,
    );
  }

  @override
  void dispose() {
    _serverController.dispose();
    _clientSubnetController.dispose();
    _draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _PageFrame(
    title: 'DNS',
    actions: [
      IconButton(
        tooltip: '恢复默认',
        onPressed: _saving ? null : _reset,
        icon: const Icon(Icons.restore),
      ),
      IconButton(
        tooltip: '保存',
        onPressed: _saving ? null : _save,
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
          labels: [
            'DNS 客户端子网',
            'DNS 缓存开关',
            'DNS 解析策略',
            '通用 DNS 规则（域名分流已支持）',
            '通用 DNS 响应规则',
          ],
          message: 'DNS 部分能力仅部分生效',
        ),
        const _SectionLabel('策略'),
        _SettingsGroup(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: SizedBox(
                width: double.infinity,
                child: SegmentedButton<DnsOverrideMode>(
                  segments: const [
                    ButtonSegment(
                      value: DnsOverrideMode.subscription,
                      label: Text('订阅'),
                    ),
                    ButtonSegment(
                      value: DnsOverrideMode.vpsing,
                      label: Text('默认'),
                    ),
                    ButtonSegment(
                      value: DnsOverrideMode.manual,
                      label: Text('手动'),
                    ),
                  ],
                  selected: {_mode},
                  onSelectionChanged: (value) =>
                      setState(() => _mode = value.first),
                ),
              ),
            ),
            if (_mode == DnsOverrideMode.manual) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: DropdownButtonFormField<DnsTransport>(
                  key: ValueKey(_transport),
                  initialValue: _transport,
                  decoration: const InputDecoration(labelText: '协议'),
                  items: const [
                    DropdownMenuItem(
                      value: DnsTransport.https,
                      child: Text('DoH (HTTPS)'),
                    ),
                    DropdownMenuItem(
                      value: DnsTransport.tls,
                      child: Text('DoT (TLS)'),
                    ),
                    DropdownMenuItem(
                      value: DnsTransport.udp,
                      child: Text('UDP'),
                    ),
                    DropdownMenuItem(
                      value: DnsTransport.tcp,
                      child: Text('TCP'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    setState(() {
                      _transport = value;
                      _serverController.text = _examples[value]!;
                    });
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: TextFormField(
                  controller: _serverController,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: '主 DNS 服务器',
                    hintText: _examples[_transport],
                  ),
                ),
              ),
              _linesField(
                _draft.extra,
                '其他主 DNS 服务器',
                '223.5.5.5',
                helper:
                    '每行一个地址，主服务器并发查询。可混用 IP、udp://、tcp://、https:// 和 tls://。',
              ),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: DropdownButtonFormField<DnsStrategy>(
                key: ValueKey(_strategy),
                initialValue: _strategy,
                decoration: InputDecoration(
                  labelText: '解析策略',
                  helperText: _strategyCapable
                      ? 'vp_core 控制 AAAA 查询。开启后仍可返回 IPv4。'
                      : '当前内核尚未支持切换',
                  helperMaxLines: 2,
                ),
                items: const [
                  DropdownMenuItem(
                    value: DnsStrategy.preferIpv4,
                    child: Text('优先 IPv4（近似）'),
                  ),
                  DropdownMenuItem(
                    value: DnsStrategy.preferIpv6,
                    child: Text('优先 IPv6（近似）'),
                  ),
                  DropdownMenuItem(
                    value: DnsStrategy.ipv4Only,
                    child: Text('仅 IPv4'),
                  ),
                  DropdownMenuItem(
                    value: DnsStrategy.ipv6Only,
                    child: Text('仅 IPv6（近似）'),
                  ),
                ],
                onChanged: _strategyCapable
                    ? (value) {
                        if (value != null) setState(() => _strategy = value);
                      }
                    : null,
              ),
            ),
          ],
        ),
        if (_overridden && context.read<AppState>().capabilities.dnsPolicy) ...[
          const _SectionLabel('备用与引导 DNS'),
          _SettingsGroup(
            children: [
              _linesField(
                _draft.fallback,
                '备用 DNS 服务器',
                '9.9.9.9',
                helper: '每行一个 IP 或带协议的 DNS 地址。主 DNS 查询失败或命中过滤条件时使用。',
              ),
              _linesField(
                _draft.bootstrap,
                '引导 DNS',
                '223.5.5.5',
                helper: '用于解析上游域名。每行一个 IP，可带端口，例如 1.1.1.1:53。',
              ),
            ],
          ),
          const _SectionLabel('DNS 分流策略'),
          _MappingList(_draft.policy),
          const _SectionLabel('DNS 污染过滤'),
          _SettingsGroup(
            children: [
              _linesField(
                _draft.domain,
                '优先使用备用 DNS 的域名',
                '+.example.com',
                helper: '每行一个域名，包含其子域名。配置过滤条件前请填写备用 DNS。',
              ),
              _linesField(
                _draft.ranges,
                '需重新查询的 IP 或网段',
                '192.0.2.0/24',
                helper: '主 DNS 返回匹配的 IP 时改用备用 DNS，每行一项。',
              ),
              _linesField(
                _draft.sites,
                'GeoSite 分类',
                'cn',
                helper: '每行一个分类。GeoSite 和 GeoIP 需要相应的地理数据库。',
              ),
              SwitchListTile.adaptive(
                title: const Text('GeoIP 过滤'),
                subtitle: Text(
                  '返回地址不属于指定国家或地区时，使用备用 DNS',
                  style: _subtle(context),
                ),
                value: _draft.geo,
                onChanged: (v) => setState(() {
                  _draft.geo = v;
                  _draft.explicitGeo = true;
                }),
              ),
              if (_draft.geo)
                _linesField(
                  _draft.country,
                  '国家或地区代码',
                  'CN',
                  helper: '填写两位字母代码',
                  single: true,
                ),
            ],
          ),
        ] else
          const ListTile(
            title: Text('上游与分流跟随订阅'),
            subtitle: Text('选择默认或手动模式可自定义备用 DNS、引导 DNS、分流和过滤。'),
          ),
        const _SectionLabel('Hosts 域名映射'),
        _MappingList(_draft.hosts, hosts: true),
        const _SectionLabel('缓存与响应'),
        _SettingsGroup(
          children: [
            if (_cacheCapable)
              SwitchListTile.adaptive(
                title: const Text('DNS 缓存'),
                value: _cacheEnabled,
                onChanged: (value) => setState(() => _cacheEnabled = value),
              )
            else
              const ListTile(
                title: Text('DNS 缓存'),
                subtitle: Text('vp_core 自动缓存解析结果，并按有效期更新。'),
              ),
            SwitchListTile.adaptive(
              title: const Text('独立缓存'),
              subtitle: Text(
                _cacheCapable ? '为 DNS 分流规则分别缓存解析结果' : '当前 vp_core 尚未支持',
                style: _subtle(context),
              ),
              value: _independentCache,
              onChanged: _cacheCapable && _cacheEnabled
                  ? (value) => setState(() => _independentCache = value)
                  : null,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: TextFormField(
                controller: _clientSubnetController,
                enabled: _overridden && _subnetCapable,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: '客户端子网（可选）',
                  hintText: '203.0.113.0/24',
                  helperText: _subnetCapable ? null : '当前 vp_core 尚未支持',
                ),
              ),
            ),
          ],
        ),
      ],
    ),
  );

  AdvancedNetworkSettings _candidate() =>
      AppSettings().advancedNetworkSettings.copyWith(
        dnsMode: _mode,
        dnsTransport: _transport,
        dnsServer: _serverController.text.trim(),
        dnsStrategy: _strategy,
        dnsUpstreamOverrides: _overridden
            ? _draft.upstreams()
            : _resetUpstreams
            ? const {}
            : AppSettings().advancedNetworkSettings.dnsUpstreamOverrides,
        extraNameservers: _entries(_draft.extra.text),
        dnsHosts: Map.of(_draft.hosts),
        dnsCacheEnabled: _cacheEnabled,
        dnsIndependentCache: _independentCache,
        dnsClientSubnet: _clientSubnetController.text.trim(),
      );

  Future<void> _save() async {
    setState(() => _saving = true);
    final state = context.read<AppState>();
    try {
      if (await state.saveAdvancedNetworkSettings(_candidate())) {
        _resetUpstreams = false;
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    final message = state.takeFeedback();
    if (message != null) showAppMessage(message);
  }

  void _reset() {
    const defaults = AdvancedNetworkSettings();
    setState(() {
      _mode = defaults.dnsMode;
      _transport = defaults.dnsTransport;
      _strategy = defaults.dnsStrategy;
      _cacheEnabled = defaults.dnsCacheEnabled;
      _independentCache = defaults.dnsIndependentCache;
      _resetUpstreams = true;
      _draft.load(defaults);
      _serverController.text = defaults.dnsServer;
      _clientSubnetController.text = defaults.dnsClientSubnet;
    });
  }
}

class _TunSettingsPage extends StatefulWidget {
  const _TunSettingsPage();

  @override
  State<_TunSettingsPage> createState() => _TunSettingsPageState();
}

class _TunSettingsPageState extends State<_TunSettingsPage> {
  final _formKey = GlobalKey<FormState>();
  late bool _enabled;
  late TunStack _stack;
  late TextEditingController _mtuController;
  late TextEditingController _addressesController;
  late TextEditingController _exclusionsController;
  bool _saving = false;

  bool get _stackCapable => context.read<AppState>().capabilities.tunStack;

  @override
  void initState() {
    super.initState();
    final settings = AppSettings().advancedNetworkSettings;
    _enabled = settings.tunEnabled;
    _stack = settings.tunStack;
    _mtuController = TextEditingController(text: '${settings.tunMtu}');
    _addressesController = TextEditingController(
      text: settings.tunAddresses.join('\n'),
    );
    _exclusionsController = TextEditingController(
      text: settings.tunRouteExclusions.join('\n'),
    );
  }

  @override
  void dispose() {
    _mtuController.dispose();
    _addressesController.dispose();
    _exclusionsController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _PageFrame(
    title: 'TUN 参数',
    actions: [
      IconButton(
        tooltip: '恢复默认',
        onPressed: _saving ? null : _reset,
        icon: const Icon(Icons.restore),
      ),
      IconButton(
        tooltip: '保存',
        onPressed: _saving ? null : _save,
        icon: _saving
            ? const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.save_outlined),
      ),
    ],
    child: Form(
      key: _formKey,
      child: ListView(
        children: [
          const KernelCapabilityNotice(
            labels: ['TUN 协议栈切换'],
            message: 'TUN 协议栈',
          ),
          const _SectionLabel('覆写'),
          _SettingsGroup(
            children: [
              SwitchListTile.adaptive(
                title: const Text('自定义 TUN 参数'),
                subtitle: Text(
                  '关闭时使用应用默认的 MTU、接口地址和路由',
                  style: _subtle(context),
                ),
                value: _enabled,
                onChanged: (value) => setState(() => _enabled = value),
              ),
            ],
          ),
          const _SectionLabel('接口'),
          _SettingsGroup(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: TextFormField(
                  controller: _mtuController,
                  enabled: _enabled,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'MTU'),
                  validator: (value) {
                    if (!_enabled) return null;
                    final mtu = int.tryParse(value ?? '');
                    return mtu != null && mtu >= 1280 && mtu <= 9000
                        ? null
                        : '请输入 1280 到 9000 之间的数值';
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: DropdownButtonFormField<TunStack>(
                  initialValue: _stack,
                  decoration: InputDecoration(
                    labelText: '协议栈',
                    helperText: _stackCapable ? null : '当前 vp_core 尚未支持切换',
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: TunStack.system,
                      child: Text('System'),
                    ),
                    DropdownMenuItem(
                      value: TunStack.gvisor,
                      child: Text('gVisor'),
                    ),
                    DropdownMenuItem(
                      value: TunStack.mixed,
                      child: Text('Mixed'),
                    ),
                  ],
                  onChanged: _enabled && _stackCapable
                      ? (value) {
                          if (value != null) setState(() => _stack = value);
                        }
                      : null,
                ),
              ),
              const ListTile(
                title: Text('VPN 路由'),
                subtitle: Text('连接时由 Android 安装 VPN 路由，断开时移除。'),
              ),
              const ListTile(
                title: Text('启动失败处理'),
                subtitle: Text('TUN 或显式配置的 DNS 监听启动失败时，内核会报告错误并中止启动。'),
              ),
            ],
          ),
          const _SectionLabel('流量识别'),
          _SettingsGroup(
            children: [
              const ListTile(
                title: Text('自动识别目标域名'),
                subtitle: Text(
                  '对于部分以 IP 为目标的连接，vp_core 会尝试从 TLS、HTTP 或 QUIC '
                  '识别域名。识别成功后使用该域名作为连接目标。',
                ),
              ),
            ],
          ),
          const _SectionLabel('地址与路由'),
          _SettingsGroup(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: TextFormField(
                  controller: _addressesController,
                  enabled: _enabled,
                  minLines: 2,
                  maxLines: 4,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: '接口地址',
                    hintText: '172.19.0.1/30',
                  ),
                  validator: (value) => _enabled && _lines(value ?? '').isEmpty
                      ? '至少需要一个地址'
                      : null,
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: TextFormField(
                  controller: _exclusionsController,
                  enabled: _enabled,
                  minLines: 2,
                  maxLines: 4,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: '排除路由（可选）',
                    helperText: 'Android 13 及以上支持排除指定网段。',
                    hintText: '192.168.0.0/16',
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  AdvancedNetworkSettings _candidate() =>
      AppSettings().advancedNetworkSettings.copyWith(
        tunEnabled: _enabled,
        tunMtu: int.tryParse(_mtuController.text) ?? 1400,
        tunStack: _stack,
        tunAddresses: _lines(_addressesController.text),
        tunRouteExclusions: _lines(_exclusionsController.text),
      );

  List<String> _lines(String value) => value
      .split(RegExp(r'[,\n]'))
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty)
      .toList();

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _saving = true);
    final state = context.read<AppState>();
    await state.saveAdvancedNetworkSettings(_candidate());
    final message = state.takeFeedback();
    if (message != null) showAppMessage(message);
    if (mounted) setState(() => _saving = false);
  }

  void _reset() {
    const defaults = AdvancedNetworkSettings();
    setState(() {
      _enabled = defaults.tunEnabled;
      _stack = defaults.tunStack;
      _mtuController.text = '${defaults.tunMtu}';
      _addressesController.text = defaults.tunAddresses.join('\n');
      _exclusionsController.text = defaults.tunRouteExclusions.join('\n');
    });
  }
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

TextStyle _subtle(BuildContext context) =>
    TextStyle(color: VpsingColors.of(context).text4, fontSize: 13);
