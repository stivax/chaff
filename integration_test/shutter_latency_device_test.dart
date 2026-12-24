@Timeout(Duration(minutes: 10))
library;

import 'package:chaff/core/platform/capture.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const int _shots = 20;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('twenty frames per lens, press to JPEG', (tester) async {
    const camera = CameraCapture();
    final lenses = <String, List<int>>{};

    Future<void> measure(String lens) async {
      final times = lenses[lens] = <int>[];
      for (var i = 0; i < _shots; i++) {
        final clock = Stopwatch()..start();
        final frame = await camera.capture();
        clock.stop();
        expect(
          frame,
          isNotNull,
          reason:
              '$lens shot $i came back empty — a refused capture would '
              'be a fast number that measured nothing',
        );
        expect(frame!.jpeg.length, greaterThan(10 * 1024));
        times.add(clock.elapsedMilliseconds);
        // ignore: avoid_print
        print(
          'DT05B/$lens i=$i ms=${clock.elapsedMilliseconds} '
          'bytes=${frame.jpeg.length} ${frame.width}x${frame.height}',
        );
      }
    }

    try {
      expect(await camera.open(), isNotNull, reason: 'the camera must bind');
      await measure('back');
      expect(await camera.flip(), isNotNull, reason: 'the flip must bind');
      await measure('front');
    } finally {
      await camera.close();
    }

    for (final entry in lenses.entries) {
      final sorted = List<int>.of(entry.value)..sort();
      // ignore: avoid_print
      print(
        'DT05B/summary lens=${entry.key} n=${sorted.length} '
        'min=${sorted.first} median=${sorted[sorted.length ~/ 2]} '
        'max=${sorted.last} first=${entry.value.first}',
      );
      expect(
        sorted.last,
        lessThan(3000),
        reason:
            'a ${entry.key} capture took ${sorted.last} ms — the commit '
            'waits 3 s for one in flight, and this is over it',
      );
    }
  });
}
