/// On-device entry point for the `mtime` reset.
library;

import 'dart:io';

import 'package:chaff/core/platform/file_times.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/core/platform/file_times_suite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  runFileTimesSuite();

  testWidgets('the reset gives the session time away through ctime '
      '', (_) async {
    final dir = Directory.systemTemp.createTempSync('chaff_ctime');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/container.bin')
      ..writeAsBytesSync(<int>[1, 2, 3]);

    final before = DateTime.now().toUtc();
    expect(FileTimes().reset(file.path), isTrue);
    final stat = file.statSync();

    expect(stat.modified.toUtc(), FileTimes.epoch);
    // ignore: avoid_print
    print(
      '[device] after reset: mtime=${stat.modified.toUtc()} '
      'ctime=${stat.changed.toUtc()}',
    );

    expect(
      stat.changed.toUtc().isAfter(before.subtract(const Duration(minutes: 1))),
      isTrue,
      reason:
          'ctime did NOT move, which would contradict earlier results on two devices '
          'and two filesystems. If this is real it is a finding, not a pass: '
          'the design could then claim more than it currently does',
    );
    expect(
      stat.changed.toUtc().isAfter(FileTimes.epoch),
      isTrue,
      reason:
          'ctime cannot be set by any API; if it moved to the epoch, '
          'something other than utimensat wrote this inode',
    );
  });
}
