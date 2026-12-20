import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/vpsing_theme.dart';
import '../../providers/app_state.dart';

/// 高级网络页共用的内核能力限制提示。
class KernelCapabilityNotice extends StatelessWidget {
  const KernelCapabilityNotice({
    super.key,
    this.labels = const [],
    this.message = '当前 vp_core 内核能力限制',
  });

  final List<String> labels;
  final String message;

  @override
  Widget build(BuildContext context) {
    final unsupported = context
        .watch<AppState>()
        .capabilities
        .unsupportedAdvancedLabels;
    final selected = labels.isEmpty
        ? unsupported
        : unsupported.where(labels.contains).toList(growable: false);
    if (selected.isEmpty) return const SizedBox.shrink();
    final colors = VpsingColors.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: colors.surface1,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.border1),
      ),
      child: ListTile(
        leading: Icon(Icons.info_outline, color: colors.text3),
        title: Text(message),
        subtitle: Text(
          '暂不可用：${selected.join('、')}。已保存的值会保留，但不会生效；'
          '后续内核或插件补齐后可直接启用。',
          style: TextStyle(color: colors.text4, fontSize: 13),
        ),
      ),
    );
  }
}
