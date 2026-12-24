/// `RenameCubit` over the real `RenameRepositoryImpl` over the real
/// `SpaceRepositoryImpl`.
@Timeout(Duration(minutes: 5))
@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/features/rename/data/repositories/rename_repository_impl.dart';
import 'package:chaff/features/rename/domain/entities/rename_target.dart';
import 'package:chaff/features/rename/presentation/cubit/rename_cubit.dart';
import 'package:chaff/features/rename/presentation/cubit/rename_state.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/jpeg_segments.dart';
import '../../support/live_repository.dart';

void main() {
  late LiveRepositoryFixture fixture;

  setUp(() async {
    fixture = await LiveRepositoryFixture.create();
  });

  tearDown(() => fixture.dispose());

  test('a photograph taken in this session can be named, uncommitted '
      '', () async {
    // What the product does that no fixture does. The row exists the moment the
    // shutter is released — minutes before anything reaches disk — and the long
    // press is available on it immediately.
    final repository = fixture.repository();
    expect(
      (await repository.create('щойно знято'.codeUnits)).isRight(),
      isTrue,
    );
    addTearDown(() => repository.closeSpace());

    final workspace = repository.workspace!;
    expect(
      workspace.addPhoto(
        id: workspace.newRecordId(),
        width: 16,
        height: 12,
        jpeg: cleanJpeg,
        now: DateTime(2026, 9, 5),
      ),
      isTrue,
    );
    final record = workspace.contentRecords.single;
    expect(record.name, '');

    final cubit = RenameCubit(names: RenameRepositoryImpl(session: repository));
    addTearDown(cubit.close);
    await cubit.load(RecordRef(record.id));
    expect(cubit.state, isA<RenameEditing>());
    expect((cubit.state as RenameEditing).initialName, '');
    expect((cubit.state as RenameEditing).kind, RenameKind.photo);

    await cubit.save('схема блокпоста');
    expect(cubit.state, isA<RenameClosed>());
    expect(
      workspace.contentRecords.single.name,
      'схема блокпоста',
      reason:
          'the name did not reach the session\'s own record list, so Screen 2 '
          'would draw the old label back the moment the user returned to it',
    );
  });

  test('all three kinds map to their own glyph\'s kind', () async {
    // The audio arm of `_kindOf` is reachable from no other test, and a wrong
    // arm here would draw the wrong mark on a screen that has no words to
    // correct it.
    final repository = fixture.repository();
    expect((await repository.create('три види'.codeUnits)).isRight(), isTrue);
    addTearDown(() => repository.closeSpace());
    final workspace = repository.workspace!;

    final noteId = workspace.newRecordId();
    expect(
      workspace.upsertNote(
        id: noteId,
        text: 'текст',
        now: DateTime(2026, 9, 5),
      ),
      isTrue,
    );

    final photoId = workspace.newRecordId();
    expect(
      workspace.addPhoto(
        id: photoId,
        width: 16,
        height: 12,
        jpeg: cleanJpeg,
        now: DateTime(2026, 9, 5),
      ),
      isTrue,
    );

    final audioId = workspace.newRecordId();
    final sink = workspace.beginAudio(id: audioId, now: DateTime(2026, 9, 5));
    expect(sink.append(Uint8List.fromList(List<int>.filled(512, 7))), isTrue);
    expect(
      sink.finish(
        durationMs: 1000,
        codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
      ),
      isTrue,
    );

    final names = RenameRepositoryImpl(session: repository);
    Future<RenameKind> kindOf(Uint8List id) async {
      final target = (await names.read(RecordRef(id))).toNullable();
      expect(target, isNotNull, reason: 'the record could not be read at all');
      return target!.kind;
    }

    expect(await kindOf(noteId), RenameKind.note);
    expect(await kindOf(audioId), RenameKind.audio);
    expect(await kindOf(photoId), RenameKind.photo);
  });

  test('a name survives leaving the space and reopening it', () async {
    const secret = 'назва переживає вихід';
    final repository = fixture.repository();
    expect((await repository.create(secret.codeUnits)).isRight(), isTrue);
    final workspace = repository.workspace!;
    final id = workspace.newRecordId();
    expect(
      workspace.upsertNote(id: id, text: 'текст', now: DateTime(2026, 9, 5)),
      isTrue,
    );

    final cubit = RenameCubit(names: RenameRepositoryImpl(session: repository));
    addTearDown(cubit.close);
    await cubit.load(RecordRef(id));
    expect((cubit.state as RenameEditing).kind, RenameKind.note);
    await cubit.save('позиція 4');
    await repository.closeSpace();

    final reopened = fixture.repository();
    expect((await reopened.open(secret.codeUnits)).isRight(), isTrue);
    addTearDown(() => reopened.closeSpace());
    final record = reopened.workspace!.contentRecords.single;
    expect(record.name, 'позиція 4');
    expect((record as NoteRecord).text, 'текст');
  });

  test('an empty name clears it, and that survives a reopen too', () async {
    const secret = 'порожня назва';
    final repository = fixture.repository();
    expect((await repository.create(secret.codeUnits)).isRight(), isTrue);
    final workspace = repository.workspace!;
    final id = workspace.newRecordId();
    expect(
      workspace.upsertNote(id: id, text: 'текст', now: DateTime(2026, 9, 5)),
      isTrue,
    );

    final names = RenameRepositoryImpl(session: repository);
    expect(
      (await names.rename(ref: RecordRef(id), name: 'тимчасова')).isRight(),
      isTrue,
    );
    expect(
      (await names.rename(ref: RecordRef(id), name: '')).isRight(),
      isTrue,
      reason: 'an empty name is not a refusal — it is the unnamed state',
    );
    await repository.closeSpace();

    final reopened = fixture.repository();
    expect((await reopened.open(secret.codeUnits)).isRight(), isTrue);
    addTearDown(() => reopened.closeSpace());
    expect(reopened.workspace!.contentRecords.single.name, '');
  });

  test('a second naming edits the record rather than adding one', () async {
    // A rename that added a record would show as a second row on the record
    // list — and the count of rows is the only thing that would ever have
    // said so.
    const secret = 'двічі названо';
    final repository = fixture.repository();
    expect((await repository.create(secret.codeUnits)).isRight(), isTrue);
    addTearDown(() => repository.closeSpace());

    final workspace = repository.workspace!;
    final id = workspace.newRecordId();
    expect(
      workspace.upsertNote(id: id, text: 'текст', now: DateTime(2026, 9, 5)),
      isTrue,
    );

    final names = RenameRepositoryImpl(session: repository);
    expect(
      (await names.rename(ref: RecordRef(id), name: 'перша')).isRight(),
      isTrue,
    );
    expect(
      (await names.rename(ref: RecordRef(id), name: 'друга')).isRight(),
      isTrue,
    );

    expect(workspace.contentRecords, hasLength(1));
    expect(workspace.contentRecords.single.name, 'друга');
  });

  group('every cause is the same Failure at boundary 3', () {
    test('a reference to a record that is not there', () async {
      // Reachable without a bug: the space can be closed by `onPause` between
      // the list being drawn and the row being long-pressed.
      final repository = fixture.repository();
      expect(
        (await repository.create('нема такого'.codeUnits)).isRight(),
        isTrue,
      );
      addTearDown(() => repository.closeSpace());

      final names = RenameRepositoryImpl(session: repository);
      expect((await names.read(RecordRef(Uint8List(16)))).isLeft(), isTrue);
      expect(
        (await names.rename(ref: RecordRef(Uint8List(16)), name: 'х')).isLeft(),
        isTrue,
      );
    });

    test('a name past the cap is refused below the screen as well', () async {
      // The field refuses the keystroke, which is where a user meets the cap —
      // but the repository is not allowed to depend on the screen having done
      // so. 65 bytes: one past `ContentRecord.maximumNameBytes`.
      final repository = fixture.repository();
      expect(
        (await repository.create('задовга назва'.codeUnits)).isRight(),
        isTrue,
      );
      addTearDown(() => repository.closeSpace());

      final workspace = repository.workspace!;
      final id = workspace.newRecordId();
      expect(
        workspace.upsertNote(id: id, text: 'текст', now: DateTime(2026, 9, 5)),
        isTrue,
      );

      final names = RenameRepositoryImpl(session: repository);
      expect(names.maximumNameBytes, ContentRecord.maximumNameBytes);
      expect(
        (await names.rename(ref: RecordRef(id), name: 'a' * 65)).isLeft(),
        isTrue,
      );
      expect(
        workspace.contentRecords.single.name,
        '',
        reason: 'a refused name was written anyway',
      );
    });

    test('a session that is already closed', () async {
      final repository = fixture.repository();
      expect(
        (await repository.create('уже закрито'.codeUnits)).isRight(),
        isTrue,
      );
      final workspace = repository.workspace!;
      final id = workspace.newRecordId();
      expect(
        workspace.upsertNote(id: id, text: 'текст', now: DateTime(2026, 9, 5)),
        isTrue,
      );
      final names = RenameRepositoryImpl(session: repository);
      await repository.closeSpace();

      // The Cubit's load lands on the same failure the screen renders as
      // nothing: `onPause` between the long press and the read is exactly this
      // case.
      final cubit = RenameCubit(names: names);
      addTearDown(cubit.close);
      await cubit.load(RecordRef(id));
      expect(cubit.state, isA<RenameFailure>());
      expect(
        (await names.rename(ref: RecordRef(id), name: 'х')).isLeft(),
        isTrue,
      );
    });
  });
}
