/// A sitting must survive a re-open that races its own commit.
@Timeout(Duration(minutes: 5))
@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:chaff/core/space/space_workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/live_repository.dart';

/// Big enough that a sitting can reach budget level `4N`.
const int _blocks = 4096;

void main() {
  late LiveRepositoryFixture fixture;

  /// One instance for the whole test, because that is the product's shape.
  /// `unlock/injection.dart` registers `SpaceRepositoryImpl` as a singleton, so
  /// every screen shares this object — and the field that records a pending
  /// commit is on it.
  late SpaceRepositoryImpl repository;

  setUp(() async {
    fixture = await LiveRepositoryFixture.create(blocks: _blocks);
    repository = fixture.repository();
  });

  tearDown(() async {
    await repository.closeSpace();
    fixture.dispose();
  });

  /// One block each: the cheapest write that still goes through the whole
  /// production path.
  int fillToTheWall() {
    var written = 0;
    final workspace = repository.workspace!;
    while (workspace.canKeep(CaptureKind.photo)) {
      final placed = workspace.addPhoto(
        id: workspace.newRecordId(),
        now: DateTime.fromMillisecondsSinceEpoch(1600000000000 + written),
        jpeg: Uint8List(1024)..fillRange(0, 1024, written & 0xFF),
        width: 32,
        height: 32,
      );
      if (!placed) break;
      written++;
      if (written > 5000) fail('the fill must terminate');
    }
    return written;
  }

  int photosOnDisk() =>
      repository.workspace!.contentRecords.whereType<PhotoRecord>().length;

  test(
    'a re-open during the commit sees the sitting, and does not destroy it',
    () async {
      expect((await repository.create('гонка'.codeUnits)).isRight(), isTrue);
      final written = fillToTheWall();
      expect(
        written,
        greaterThan(512),
        reason:
            'the sitting must cross budget level N, or the commit is too short '
            'for the race to be decided by anything but the scheduler',
      );

      // Exactly what the shell does on the wall — `app.dart` fires the close and
      // changes the screen in the same turn.
      final closing = repository.closeSpace();

      // No await in between, because there is none in the product.
      expect((await repository.open('гонка'.codeUnits)).isRight(), isTrue);
      expect(
        photosOnDisk(),
        written,
        reason:
            'the open must not read a root the commit has not swapped yet — '
            'this would look like an empty space',
      );

      await closing;
      expect(
        repository.lastCommit,
        CommitOutcome.written,
        reason:
            'the commit was never the failure, and a lock that asserted only '
            'this would have been green through the whole defect',
      );

      // The stale session leaving is what made the loss permanent. Now there is
      // no stale session, so leaving and returning finds the sitting.
      await repository.closeSpace();
      expect((await repository.open('гонка'.codeUnits)).isRight(), isTrue);
      expect(
        photosOnDisk(),
        written,
        reason: 'the second generation must not be written from a stale base',
      );
    },
  );

  test(
    'a second close does not drop the commit still writing under it',
    () async {
      // `closeSpace` is reachable from `onPause`, the quick exit and ordinary
      // navigation at once.
      expect((await repository.create('двічі'.codeUnits)).isRight(), isTrue);
      final written = fillToTheWall();
      expect(written, greaterThan(512));

      final first = repository.closeSpace();
      final second = repository.closeSpace();

      expect((await repository.open('двічі'.codeUnits)).isRight(), isTrue);
      expect(
        photosOnDisk(),
        written,
        reason: 'the handle is chained, so the slow commit is still waited for',
      );

      await Future.wait<void>(<Future<void>>[first, second]);
      expect(
        repository.lastCommit,
        CommitOutcome.written,
        reason:
            'the second close held no session, and a close holding no session '
            'leaves the verdict alone — it used to record `lost`, which '
            'both contradicted the enum and overwrote the real commit',
      );
    },
  );
}
