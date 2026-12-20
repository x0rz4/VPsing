import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

class DeviceService {
  static const _channel = MethodChannel('vpsing/device');
  static const _networkChannel = MethodChannel('vpsing/network');

  void listenNetworkRestored(void Function() onRestored) {
    if (!Platform.isAndroid) return;
    _networkChannel.setMethodCallHandler((call) async {
      if (call.method == 'networkRestored') onRestored();
    });
  }

  Future<List<InstalledApplication>> installedApplications() async {
    if (!Platform.isAndroid) return const [];
    final apps =
        await _channel.invokeListMethod<Map<Object?, Object?>>(
          'getInstalledApplications',
        ) ??
        const [];
    return apps
        .map(InstalledApplication.fromPlatformMap)
        .where((app) => app.packageName.isNotEmpty)
        .toList(growable: false);
  }

  bool _abisLoaded = false;
  List<String> _abis = const [];

  /// 设备主 ABI 列表；未在 Android 上运行时为空。
  List<String> get supportedAbis => _abis;

  /// 读取一次设备 ABI 并缓存；诊断报告用它填 `Architecture`。
  Future<List<String>> loadSupportedAbis() async {
    if (_abisLoaded || !Platform.isAndroid) return _abis;
    try {
      _abis = await _channel.invokeListMethod<String>('getSupportedAbis') ??
          const [];
    } on PlatformException {
      _abis = const [];
    } on MissingPluginException {
      _abis = const [];
    }
    _abisLoaded = true;
    return _abis;
  }

  Future<bool> isWifiConnection() async {
    if (!Platform.isAndroid) return true;
    return await _channel.invokeMethod<bool>('isWifiConnection') ?? false;
  }

  /// TCP 握手延迟（毫秒），失败或超时返回 null。Android 上绑定物理网络，
  /// 不受 VPN 隧道影响，测得的是设备到节点的真实链路。
  Future<int?> tcpLatency(
    String host,
    int port, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (Platform.isAndroid) {
      return _channel.invokeMethod<int>('tcpLatency', {
        'host': host,
        'port': port,
        'timeoutMs': timeout.inMilliseconds,
      });
    }
    final watch = Stopwatch()..start();
    try {
      final socket = await Socket.connect(host, port, timeout: timeout);
      final latency = watch.elapsedMilliseconds;
      socket.destroy();
      return latency;
    } catch (_) {
      return null;
    }
  }

  Future<bool> requestNotificationPermission() async {
    if (!Platform.isAndroid) return true;
    return await _channel.invokeMethod<bool>('requestNotificationPermission') ??
        false;
  }

  Future<bool> isIgnoringBatteryOptimizations() async {
    if (!Platform.isAndroid) return true;
    return await _channel.invokeMethod<bool>(
          'isIgnoringBatteryOptimizations',
        ) ??
        false;
  }

  Future<void> requestIgnoreBatteryOptimizations() async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod<void>('requestIgnoreBatteryOptimizations');
  }

  Future<void> shareTextFile({
    required String filename,
    required String content,
    String title = '分享 VPsing 文件',
  }) async {
    if (!Platform.isAndroid) return;
    final directory = Directory(
      '${(await getTemporaryDirectory()).path}${Platform.pathSeparator}shares',
    );
    await directory.create(recursive: true);
    final safeName = filename.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final file = File('${directory.path}${Platform.pathSeparator}$safeName');
    await file.writeAsString(content);
    await _channel.invokeMethod<void>('shareFile', {
      'path': file.path,
      'mimeType': 'text/plain',
      'title': title,
    });
  }
}

class InstalledApplication {
  const InstalledApplication({
    required this.name,
    required this.packageName,
    required this.isSystem,
  });

  final String name;
  final String packageName;
  final bool isSystem;

  factory InstalledApplication.fromPlatformMap(Map<Object?, Object?> value) {
    return InstalledApplication(
      name: value['name'] as String? ?? '',
      packageName: value['packageName'] as String? ?? '',
      isSystem: value['isSystem'] as bool? ?? false,
    );
  }
}
