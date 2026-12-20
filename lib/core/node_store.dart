import '../models/app_models.dart';
import 'node_region.dart';

enum NodeOrder {
  original('默认排序'),
  latency('延迟排序');

  const NodeOrder(this.label);
  final String label;
}

/// 节点列表的纯函数查询工具。
///
/// 地区、搜索和排序都只依赖当前订阅解析结果，不保存测速历史。
abstract final class NodeStore {
  static NodeRegion regionFor(ProxyNode node) =>
      regionForName(node.name, node.displayName);

  static NodeRegion regionForName(String name, [String? displayName]) =>
      NodeRegion.identify(displayName ?? name);

  static List<ProxyNode> filter(
    List<ProxyNode> nodes, {
    String query = '',
    NodeOrder order = NodeOrder.original,
  }) {
    final normalized = query.toLowerCase().trim();
    final words = normalized.isEmpty
        ? const <String>[]
        : normalized.split(RegExp(r'\s+'));
    final matches = nodes.where((node) {
      if (words.isEmpty) return true;
      final region = regionFor(node);
      final search = [
        node.displayName,
        node.protocol,
        node.transport,
        region.name,
        region.english,
        region.code,
      ].join(' ').toLowerCase();
      return words.every(search.contains);
    }).toList();
    if (order == NodeOrder.original) return matches;
    final positions = {
      for (final (index, node) in matches.indexed) node: index,
    };
    matches.sort((a, b) {
      if (a.testFailed != b.testFailed) return a.testFailed ? 1 : -1;
      final latency = (a.latency ?? double.infinity).compareTo(
        b.latency ?? double.infinity,
      );
      return latency != 0 ? latency : positions[a]!.compareTo(positions[b]!);
    });
    return matches;
  }
}
