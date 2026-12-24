@Timeout(Duration(minutes: 20))
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/platform/capture.dart';
import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:chaff/features/camera/data/repositories/camera_repository_impl.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/live_repository.dart';

const String _mode = String.fromEnvironment(
  'DT05A_MODE',
  defaultValue: 'close',
);
const int _reps = int.fromEnvironment('DT05A_REPS', defaultValue: 10);
const int _closeDelayMs = int.fromEnvironment(
  'DT05A_CLOSE_MS',
  defaultValue: 0,
);

/// Warm-up after a bind before the press; 0 is the first-shot case.
const int _warmMs = int.fromEnvironment('DT05A_WARM_MS', defaultValue: 2000);

class _Watch with WidgetsBindingObserver {
  _Watch(this.onState);
  final void Function(AppLifecycleState) onState;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => onState(state);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a capture across an exit mode=$_mode', (tester) async {
    const camera = CameraCapture();
    var kept = 0;
    for (var i = 0; i < _reps; i++) {
      expect(await camera.open(), isNotNull, reason: 'the camera must bind');
      await Future<void>.delayed(Duration(milliseconds: _warmMs));
      final clock = Stopwatch();
      CapturedFrame? frame;
      final events = <String>[];

      if (_mode == 'session') {
        frame = await _sessionRep(i, clock, events);
      } else if (_mode == 'close') {
        clock.start();
        final shot = camera.capture();
        await Future<void>.delayed(Duration(milliseconds: _closeDelayMs));
        await camera.close();
        frame = await shot;
      } else {
        Future<CapturedFrame?>? shot;
        var last = AppLifecycleState.resumed;
        final watch = _Watch((state) {
          last = state;
          events.add(
            '${state.name}@${clock.isRunning ? clock.elapsedMilliseconds : -1}',
          );
          if (state == AppLifecycleState.inactive && shot == null) {
            clock.start();
            shot = camera.capture();
          }
        });
        WidgetsBinding.instance.addObserver(watch);
        // ignore: avoid_print
        print('DT05A/READY $i');
        for (var w = 0; w < 1800 && shot == null; w++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(shot, isNotNull, reason: 'rep $i: no exit arrived');
        frame = await shot!.timeout(
          const Duration(seconds: 30),
          onTimeout: () => null,
        );
        final answeredAt = clock.elapsedMilliseconds;
        events.add('answered@$answeredAt');
        // ignore: avoid_print
        print('DT05A/WAITRESUME $i');
        for (var w = 0; w < 300 && last != AppLifecycleState.resumed; w++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        events.add('resumedSeen=${last == AppLifecycleState.resumed}');
        WidgetsBinding.instance.removeObserver(watch);
        await camera.close();
      }
      final ms = clock.elapsedMilliseconds;
      if (frame != null) kept++;
      // ignore: avoid_print
      print(
        'DT05A/rep mode=$_mode i=$i kept=${frame != null} '
        'bytes=${frame?.jpeg.length} ms=$ms events=$events',
      );
      await tester.pumpAndSettle();
    }
    // ignore: avoid_print
    print(
      'DT05A/summary mode=$_mode closeMs=$_closeDelayMs warmMs=$_warmMs '
      'kept=$kept/$_reps',
    );
  });
}

/// One repetition of mode `session`.
final _fixture = LiveRepositoryFixture.create(blocks: 512);
SpaceRepositoryImpl? _session;
const List<int> _secret = <int>[0x65, 0x78, 0x69, 0x74];
int _photos = 0;

Future<CapturedFrame?> _sessionRep(
  int i,
  Stopwatch clock,
  List<String> events,
) async {
  final fixture = await _fixture;
  final session = _session ??= fixture.repository();
  if (i == 0) {
    expect((await session.create(_secret)).isRight(), isTrue);
  } else {
    expect((await session.open(_secret)).isRight(), isTrue);
  }
  final camera = CameraRepositoryImpl(
    session: session,
    capture: const CameraCapture(),
    permissions: const CapturePermissions(),
  );
  expect((await camera.open()).isRight(), isTrue, reason: 'the camera binds');
  await Future<void>.delayed(Duration(milliseconds: _warmMs));

  Future<void>? closing;
  var last = AppLifecycleState.resumed;
  final watch = _Watch((state) {
    last = state;
    events.add(
      '${state.name}@${clock.isRunning ? clock.elapsedMilliseconds : -1}',
    );
    if (state == AppLifecycleState.inactive && closing == null) {
      clock.start();
      // `_leaveSpace()`'s order: the press already made, then the close and the
      // screen's own camera close, all in one turn.
      unawaited(camera.capture());
      closing = session.closeSpace();
      unawaited(camera.close());
    }
  });
  WidgetsBinding.instance.addObserver(watch);
  // ignore: avoid_print
  print('DT05A/READY $i');
  for (var w = 0; w < 1800 && closing == null; w++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  expect(closing, isNotNull, reason: 'rep $i: no exit arrived');
  await closing;
  events.add(
    'committed@${clock.elapsedMilliseconds}:${session.lastCommit.name}',
  );
  // ignore: avoid_print
  print('DT05A/WAITRESUME $i');
  for (var w = 0; w < 300 && last != AppLifecycleState.resumed; w++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  events.add('resumedSeen=${last == AppLifecycleState.resumed}');
  WidgetsBinding.instance.removeObserver(watch);

  expect((await session.open(_secret)).isRight(), isTrue);
  final photos = session.workspace!.contentRecords
      .whereType<PhotoRecord>()
      .length;
  await session.closeSpace(commit: false);
  final gained = photos > _photos;
  _photos = photos;
  events.add('photos=$photos');
  return gained ? CapturedFrame(jpeg: Uint8List(0), width: 0, height: 0) : null;
}
