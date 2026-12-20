part of 'advanced_network_page.dart';

List<String> _entries(String text) => text
    .split('\n')
    .map((s) => s.trim())
    .where((s) => s.isNotEmpty)
    .toSet()
    .toList();

String _text(Object? value) =>
    value is List ? value.join('\n') : value?.toString() ?? '';

Widget _linesField(
  TextEditingController controller,
  String label,
  String hint, {
  String helper = '每行一项，留空表示不添加',
  bool single = false,
}) => Padding(
  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
  child: TextFormField(
    controller: controller,
    autocorrect: false,
    enableSuggestions: false,
    minLines: 1,
    maxLines: single ? 1 : 5,
    keyboardType: single ? TextInputType.text : TextInputType.multiline,
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      helperText: helper,
      helperMaxLines: 5,
      errorMaxLines: 3,
    ),
  ),
);

class _DnsDraft {
  final extra = TextEditingController();
  final bootstrap = TextEditingController();
  final fallback = TextEditingController();
  final domain = TextEditingController();
  final ranges = TextEditingController();
  final sites = TextEditingController();
  final country = TextEditingController();
  final hosts = <String, List<String>>{};
  final policy = <String, List<String>>{};
  bool geo = false;
  bool explicitGeo = false;

  void load(AdvancedNetworkSettings settings) {
    final data = settings.dnsUpstreamOverrides;
    final filter = data['fallback-filter'] as Map? ?? const {};
    extra.text = _text(settings.extraNameservers);
    bootstrap.text = _text(data['default-nameserver']);
    fallback.text = _text(data['fallback']);
    domain.text = _text(filter['domain']);
    ranges.text = _text(filter['ipcidr']);
    sites.text = _text(filter['geosite']);
    country.text = filter['geoip-code'] ?? 'CN';
    geo =
        filter['geoip'] == true ||
        (filter.isNotEmpty && !filter.containsKey('geoip'));
    explicitGeo = filter.containsKey('geoip');
    hosts
      ..clear()
      ..addAll(settings.dnsHosts);
    policy.clear();
    (data['nameserver-policy'] as Map? ?? const {}).forEach((key, value) {
      policy[key] = _entries(_text(value));
    });
  }

  Map<String, dynamic> upstreams() {
    final backups = _entries(fallback.text);
    final bootstrapServers = _entries(bootstrap.text);
    final filter = <String, dynamic>{};
    for (final field in {
      'domain': domain,
      'ipcidr': ranges,
      'geosite': sites,
    }.entries) {
      final values = _entries(field.value.text);
      if (values.isNotEmpty) filter[field.key] = values;
    }
    // vp_core enables GeoIP by default when a filter is present.
    if (geo || filter.isNotEmpty || (explicitGeo && backups.isNotEmpty)) {
      filter['geoip'] = geo;
      if (geo) filter['geoip-code'] = country.text.trim().toUpperCase();
    }
    return {
      if (bootstrapServers.isNotEmpty) 'default-nameserver': bootstrapServers,
      if (backups.isNotEmpty) 'fallback': backups,
      if (filter.isNotEmpty) 'fallback-filter': filter,
      if (policy.isNotEmpty)
        'nameserver-policy': Map<String, dynamic>.from(policy),
    };
  }

  void dispose() {
    for (final c in [
      extra,
      bootstrap,
      fallback,
      domain,
      ranges,
      sites,
      country,
    ]) {
      c.dispose();
    }
  }
}

class _MappingList extends StatefulWidget {
  const _MappingList(this.entries, {this.hosts = false});
  final Map<String, List<String>> entries;
  final bool hosts;
  @override
  State<_MappingList> createState() => _MappingListState();
}

class _MappingListState extends State<_MappingList> {
  Future<void> _edit([String? key]) async {
    final result = await showDialog<MapEntry<String, List<String>>>(
      context: context,
      builder: (_) => _MappingDialog(widget.entries, key, widget.hosts),
    );
    if (result == null || !mounted) return;
    setState(() {
      widget.entries.remove(key);
      widget.entries[result.key] = result.value;
    });
  }

  @override
  Widget build(BuildContext context) => _SettingsGroup(
    children: [
      for (final entry in widget.entries.entries)
        ListTile(
          title: Text(entry.key, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            entry.value.join('、'),
            style: _subtle(context),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => _edit(entry.key),
          trailing: IconButton(
            tooltip: '移除 ${entry.key}',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => setState(() => widget.entries.remove(entry.key)),
          ),
        ),
      ListTile(
        leading: const Icon(Icons.add),
        title: Text(widget.hosts ? '添加 Hosts 映射' : '添加 DNS 分流规则'),
        subtitle: Text(
          widget.hosts ? '优先于订阅同名映射和 Fake-IP，适用于所有模式' : '指定域名及其子域名使用的 DNS 服务器',
          style: _subtle(context),
        ),
        onTap: () => _edit(),
      ),
    ],
  );
}

class _MappingDialog extends StatefulWidget {
  const _MappingDialog(this.entries, this.original, this.hosts);
  final Map<String, List<String>> entries;
  final String? original;
  final bool hosts;
  @override
  State<_MappingDialog> createState() => _MappingDialogState();
}

class _MappingDialogState extends State<_MappingDialog> {
  late final name = TextEditingController(text: widget.original);
  late final targets = TextEditingController(
    text: _text(widget.entries[widget.original]),
  );
  String? error;

