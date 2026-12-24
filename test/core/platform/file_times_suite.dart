/// Shared by both entry points.
library;

import 'dart:io';

import 'package:chaff/core/platform/file_times.dart';
import 'package:flutter_test/flutter_test.dart';

void runFileTimesSuite() {
  late Directory tmp;
  late File file;
  late FileTimes times;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('chaff_mtime');
    file = File('${tmp.path}/container.bin')..writeAsBytesSync(<int>[1, 2, 3]);
    times = FileTimes();
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('the reset works, and every container claims the same instant '
      '', () {
    final written = file.lastModifiedSync();
    expect(written.year, greaterThan(2020));

    expect(times.reset(file.path), isTrue);

    expect(
      file.lastModifiedSync().toUtc(),
      FileTimes.epoch,
      reason:
          'a randomised or subtracted timestamp would still be a function of '
          'the real one, and a distribution of plausible times is a '
          'distribution an analyst can fit. One constant carries nothing',
    );
  });

  test('a missing file fails without saying why', () {
    expect(times.reset('${tmp.path}/does-not-exist'), isFalse);
  });

  test('the reset is idempotent', () {
    expect(times.reset(file.path), isTrue);
    expect(times.reset(file.path), isTrue);
    expect(file.lastModifiedSync().toUtc(), FileTimes.epoch);
  });
}
