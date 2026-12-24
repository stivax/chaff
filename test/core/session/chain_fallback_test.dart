/// A live root over a dead chain falls back one generation.
@Timeout(Duration(minutes: 5))
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:chaff/core/space/space_workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/live_repository.dart';

void main() {
  late LiveRepositoryFixture fixture;

  setUp(() async {
    fixture = await LiveRepositoryFixture.create();
  });

  tearDown(() => fixture.dispose());

  const secret = 'мертвий ланцюг';
  List<int> bytes(String s) => utf8.encode(s);

  Uint8List jpeg() =>
      Uint8List.fromList(List<int>.generate(3000, (i) => (i * 37 + 11) & 0xFF));

  List<String> notes(SpaceWorkspace w) =>
      w.contentRecords.whereType<NoteRecord>().map((n) => n.text).toList()
        ..sort();

  /// The live root as the product opener sees it, with no repository between.
  Future<({int generation, int head})> liveRoot() async {
    final container = await ContainerFile.openRead(fixture.containerFile);
    final key = fixture.allocator.allocate(bytes(secret).length)
      ..bytes.setAll(0, bytes(secret));
    try {
      final space = await fixture.openerOf().open(
        container: container,
        secret: key,
      );
      expect(space, isNotNull, reason: 'the premise: the root authenticates');
      final root = (
        generation: space!.root.generation,
        head: space.root.indexHead,
      );
      space.dispose();
      return root;
    } finally {
      key.dispose();
      await container.close();
    }
  }

  test('one dead block in the live chain costs the last sitting, not the '
      'space — and the next commit replaces the dead generation', () async {
    // Sitting 1: a note and a photograph. Sitting 2: one more note.
    final first = fixture.repository();
    expect((await first.create(bytes(secret))).isRight(), isTrue);
    final w1 = first.workspace!;
    w1.upsertNote(
      id: w1.newRecordId(),
      text: 'перше сидіння',
      now: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    );
    final photo = jpeg();
    expect(
      w1.addPhoto(
        id: w1.newRecordId(),
        width: 8,
        height: 8,
        jpeg: photo,
        now: DateTime.fromMillisecondsSinceEpoch(1700000000001),
      ),
      isTrue,
    );
    await first.closeSpace();
    expect(first.lastCommit, CommitOutcome.written);

    final second = fixture.repository();
    expect((await second.open(bytes(secret))).isRight(), isTrue);
    final w2 = second.workspace!;
    w2.upsertNote(
      id: w2.newRecordId(),
      text: 'друге сидіння',
      now: DateTime.fromMillisecondsSinceEpoch(1700000001000),
    );
    await second.closeSpace();
    expect(second.lastCommit, CommitOutcome.written);

    final live = await liveRoot();

    // One byte inside the ciphertext of the live chain's head block.
    final file = fixture.containerFile;
    final image = file.readAsBytesSync();
    final offset =
        ContainerGeometry(sizeBytes: image.length).offsetOf(live.head) +
        nonceBytes +
        8;
    image[offset] ^= 0xFF;
    file.writeAsBytesSync(image, flush: true);

    // The live root still authenticates: this is damage, not a wrong secret.
    expect((await liveRoot()).generation, live.generation);

    final third = fixture.repository();
    final opened = await third.open(bytes(secret));
    expect(
      opened.isRight(),
      isTrue,
      reason:
          'the previous generation is whole on the same file, and the '
          'space was refused anyway — the format promises one session lost, not '
          'the space',
    );
    expect(
      third.openedSpace!.root.generation,
      live.generation - 1,
      reason:
          'the repository must hold the generation it actually opened; '
          'the dead one\'s root would make the next commit reuse its number '
          'and its slot from the wrong base',
    );
    final w3 = third.workspace!;
    expect(notes(w3), <String>['перше сидіння']);
    final photoRecord = w3.contentRecords.whereType<PhotoRecord>().single;
    expect(
      await w3.readObject(photoRecord),
      photo,
      reason:
          'a fallback that walks its chain and reads noise where its '
          'photographs were is not a fallback',
    );

    // The next sitting commits from the fallback and takes the dead slot.
    w3.upsertNote(
      id: w3.newRecordId(),
      text: 'після відкату',
      now: DateTime.fromMillisecondsSinceEpoch(1700000002000),
    );
    await third.closeSpace();
    expect(third.lastCommit, CommitOutcome.written);

    final fourth = fixture.repository();
    expect((await fourth.open(bytes(secret))).isRight(), isTrue);
    expect(
      fourth.openedSpace!.root.generation,
      live.generation,
      reason:
          'the commit after a fallback writes the dead generation\'s '
          'number into its slot, replacing the root over the dead chain',
    );
    expect(notes(fourth.workspace!), <String>[
      'перше сидіння',
      'після відкату',
    ]);
    expect(
      await fourth.workspace!.readObject(
        fourth.workspace!.contentRecords.whereType<PhotoRecord>().single,
      ),
      photo,
    );
    await fourth.closeSpace();
  });
}
