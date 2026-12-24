/// `CameraBridge.open` binds in a `ProcessCameraProvider` listener, which may
/// run after a `close` the screen sent behind it.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';

import 'package:chaff/core/platform/capture.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const int _races = 20;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('an open overtaken by a close leaves nothing bound', (
    tester,
  ) async {
    const camera = CameraCapture();

    // Phase A, the control: bound, a frame, closed.
    expect(await camera.open(), isNotNull, reason: 'the camera must bind');
    expect(
      await camera.capture(),
      isNotNull,
      reason: 'a bound camera must take a frame, or phase B proves nothing',
    );
    await camera.close();
    expect(
      await camera.capture(),
      isNull,
      reason: 'a closed camera must refuse — the instrument phase B reads',
    );

    // Phase B: open, and close behind it before it can answer.
    var overtaken = 0;
    for (var i = 0; i < _races; i++) {
      final opening = camera.open();
      unawaited(camera.close());
      final binding = await opening;
      if (binding == null) overtaken++;
      final frame = await camera.capture();
      // ignore: avoid_print
      print(
        'DT29/race i=$i open=${binding == null ? 'null' : 'bound'} '
        'capture=${frame == null ? 'null' : 'FRAME'}',
      );
      expect(
        frame,
        isNull,
        reason: 'race $i: a camera is still bound after its screen closed',
      );
      await camera.close();
    }
    // ignore: avoid_print
    print('DT29/summary races=$_races overtaken=$overtaken');
  });
}
