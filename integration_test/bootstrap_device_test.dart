/// On-device entry point for the startup-graph suite.
library;

import 'package:integration_test/integration_test.dart';

import '../test/bootstrap_suite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  runBootstrapSuite(mockStorageChannel: false);
}
