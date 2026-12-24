/// Host entry point for the ADTS suite. The device entry point is
/// `integration_test/playback_device_test.dart`, which runs the same assertions
/// against bytes a real `MediaCodec` produced.
library;

import 'adts_suite.dart';

void main() => runAdtsSuite();
