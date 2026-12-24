/// The 30 s default is not enough for this suite, and the reason is not
/// slowness for its own sake.
@Timeout(Duration(minutes: 5))
library;

/// One suite body, two entry points.
import 'package:flutter_test/flutter_test.dart';

import 'workspace_suite.dart';

void main() => runWorkspaceSuite();
