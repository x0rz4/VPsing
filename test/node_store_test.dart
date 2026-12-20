import 'package:vpsing/core/node_store.dart';
import 'package:vpsing/models/app_models.dart';
import 'package:flutter_test/flutter_test.dart';

ProxyNode _node(
  String id,
  String name, {
  int? latency,
  bool failed = false,
  String protocol = 'VLESS',
  String transport = 'ws',
}) => ProxyNode(
  id: id,
  name: name,
  country: '',
  flag: '',
  protocol: protocol,
  transport: transport,
  latency: latency,
  testFailed: failed,
);

void main() {
  test('identifies regions from Chinese, English and flag labels', () {
    expect(NodeStore.regionForName('香港 01').code, 'HK');
    expect(NodeStore.regionForName('Tokyo Premium').code, 'JP');
    expect(NodeStore.regionForName('🇺🇸 Los Angeles').code, 'US');
    expect(NodeStore.regionForName('unknown node').code, '');
  });

  test('searches by display name, protocol, transport and region', () {
    final nodes = [
      _node('1', 'Hong Kong 01'),
      _node('2', '日本 大阪', protocol: 'Trojan', transport: 'grpc'),
    ];
    expect(NodeStore.filter(nodes, query: 'hong').map((n) => n.id), ['1']);
    expect(NodeStore.filter(nodes, query: 'trojan grpc').map((n) => n.id), ['2']);
    expect(NodeStore.filter(nodes, query: '日本').map((n) => n.id), ['2']);
  });

  test('latency order puts working nodes first and keeps ties stable', () {
    final nodes = [
      _node('slow', 'A', latency: 220),
      _node('failed', 'B', latency: 30, failed: true),
      _node('fast', 'C', latency: 40),
      _node('fast2', 'D', latency: 40),
    ];
    expect(
      NodeStore.filter(nodes, order: NodeOrder.latency).map((n) => n.id),
      ['fast', 'fast2', 'slow', 'failed'],
    );
  });
}
