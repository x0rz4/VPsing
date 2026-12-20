import 'dart:io';

import '../../../core/kernel/kernel_service.dart';
import '../rule_set_service.dart';
import 'vp_core_kernel_service.dart';
import 'vpcore_vpn_controller.dart';

/// VPsing 的代理内核仅支持 Android + vp_core。
///
/// 桌面/测试环境必须显式注入 [KernelService] 测试替身，不能隐式创建内核。
KernelService createKernelService() {
  if (!Platform.isAndroid) {
    throw UnsupportedError('VPsing 代理内核仅支持 Android');
  }
  return VpCoreKernelService(
    controller: VpCoreVpnController(),
    ruleSets: RuleSetService(),
  );
}
