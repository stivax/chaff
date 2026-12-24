/// On-device entry point for the parity suite.
library;

import 'package:integration_test/integration_test.dart';

import '../test/core/crypto/parity_suite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  runParitySuite();
}
