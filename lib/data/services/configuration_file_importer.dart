import 'package:flutter/services.dart';

class ConfigurationFileImporter {
  static const _channel = MethodChannel('vpsing/configuration_file');

  Future<String?> pickFile() => _channel.invokeMethod<String>('pickFile');
}
