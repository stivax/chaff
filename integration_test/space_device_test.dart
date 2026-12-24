/// On-device entry point for `CREATE_SPACE`, `DESTROY_SPACE` and the grant call
/// site.
library;

import 'package:integration_test/integration_test.dart';

import '../test/core/space/space_suite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  runSpaceSuite();
}
