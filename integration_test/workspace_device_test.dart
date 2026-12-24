/// The 30 s default is not enough for this suite, and the reason is not
/// slowness for its own sake.
@Timeout(Duration(minutes: 5))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/core/space/workspace_suite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  runWorkspaceSuite(timeout: const Timeout(Duration(minutes: 5)));
}
