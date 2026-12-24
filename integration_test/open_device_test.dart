/// On-device entry point for `OPEN_SPACE`.
library;

import 'package:integration_test/integration_test.dart';

import '../test/core/space/open_suite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  runOpenSuite(timingOnDevice: true);
}
