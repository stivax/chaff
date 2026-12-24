/// A capture that has begun belongs to the session it began in — the real
/// `CameraRepositoryImpl` over the real `SpaceRepositoryImpl`.
@Timeout(Duration(minutes: 2))
@TestOn('vm')
library;

import 'dart:async';

import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/platform/capture.dart';
import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:chaff/features/camera/data/repositories/camera_repository_impl.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/live_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('ua.chaff.notebook/camera');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late LiveRepositoryFixture fixture;

  /// The platform's answer to `capture`, held until the test releases it.
  late Completer<Map<String, Object?>?> shutter;

  setUp(() async {
    fixture = await LiveRepositoryFixture.create();
    shutter = Completer<Map<String, Object?>?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'capture') return shutter.future;
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    fixture.dispose();
  });

  Map<String, Object?> frame() => <String, Object?>{
    // Not a picture, and it does not need to be: what is asserted is that the
    // bytes reach a record, and the decoder is the photo viewer's business.
    'jpeg': Uint8List.fromList(List<int>.generate(3000, (i) => i & 0xff)),
    'width': 40,
    'height': 30,
  };

  Future<List<PhotoRecord>> photosAfterReopen() async {
    final reopened = fixture.repository();
    addTearDown(reopened.closeSpace);
    expect((await reopened.open('кадр'.codeUnits)).isRight(), isTrue);
    return reopened.workspace!.contentRecords.whereType<PhotoRecord>().toList();
  }

  test('a frame still coming back when the space closes is in the commit '
      '', () async {
    final session = fixture.repository();
    expect((await session.create('кадр'.codeUnits)).isRight(), isTrue);
    final camera = CameraRepositoryImpl(
      session: session,
      capture: CameraCapture(),
      permissions: const CapturePermissions(),
    );

    // The shutter, then the pause in the same turn — no await between them.
    final captured = camera.capture();
    final closed = session.closeSpace();

    // The platform answers after the close has begun.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    shutter.complete(frame());

    expect((await captured).isRight(), isTrue);
    await closed;
    expect(
      await photosAfterReopen(),
      hasLength(1),
      reason:
          'the frame was pressed in this session; a commit that did not '
          'wait for it kept it in neither this space nor the next',
    );
  });

  test('an open right after the close waits for the frame, and the frame '
      'lands in the space it was taken in', () async {
    final session = fixture.repository();
    expect((await session.create('кадр'.codeUnits)).isRight(), isTrue);
    final camera = CameraRepositoryImpl(
      session: session,
      capture: CameraCapture(),
      permissions: const CapturePermissions(),
    );

    final captured = camera.capture();
    unawaited(session.closeSpace());
    // The user is already back on the unlock screen and types a secret — here,
    // the same repository opening again while the frame is still out.
    final reopening = session.open('кадр'.codeUnits);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    shutter.complete(frame());

    expect((await captured).isRight(), isTrue);
    expect((await reopening).isRight(), isTrue);
    expect(
      session.workspace!.contentRecords.whereType<PhotoRecord>(),
      hasLength(1),
      reason: 'the reopened session reads the commit that waited for it',
    );
    await session.closeSpace();
  });

  test('a platform that never answers costs the frame, never the commit '
      '', () async {
    const limit = Duration(milliseconds: 300);
    final session = fixture.repository(
      commitHoldLimit: limit,
      photoHoldLimit: limit,
    );
    expect((await session.create('кадр'.codeUnits)).isRight(), isTrue);
    final camera = CameraRepositoryImpl(
      session: session,
      capture: CameraCapture(),
      permissions: const CapturePermissions(),
    );
    // Something already in the session, so the commit has a sitting to keep.
    final workspace = session.workspace!;
    expect(
      workspace.addPhoto(
        id: workspace.newRecordId(),
        width: 1,
        height: 1,
        jpeg: Uint8List(100),
        now: DateTime.now(),
      ),
      isTrue,
    );

    final captured = camera.capture();
    final clock = Stopwatch()..start();
    await session.closeSpace();
    expect(clock.elapsed, lessThan(limit + const Duration(seconds: 2)));
    expect(session.lastCommit, CommitOutcome.written);

    // The answer arrives after the commit gave up on it.
    shutter.complete(frame());
    expect(
      (await captured).isLeft(),
      isTrue,
      reason: 'refused by a committed workspace — the failure it always had',
    );
    expect(await photosAfterReopen(), hasLength(1));
  });

  test('a photograph is waited for past the recording\'s bound, up to its '
      'own', () async {
    // Scaled down here: the recording's bound 200 ms, the photograph's 2 s, the
    // frame arriving at 600 ms — after the first, inside the second.
    final session = fixture.repository(
      commitHoldLimit: const Duration(milliseconds: 200),
      photoHoldLimit: const Duration(seconds: 2),
    );
    expect((await session.create('кадр'.codeUnits)).isRight(), isTrue);
    final camera = CameraRepositoryImpl(
      session: session,
      capture: CameraCapture(),
      permissions: const CapturePermissions(),
    );

    final captured = camera.capture();
    final closing = session.closeSpace();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    shutter.complete(frame());
    await closing;

    expect(
      (await captured).isRight(),
      isTrue,
      reason:
          'the frame came back after the recording\'s bound and was '
          'refused by a workspace that had stopped waiting for it',
    );
    expect(session.lastCommit, CommitOutcome.written);
    expect(await photosAfterReopen(), hasLength(1));
  });

  test('a hold is counted only against the session its capture belongs to '
      '', () async {
    // Session A's workspace, kept as a capture keeps it.
    final session = fixture.repository();
    expect((await session.create('перший'.codeUnits)).isRight(), isTrue);
    final a = session.workspace!;
    await session.closeSpace();
    expect(
      session.holdCommitFor(a, Future<void>.value()),
      isFalse,
      reason: 'no session is open',
    );

    // A second session is what matters, not a second space — the same space
    // reopened is a new workspace, and the fixture has no room for two.
    expect((await session.open('перший'.codeUnits)).isRight(), isTrue);
    expect(identical(session.workspace, a), isFalse, reason: 'the premise');
    final never = Completer<void>();
    expect(
      session.holdCommitFor(a, never.future),
      isFalse,
      reason: "A's work is not B's to wait for",
    );
    expect(
      session.holdCommitFor(session.workspace!, Future<void>.value()),
      isTrue,
    );

    final clock = Stopwatch()..start();
    await session.closeSpace();
    expect(clock.elapsed, lessThan(SpaceRepositoryImpl.defaultCommitHoldLimit));
  });
}
