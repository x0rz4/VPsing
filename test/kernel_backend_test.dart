import 'package:vpsing/data/services/kernel/kernel_backend.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('非 Android 环境明确拒绝创建真实内核', () {
    // 测试运行在桌面 VM，没有 VpCoreVpnService / libvpcore.so。
    expect(createKernelService, throwsA(isA<UnsupportedError>()));
  });
}
