/// On-device entry point for the `core/session` suite.
library;

import 'package:integration_test/integration_test.dart';

import '../test/core/session/session_suite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  runSessionSuite();
}
