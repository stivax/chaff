/// Running the identical suite body here asserts the Dart half where the
/// Android half actually exists.
library;

import 'package:integration_test/integration_test.dart';

import '../test/features/space/row_long_press_semantics_suite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  runRowLongPressSemanticsSuite();
}
