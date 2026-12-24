/// The internal-storage directory name, and nothing more.
library;

import 'package:flutter/services.dart';

/// A refusal to even name the directory. Carries no cause.
class StorageUnavailable implements Exception {
  const StorageUnavailable();

  @override
  String toString() => 'StorageUnavailable';
}

class AppStorage {
  AppStorage({
    MethodChannel channel = const MethodChannel('ua.chaff.notebook/storage'),
  }) : _channel = channel;

  final MethodChannel _channel;

  /// `<filesDir>` as an absolute path on this device.
  Future<String> containerDir() async {
    try {
      final dir = await _channel.invokeMethod<String>('containerDir');
      if (dir == null || dir.isEmpty) throw const StorageUnavailable();
      return dir;
    } on PlatformException {
      throw const StorageUnavailable();
    } on MissingPluginException {
      throw const StorageUnavailable();
    }
  }
}
