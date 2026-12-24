/// `NoteRepositoryImpl` over the real `SpaceRepositoryImpl` over a real
/// container.
@Timeout(Duration(minutes: 5))
@TestOn('vm')
library;

import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/features/note/data/repositories/note_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/live_repository.dart';

void main() {
  late LiveRepositoryFixture fixture;

  setUp(() async {
    fixture = await LiveRepositoryFixture.create();
  });

  tearDown(() => fixture.dispose());

  test('save reaches the workspace before its first suspension', () async {
    final repository = fixture.repository();
    expect((await repository.create('нотатник'.codeUnits)).isRight(), isTrue);
    addTearDown(() => repository.closeSpace());

    final notes = NoteRepositoryImpl(session: repository);

    // Deliberately not awaited: `_leaveSpace` cannot await it either. The
    // commit below it must find the note already in the session buffer.
    final saving = notes.save(ref: null, text: 'написане перед дзвінком');

    final workspace = repository.workspace!;
    expect(
      workspace.contentRecords.whereType<NoteRecord>().single.text,
      'написане перед дзвінком',
      reason:
          'the write is in the session buffer before any await has run — '
          'the property the shell\'s un-awaited buffer-then-close ordering '
          'stands on. If this fails, someone added a suspension above the '
          'upsert and the ordinary pause now buffers nothing',
    );

    expect((await saving).isRight(), isTrue);
  });

  test('a note buffered on the pause path survives the commit, and comes '
      'back on the reopen', () async {
    // The full arc the pause promises: the draft is buffered, the space closes
    // with a commit, and the next open lists the note — no step of which the
    // editor's own suite can see, because it never commits.
    const secret = 'секрет простору';
    final repository = fixture.repository();
    expect((await repository.create(secret.codeUnits)).isRight(), isTrue);

    final notes = NoteRepositoryImpl(session: repository);
    final ref = (await notes.save(
      ref: null,
      text: 'вижила дзвінок',
    )).getOrElse((failure) => fail('the save refused'));
    expect(ref, isNotNull);

    await repository.closeSpace();

    final reopened = fixture.repository();
    expect((await reopened.open(secret.codeUnits)).isRight(), isTrue);
    addTearDown(() => reopened.closeSpace());
    final readBack = NoteRepositoryImpl(session: reopened);
    final text = (await readBack.read(ref)).getOrElse(
      (failure) => fail('the note did not come back after the commit'),
    );
    expect(text, 'вижила дзвінок');
  });
}
