/// Host entry point for the destroyed container's keys.
@TestOn('vm')
library;

import 'dart:math';

import 'package:chaff/core/platform/keystore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'destruction_keys_suite.dart';

/// Three independent keys behind the product's channel.
class _AndroidKeys {
  final Map<String, Uint8List> _keys = <String, Uint8List>{};
  final Random _random = Random(38);

  /// The alias whose replacement fails, as a Keystore busy at that moment
  /// would.
  String? refuses;

  void reset() {
    _keys.clear();
    refuses = null;
  }

  void _generate(String alias) => _keys[alias] = Uint8List.fromList(
    List<int>.generate(32, (_) => _random.nextInt(256)),
  );

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments as Map<Object?, Object?>?;
    switch (call.method) {
      case 'ensureKeys':
        for (final a in KeystoreAlias.values) {
          if (!_keys.containsKey(a.alias)) _generate(a.alias);
        }
        return <String, String>{
          for (final a in KeystoreAlias.values) a.alias: 'hardware',
        };
      case 'aliases':
        return _keys.keys.toList()..sort();
      case 'hmac':
        // Not an HMAC, and it need not be: what matters is that the answer
        // depends on this alias's key, on the data, and on nothing else.
        final key = _keys[args!['alias']]!;
        final data = args['data']! as Uint8List;
        final out = Uint8List(32);
        for (var i = 0; i < 32; i++) {
          out[i] = key[i] ^ data[i % data.length];
        }
        return out;
      case 'replaceKey':
        final alias = args!['alias']! as String;
        if (alias == refuses) throw PlatformException(code: 'keystore');
        _generate(alias);
        return null;
      default:
        throw MissingPluginException(call.method);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final android = _AndroidKeys();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('ua.chaff.notebook/keystore'),
        android.handle,
      );
  runDestructionKeysSuite(
    beforeEach: android.reset,
    refuse: (alias) => android.refuses = alias?.alias,
  );
}
