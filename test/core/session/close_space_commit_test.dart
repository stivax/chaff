/// What a close does with the session it is holding — over the real
/// `SpaceRepositoryImpl`, a real container and real Argon2id.
@Timeout(Duration(minutes: 5))
@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:chaff/core/container/block.dart' show maxBodyBytes;
import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/live_repository.dart';

void main() {
  late LiveRepositoryFixture fixture;

  setUp(() async {
    fixture = await LiveRepositoryFixture.create();
  });

  tearDown(() => fixture.dispose());

  Uint8List pattern(int length) => Uint8List.fromList(
    List<int>.generate(length, (i) => (i * 29 + (i >> 6)) & 0xFF),
  );

  test('a sitting that walks into the wall still commits', () async {
    final repository = fixture.repository();
    expect((await repository.create('вичерпання'.codeUnits)).isRight(), isTrue);

    final workspace = repository.workspace!;
    final noteId = workspace.newRecordId();
    expect(
      workspace.upsertNote(
        id: noteId,
        text: 'нотатка сеансу',
        now: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      ),
      isTrue,
    );

    var kept = 0;
    for (var i = 0; i < 400; i++) {
      final stored = workspace.addPhoto(
        id: workspace.newRecordId(),
        width: 64,
        height: 64,
        jpeg: pattern(maxBodyBytes * 2 + 3),
        now: DateTime.fromMillisecondsSinceEpoch(1700000000000 + i),
      );
      if (!stored) break;
      kept++;
    }
    expect(
      kept,
      lessThan(400),
      reason: 'the premise: this fixture must actually reach the wall',
    );

    await repository.closeSpace();

    expect(
      repository.lastCommit,
      CommitOutcome.written,
      reason:
          'the refusal costs the capture. This was once '
          'CommitOutcome.lost and nobody was looking at it',
    );

    expect((await repository.open('вичерпання'.codeUnits)).isRight(), isTrue);
    addTearDown(() => repository.closeSpace(commit: false));
    final reopened = repository.workspace!;
    expect(
      reopened.contentRecords.whereType<NoteRecord>().single.text,
      'нотатка сеансу',
    );
    expect(reopened.contentRecords.whereType<PhotoRecord>().length, kept);
  });

  test('a close asked not to commit records none — a branch dormant since '
      'the exit gesture was removed', () async {
    // No live exit asks for it since the volume-key gesture was withdrawn.
    final repository = fixture.repository();
    expect(
      (await repository.create('швидкий вихід'.codeUnits)).isRight(),
      isTrue,
    );
    await repository.closeSpace(commit: false);
    expect(repository.lastCommit, CommitOutcome.none);
  });

  test('an ordinary sitting with nothing in it commits', () async {
    final repository = fixture.repository();
    expect(
      (await repository.create('порожній сеанс'.codeUnits)).isRight(),
      isTrue,
    );
    await repository.closeSpace();
    expect(repository.lastCommit, CommitOutcome.written);
  });
}
