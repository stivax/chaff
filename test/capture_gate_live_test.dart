/// The shell test proves what a refusal does (commit, the unlock screen).
@Timeout(Duration(minutes: 5))
@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:chaff/core/platform/capture.dart';
import 'package:chaff/core/space/space_workspace.dart';
import 'package:chaff/features/camera/data/repositories/camera_repository_impl.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/features/space/data/repositories/record_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/live_repository.dart';

void main() {
  late LiveRepositoryFixture fixture;

  setUp(() async {
    fixture = await LiveRepositoryFixture.create(blocks: 2048);
  });

  tearDown(() => fixture.dispose());

  /// One-block photographs: the cheapest write that still goes through the
  /// whole production path — a record on the chain and an extent of its own.
  bool addOnePhoto(SpaceWorkspace workspace, int tick) => workspace.addPhoto(
    id: workspace.newRecordId(),
    width: 1,
    height: 1,
    jpeg: Uint8List(1),
    now: DateTime.fromMillisecondsSinceEpoch(tick),
  );

  test('after open the stock covers both worst cases', () async {
    final repository = fixture.repository();
    expect((await repository.create('ворота'.codeUnits)).isRight(), isTrue);
    addTearDown(() => repository.closeSpace());

    final records = RecordRepositoryImpl(session: repository);

    expect(
      repository.workspace!.freeStock,
      greaterThanOrEqualTo(512),
      reason: 'the portion claimed at open is what makes the gate rare',
    );
    expect(records.captureAllowed(RecordKind.photo), isTrue);
    expect(records.captureAllowed(RecordKind.audio), isTrue);
  });

  test('a repository with no open space fails open', () {
    // The gate must not eject a user whose session it knows nothing about.
    final repository = fixture.repository();
    final records = RecordRepositoryImpl(session: repository);

    expect(repository.workspace, isNull);
    for (final kind in RecordKind.values) {
      expect(records.captureAllowed(kind), isTrue);
    }
  });

  test('the gate counts the chain\'s own shortfall, not just the media '
      '', () async {
    // Why this reads a number instead of a verdict.
    final repository = fixture.repository();
    expect((await repository.create('ланцюг'.codeUnits)).isRight(), isTrue);
    addTearDown(() => repository.closeSpace());

    final first = repository.workspace!;
    for (var i = 0; i < 8; i++) {
      expect(addOnePhoto(first, i), isTrue);
    }
    expect(await first.commit(), isNotNull);
    await repository.closeSpace();

    // A fresh session over a space that already has a chain: nothing is held
    // yet, so the whole of it is still owed.
    final reopened = fixture.repository();
    addTearDown(reopened.closeSpace);
    expect((await reopened.open('ланцюг'.codeUnits)).isRight(), isTrue);
    final workspace = reopened.workspace!;

    for (final kind in CaptureKind.values) {
      expect(
        workspace.gateBlocksFor(kind),
        greaterThan(captureGateBlocksFor(kind)),
        reason:
            'the chain is unheld this session, so its blocks are part of '
            'what the capture needs — a gate that asked only for the media '
            'would answer about a capture whose first act makes the answer '
            'false',
      );
    }
  });

  test('the real CameraRepositoryImpl answers the same gate', () async {
    // The shutter tests use a fake repository and cannot see it.
    final repository = fixture.repository();
    expect((await repository.create('камера'.codeUnits)).isRight(), isTrue);
    addTearDown(() => repository.closeSpace());

    final camera = CameraRepositoryImpl(
      session: repository,
      capture: CameraCapture(),
      permissions: CapturePermissions(),
    );
    final workspace = repository.workspace!;

    expect(camera.roomForAnother(), isTrue, reason: 'a fresh space has room');

    var written = 0;
    while (camera.roomForAnother()) {
      expect(addOnePhoto(workspace, written), isTrue);
      written++;
      expect(written, lessThan(4096), reason: 'the fill must terminate');
    }
    expect(
      workspace.canKeep(CaptureKind.photo),
      isFalse,
      reason:
          'the repository is a pass-through to the same verdict, and a '
          'second definition of the wall is the defect this guards against',
    );
  });

  test('the gate stays open while the room can still be obtained', () async {
    // The stock is not the room.
    final repository = fixture.repository();
    expect((await repository.create('запас'.codeUnits)).isRight(), isTrue);
    addTearDown(() => repository.closeSpace());

    final records = RecordRepositoryImpl(session: repository);
    final workspace = repository.workspace!;

    var written = 0;
    while (workspace.freeStock >= photoWorstCaseBlocks) {
      expect(addOnePhoto(workspace, written), isTrue);
      written++;
      expect(written, lessThan(4096), reason: 'the fill must terminate');
    }

    expect(
      workspace.freeStock,
      lessThan(photoWorstCaseBlocks),
      reason: 'the stock alone no longer covers a photograph',
    );
    expect(
      records.captureAllowed(RecordKind.photo),
      isTrue,
      reason:
          'the grant is unspent and the ledger is not empty, so '
          'the room exists — a refusal here is the portion mistaken for the '
          'container, which cost 52% of a sitting',
    );
    expect(
      addOnePhoto(workspace, written),
      isTrue,
      reason: 'and the verdict is not an opinion: the write it admits works',
    );
  });

  test('the gate flips at the wall, and everything written before it '
      'survives the forced commit', () async {
    final repository = fixture.repository();
    expect((await repository.create('стіна'.codeUnits)).isRight(), isTrue);
    addTearDown(() => repository.closeSpace());

    final records = RecordRepositoryImpl(session: repository);
    final workspace = repository.workspace!;

    // Fill with one-block "photographs" until the gate refuses.
    var written = 0;
    expect(records.captureAllowed(RecordKind.photo), isTrue);
    while (records.captureAllowed(RecordKind.photo)) {
      expect(addOnePhoto(workspace, written), isTrue);
      written++;
      expect(written, lessThan(4096), reason: 'the fill must terminate');
    }
    expect(
      workspace.freeStock,
      lessThan(photoWorstCaseBlocks),
      reason: 'the refusal is the room, read off the container',
    );
    expect(
      records.captureAllowed(RecordKind.audio),
      isTrue,
      reason:
          'a recording is best effort, so it asks for one block '
          'and not for a whole segment — the photograph’s wall is not the '
          'recorder’s',
    );
    expect(
      records.captureAllowed(RecordKind.note),
      isTrue,
      reason: 'the plan names two halves; a note has no bounded worst case',
    );

    // To the bottom, past the gate. Stopping at the flip would let a reverted
    // chain reservation pass unnoticed — a commit still fits while a photograph
    // does not.
    var refused = false;
    for (var i = 0; i < 4096 && !refused; i++) {
      refused = !addOnePhoto(workspace, written);
      if (!refused) written++;
    }
    expect(
      refused,
      isTrue,
      reason: 'the container ran out — this fixture must reach the wall',
    );
    expect(
      records.captureAllowed(RecordKind.audio),
      isFalse,
      reason:
          'at the bottom even one block cannot be had, so the recorder '
          'would open on a screen that produces nothing — which is the whole '
          'of this rule',
    );

    // The forced exit is the commit. `_leaveSpace` ends the session the same
    // way a pause does; what was written before the wall must come back.
    expect(await workspace.commit(), isNotNull);
    await repository.closeSpace();

    final reopened = fixture.repository();
    addTearDown(reopened.closeSpace);
    expect((await reopened.open('стіна'.codeUnits)).isRight(), isTrue);
    final after = RecordRepositoryImpl(session: reopened);
    final listed = await after.records();
    expect(
      listed.fold((_) => 0, (r) => r.length),
      written,
      reason:
          'the sitting is what the gate rescued: the commit landed, the '
          'chain named every record written before the wall',
    );
  });
}