  @override
  void dispose() {
    name.dispose();
    targets.dispose();
    super.dispose();
  }

  void _submit() {
    final key = name.text.trim();
    final values = _entries(targets.text);
    try {
      if (widget.entries.keys.any(
        (e) => e != widget.original && e.toLowerCase() == key.toLowerCase(),
      )) {
        throw const AdvancedNetworkSettingsException('已存在同名规则，请编辑原规则');
      }
      if (values.isEmpty) {
        throw const AdvancedNetworkSettingsException('请至少填写一个地址');
      }
      const AdvancedNetworkSettingsValidator().validate(
        widget.hosts
            ? AdvancedNetworkSettings(dnsHosts: {key: values})
            : AdvancedNetworkSettings(
                dnsUpstreamOverrides: {
                  'nameserver-policy': {key: values},
                },
              ),
      );
      Navigator.pop(context, MapEntry(key, values));
    } on AdvancedNetworkSettingsException catch (e) {
      setState(() => error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: VpsingColors.of(context).surface1,
    title: Text(widget.hosts ? 'Hosts 映射' : 'DNS 分流规则'),
    scrollable: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _linesField(
          name,
          '匹配域名',
          'example.com',
          single: true,
          helper: widget.hosts
              ? '支持完整域名、+.example.com 和 *.example.com'
              : '多个域名用英文逗号分隔，也支持 geosite:cn',
        ),
        _linesField(
          targets,
          widget.hosts ? 'IP 地址' : '指定服务器',
          widget.hosts ? '192.0.2.1' : 'https://dns.example/dns-query',
          helper: widget.hosts ? '每行一个 IPv4 或 IPv6 地址' : '每行一个 DNS 地址',
        ),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      TextButton(onPressed: _submit, child: const Text('确定')),
    ],
  );
}

class _FakeIpPage extends StatefulWidget {
  const _FakeIpPage();
  @override
  State<_FakeIpPage> createState() => _FakeIpPageState();
}

class _FakeIpPageState extends State<_FakeIpPage> {
  final range = TextEditingController();
  final filter = TextEditingController();
  late bool enabled;
  bool saving = false;

  void _load(AdvancedNetworkSettings s) {
    enabled = s.dnsFakeIpEnabled;
    range.text = s.fakeIpRange;
    filter.text = _text(s.fakeIpFilter);
  }

  @override
  void initState() {
    super.initState();
    _load(AppSettings().advancedNetworkSettings);
  }

  @override
  void dispose() {
    range.dispose();
    filter.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final state = context.read<AppState>();
    final candidate = AppSettings().advancedNetworkSettings.copyWith(
      dnsFakeIpEnabled: enabled,
      fakeIpRange: range.text.trim(),
      fakeIpFilter: _entries(filter.text),
    );
    setState(() => saving = true);
    try {
      await state.saveAdvancedNetworkSettings(candidate);
      final message = state.takeFeedback();
      if (message != null) showAppMessage(message);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => _PageFrame(
    title: 'Fake-IP',
    actions: [
      IconButton(
        tooltip: '恢复默认',
        onPressed: saving
            ? null
            : () => setState(() => _load(const AdvancedNetworkSettings())),
        icon: const Icon(Icons.restore),
      ),
      IconButton(
        tooltip: '保存',
        onPressed: saving ? null : _save,
        icon: const Icon(Icons.save_outlined),
      ),
    ],
    child: ListView(
      children: [
        const _SectionLabel('虚拟地址'),
        _SettingsGroup(
          children: [
            SwitchListTile.adaptive(
              title: const Text('启用 Fake-IP'),
              subtitle: Text(
                '为匹配的域名分配虚拟地址。关闭后保留自定义设置。',
                style: _subtle(context),
              ),
              value: enabled,
              onChanged: (value) => setState(() => enabled = value),
            ),
            _linesField(
              range,
              '虚拟地址池',
              '198.18.0.0/16',
              single: true,
              helper: '填写 IPv4 网段，避免与局域网和 TUN 接口重叠。更改网段可能触发 VPN 重连。',
            ),
          ],
        ),
        const _SectionLabel('排除域名'),
        _SettingsGroup(
          children: [
            _linesField(
              filter,
              '额外排除域名',
              '+.example.com',
              helper:
                  '每行一项，可用通配符或 geosite:cn。保留订阅排除项、+.lan 和 localhost。GeoSite 需要对应数据库。',
            ),
          ],
        ),
      ],
    ),
  );
}
