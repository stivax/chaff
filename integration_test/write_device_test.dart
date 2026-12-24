/// On-device entry point for the `core/container` write suite.
library;

import 'package:integration_test/integration_test.dart';

import '../test/core/container/write_suite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  runWriteSuite();
}
