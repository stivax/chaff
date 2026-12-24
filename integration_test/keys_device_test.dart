/// On-device entry point for the `core/keys` suite.
library;

import 'package:integration_test/integration_test.dart';

import '../test/core/keys/keys_suite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  runKeysSuite();
}
