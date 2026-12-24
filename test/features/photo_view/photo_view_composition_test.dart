/// `PhotoViewCubit` over the real `PhotoViewRepositoryImpl` over the real
/// `SpaceRepositoryImpl`.
@Timeout(Duration(minutes: 5))
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/features/photo_view/data/repositories/photo_view_repository_impl.dart';
import 'package:chaff/features/photo_view/presentation/cubit/photo_view_cubit.dart';
import 'package:chaff/features/photo_view/presentation/cubit/photo_view_state.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/jpeg_segments.dart';
import '../../support/live_repository.dart';

void main() {
  late LiveRepositoryFixture fixture;

  setUp(() async {
    fixture = await LiveRepositoryFixture.create();
  });

  tearDown(() => fixture.dispose());

  test('a photograph taken in this session opens, uncommitted', () async {
    // What the product does that no fixture does. the record list lists the
    // session's buffer, so the row exists the moment the shutter is released —
    // minutes before anything reaches disk.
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
        now: DateTime(2026, 9, 3),
      ),
      isTrue,
    );
    final record = workspace.contentRecords.whereType<PhotoRecord>().single;

    final cubit = PhotoViewCubit(
      photos: PhotoViewRepositoryImpl(session: repository),
    );
    addTearDown(cubit.close);
    await cubit.load(RecordRef(record.id));

    expect(
      cubit.state,
      isA<PhotoViewReady>(),
      reason:
          'no commit has happened; the extents are queued in the session and '
          'this is exactly the state once found unreadable for audio',
    );
    expect((cubit.state as PhotoViewReady).bytes, cleanJpeg);
  });

  test('and it is still the same bytes after a commit and a reopen', () async {
    const secret = 'знято й збережено';
    final repository = fixture.repository();
    expect((await repository.create(secret.codeUnits)).isRight(), isTrue);
    final workspace = repository.workspace!;
    expect(
      workspace.addPhoto(
        id: workspace.newRecordId(),
        width: 16,
        height: 12,
        jpeg: cleanJpeg,
        now: DateTime(2026, 9, 3),
      ),
      isTrue,
    );
    await repository.closeSpace();

    final reopened = fixture.repository();
    expect((await reopened.open(secret.codeUnits)).isRight(), isTrue);
    addTearDown(() => reopened.closeSpace());
    final record = reopened.workspace!.contentRecords
        .whereType<PhotoRecord>()
        .single;

    final cubit = PhotoViewCubit(
      photos: PhotoViewRepositoryImpl(session: reopened),
    );
    addTearDown(cubit.close);
    await cubit.load(RecordRef(record.id));

    expect(cubit.state, isA<PhotoViewReady>());
    // Byte-exact, not "decodes".
    expect((cubit.state as PhotoViewReady).bytes, cleanJpeg);
  });

  group('every cause is the same Failure at boundary 3', () {
    test('a reference to a photograph that is not there', () async {
      // Reachable without a bug: the space can be closed by `onPause` between
      // the list being drawn and the row being tapped.
      final repository = fixture.repository();
      expect(
        (await repository.create('нема такого'.codeUnits)).isRight(),
        isTrue,
      );
      addTearDown(() => repository.closeSpace());

      final cubit = PhotoViewCubit(
        photos: PhotoViewRepositoryImpl(session: repository),
      );
      addTearDown(cubit.close);
      await cubit.load(RecordRef(Uint8List(16)));
      expect(cubit.state, isA<PhotoViewFailure>());
    });

    test('a reference that names a note rather than a photograph', () async {
      // The viewer must refuse a record of the wrong kind rather than throw on
      // it. the record list sends only photograph rows here today, and a screen
      // is not a type system.
      final repository = fixture.repository();
      expect(
        (await repository.create('це нотатка'.codeUnits)).isRight(),
        isTrue,
      );
      addTearDown(() => repository.closeSpace());

      final workspace = repository.workspace!;
      final id = workspace.newRecordId();
      expect(
        workspace.upsertNote(id: id, text: 'текст', now: DateTime(2026, 9, 3)),
        isTrue,
      );

      final cubit = PhotoViewCubit(
        photos: PhotoViewRepositoryImpl(session: repository),
      );
      addTearDown(cubit.close);
      await cubit.load(RecordRef(id));
      expect(cubit.state, isA<PhotoViewFailure>());
    });

    test('a block of the photograph that will not decrypt', () async {
      const secret = 'пошкоджене фото';
      final repository = fixture.repository();
      expect((await repository.create(secret.codeUnits)).isRight(), isTrue);
      final workspace = repository.workspace!;
      expect(
        workspace.addPhoto(
          id: workspace.newRecordId(),
          width: 16,
          height: 12,
          jpeg: cleanJpeg,
          now: DateTime(2026, 9, 3),
        ),
        isTrue,
      );
      final positions = <int>[
        for (final extent
            in workspace.contentRecords.whereType<PhotoRecord>().single.extents)
          ...extent.positions,
      ];
      await repository.closeSpace();

      // Flip one bit of the ciphertext.
      final bytes = fixture.containerFile.readAsBytesSync();
      bytes[positions.first * 65536 + 40] ^= 0xFF;
      fixture.containerFile.writeAsBytesSync(bytes);

      final reopened = fixture.repository();
      expect((await reopened.open(secret.codeUnits)).isRight(), isTrue);
      addTearDown(() => reopened.closeSpace());
      final record = reopened.workspace!.contentRecords
          .whereType<PhotoRecord>()
          .single;

      final cubit = PhotoViewCubit(
        photos: PhotoViewRepositoryImpl(session: reopened),
      );
      addTearDown(cubit.close);
      await cubit.load(RecordRef(record.id));

      expect(
        cubit.state,
        isA<PhotoViewFailure>(),
        reason: 'a damaged photograph is refused, never returned short',
      );
    });
  });

  test('looking at a photograph writes nothing — test kind 3', () async {
    // The container file itself, byte for byte, rather than a counter: the
    // counter would have to be added to `ContainerFile` and would then be one
    // more thing that has to be right.
    const secret = 'нічого не пишемо';
    final repository = fixture.repository();
    expect((await repository.create(secret.codeUnits)).isRight(), isTrue);
    final workspace = repository.workspace!;
    expect(
      workspace.addPhoto(
        id: workspace.newRecordId(),
        width: 16,
        height: 12,
        jpeg: cleanJpeg,
        now: DateTime(2026, 9, 3),
      ),
      isTrue,
    );
    await repository.closeSpace();

    final reopened = fixture.repository();
    expect((await reopened.open(secret.codeUnits)).isRight(), isTrue);
    final record = reopened.workspace!.contentRecords
        .whereType<PhotoRecord>()
        .single;

    final before = File(fixture.containerFile.path).readAsBytesSync();
    final cubit = PhotoViewCubit(
      photos: PhotoViewRepositoryImpl(session: reopened),
    );
    await cubit.load(RecordRef(record.id));
    expect(cubit.state, isA<PhotoViewReady>());
    await cubit.load(RecordRef(record.id));
    expect(cubit.state, isA<PhotoViewReady>());
    await cubit.close();

    final after = File(fixture.containerFile.path).readAsBytesSync();
    expect(
      after,
      before,
      reason: 'reading a photograph must not touch one byte of the container',
    );

    await reopened.closeSpace();
  });
}
