/// On-device entry point for the `core/container` suite.
library;

import 'package:integration_test/integration_test.dart';

import '../test/core/container/container_suite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  runContainerSuite();
}
