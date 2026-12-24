/// Host entry point for the startup-graph suite.
@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';

import 'bootstrap_suite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // On host there is no Kotlin bridge: the storage channel is mocked so the
  // graph itself is what is under test.
  runBootstrapSuite(mockStorageChannel: true);
}
