/// Replaces all three Keystore keys of the device it runs on: never point it at
/// a phone with real Chaff data. It is the host's suite for a destroyed
/// container's keys, run against the real Keystore.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/core/container/destruction_keys_suite.dart';

const bool _allowRealBurn = bool.fromEnvironment('CHAFF_ALLOW_REAL_BURN');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (!_allowRealBurn) {
    test('replaces every Keystore key', () {}, skip: 'CHAFF_ALLOW_REAL_BURN');
    return;
  }
  runDestructionKeysSuite();
}
