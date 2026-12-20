import 'dart:async';

import 'package:vpsing/core/kernel/vpn_controller.dart';

class FakeVpnController implements VpnController {
  final _states = StreamController<VpnControllerState>.broadcast();
  final List<VpnLaunchOptions> starts = [];

  int stopCount = 0;
  String? validateResult;
  ({int apiPort, int mixedPort})? resident;

  @override
  Future<({int apiPort, int mixedPort})?> refreshCore() async =>
      _state == VpnControllerState.started ? resident : null;
  Object? startError;

  VpnControllerState _state = VpnControllerState.stopped;

  @override
  VpnControllerState get state => _state;

  @override
  Stream<VpnControllerState> get stateStream => _states.stream;

  @override
  Future<String?> validate(String configJson) async => validateResult;

  @override
  Future<void> start(VpnLaunchOptions options) async {
    starts.add(options);
    final error = startError;
    if (error != null) {
      resident = null;
      throw error;
    }
    resident = (apiPort: options.apiPort, mixedPort: options.mixedPort);
    _set(VpnControllerState.starting);
    _set(VpnControllerState.started);
  }

  @override
  Future<void> stop() async {
    stopCount++;
    resident = null;
    _set(VpnControllerState.stopped);
  }

  @override
  Future<void> dispose() async {
    await _states.close();
  }

  void _set(VpnControllerState value) {
    _state = value;
    if (!_states.isClosed) _states.add(value);
  }
}
