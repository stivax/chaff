/// Only the Keystore is a stand-in, and its burn changes what the burn alias
/// answers, so a burn-class space really stops opening.
@Timeout(Duration(minutes: 5))
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/occupancy_store.dart';
import 'package:chaff/core/container/reserve_ledger.dart';
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:chaff/core/session/write_budget.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:chaff/features/duress/data/repositories/duress_repository_impl.dart';
import 'package:chaff/features/duress/presentation/cubit/duress_cubit.dart';
import 'package:chaff/features/duress/presentation/cubit/duress_state.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/live_repository.dart';
import '../../support/root_preflight.dart';

void main() {
  late LiveRepositoryFixture fixture;
  late SpaceRepositoryImpl session;
  late DuressRepositoryImpl duress;

  const everyday = 'щоденний секрет';
  const coerced = 'аварійний секрет';

  setUp(() async {
    fixture = await LiveRepositoryFixture.create(blocks: 256);
    // Small-scale budget and grants: the product's are larger than this whole
    // container, and a session at that scale leaves no free block for the
    // duress root — see [LiveRepositoryFixture.workspaceOpener].
    session = fixture.repository(
      budget: const WriteBudget(base: 8),
      grants: RandomisedGrantPolicy(minimumBlocks: 10, maximumBlocks: 20),
    );
    duress = DuressRepositoryImpl(
      session: session,
      duress: fixture.duressOf(),
      allocator: fixture.allocator,
    );
  });

  tearDown(() async {
    await session.closeSpace();
    fixture.dispose();
  });

  List<int> b(String s) => List<int>.of(utf8.encode(s));

  Future<void> open(String secret) async {
    final opened = await session.open(b(secret));
    expect(opened.isRight(), isTrue, reason: '"$secret" must open');
  }

  List<String> notes() => <String>[
    for (final r in session.workspace!.contentRecords)
      if (r is NoteRecord) r.text,
  ];

  RootPreflight preflight() => RootPreflight(
    crypto: fixture.crypto,
    allocator: fixture.allocator,
    kekDeriver: fixture.kekDeriver(),
    locator: RootLocator(crypto: fixture.crypto, allocator: fixture.allocator),
  );

  /// A duress secret the open sitting can take — chain clear of the slots it
  /// already queued, one slot in its live reserve.
  Future<String> addable(String base) {
    final ws = session.workspace!;
    final check = preflight();
    return RootPreflight.choose(
      base,
      (secret) async => RootPreflight.duressAddPossible(
        await check.chains(container: ws.container, secret: secret),
        free: ws.reserveContains,
        queued: ws.claimedDuressSlots,
      ),
    );
  }

  /// A secret the closed container can create a space under — a free pair on
  /// one probe and the creation's two blocks behind it. Asked of the bitmap on
  /// the disk, which with no sitting open is the live reserve.
  Future<String> creatable(
    String base, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async {
    final container = await ContainerFile.openWrite(fixture.containerFile);
    final occupancyKey = await fixture.keystore.occupancyKey(
      crypto: fixture.crypto,
    );
    try {
      final ledger = (await OccupancyStore(
        codec: fixture.codec,
      ).load(container: container, occupancyKey: occupancyKey))!.ledger;
      final check = preflight();
      return await RootPreflight.choose(
        base,
        (secret) async => RootPreflight.createPossible(
          await check.chains(
            container: container,
            secret: secret,
            classVariant: switch (spaceClass) {
              SpaceClass.ordinary => ClassVariant.ordinary,
              SpaceClass.burn => ClassVariant.burn,
            },
          ),
          free: ledger.contains,
          available: ledger.availableBlocks,
        ),
      );
    } finally {
      occupancyKey.dispose();
      await container.close();
    }
  }

  /// One ordinary sitting that rewrites the index: open, write, commit.
  Future<void> sitting(String note) async {
    await open(everyday);
    final ws = session.workspace!;
    expect(
      ws.upsertNote(id: ws.newRecordId(), text: note, now: DateTime(2026, 9)),
      isTrue,
    );
    await session.closeSpace();
  }

  Future<void> createEverydayWithDuress() async {
    expect((await session.create(b(everyday))).isRight(), isTrue);
    expect((await duress.add(b(coerced))).isRight(), isTrue);
    await session.closeSpace();
  }

  group('the lock this stage exists for', () {
    test('add, three everyday sittings, then the duress secret opens the '
        'last one and burns', () async {
      await createEverydayWithDuress();
      for (var i = 1; i <= 3; i++) {
        await sitting('запис $i');
      }
      expect(fixture.keystore.burns, 0, reason: 'nothing has burned yet');

      await open(coerced);
      expect(fixture.keystore.burns, 1, reason: 'the duress open burns once');
      expect(
        notes(),
        containsAll(<String>['запис 1', 'запис 2', 'запис 3']),
        reason:
            'the duress secret shows the content of the LAST commit — a '
            'pointer that never ages, not a snapshot',
      );
    });

    test('a session opened through the duress secret commits, and the '
        'everyday secret then opens what it wrote', () async {
      await createEverydayWithDuress();
      await open(coerced);
      final ws = session.workspace!;
      ws.upsertNote(
        id: ws.newRecordId(),
        text: 'під примусом',
        now: DateTime(2026, 9),
      );
      await session.closeSpace();

      await open(everyday);
      expect(notes(), contains('під примусом'));
    });
  });

  test('a burn-class space created through the class choice is underivable '
      'after a duress open; the ordinary one is intact', () async {
    const burning = 'простір, що згорає';
    expect(
      (await session.create(b(burning), spaceClass: SpaceClass.burn)).isRight(),
      isTrue,
    );
    await session.closeSpace();
    await createEverydayWithDuress();

    // Before: both open.
    await open(burning);
    await session.closeSpace();

    await open(coerced);
    await session.closeSpace();
    expect(fixture.keystore.burns, 1);

    expect(
      (await session.open(b(burning))).isLeft(),
      isTrue,
      reason: 'the burn-class space must not open after a duress open',
    );
    await open(everyday);
    // `StubKeystore.aliases()` returns a constant, so that `expect` could not
    // go red; it was a claim dressed as a lock.
  });

  group('refusals are uniform', () {
    test('a burn-class space refuses a duress secret', () async {
      expect(
        (await session.create(
          b('згорає'),
          spaceClass: SpaceClass.burn,
        )).isRight(),
        isTrue,
      );
      expect((await duress.add(b(coerced))).isLeft(), isTrue);
    });

    test('the everyday secret itself is refused', () async {
      expect((await session.create(b(everyday))).isRight(), isTrue);
      expect((await duress.add(b(everyday))).isLeft(), isTrue);
    });

    test('a secret that opens another space is refused, and asking burns '
        'nothing', () async {
      expect((await session.create(b('інший простір'))).isRight(), isTrue);
      await session.closeSpace();
      expect((await session.create(b(everyday))).isRight(), isTrue);
      expect((await duress.add(b('інший простір'))).isLeft(), isTrue);
      expect(fixture.keystore.burns, 0);
    });

    test('an empty secret is refused', () async {
      expect((await session.create(b(everyday))).isRight(), isTrue);
      expect((await duress.add(<int>[])).isLeft(), isTrue);
    });

    test('the repository has its own copy the moment add is called '
        '', () async {
      expect((await session.create(b(everyday))).isRight(), isTrue);
      final mine = b(coerced);
      final call = duress.add(mine);
      mine.fillRange(0, mine.length, 0);
      expect((await call).isRight(), isTrue);
      await session.closeSpace();
      await open(coerced);
      expect(
        fixture.keystore.burns,
        1,
        reason: 'the secret that was added is the one typed, not zeros',
      );
    });

    test('a create with the empty secret, or U+0000, is refused, and an empty '
        'tap then opens nothing', () async {
      expect((await session.create(<int>[])).isLeft(), isTrue);
      expect((await session.create(<int>[0])).isLeft(), isTrue);
      expect((await session.open(<int>[])).isLeft(), isTrue);
    });

    // The lock runs the whole path: the add, the commit, then the empty open,
    // and asserts nothing burned.
    test('a secret equal to the empty field is refused, and an empty tap '
        'burns nothing', () async {
      expect((await session.create(b(everyday))).isRight(), isTrue);
      expect(
        (await duress.add(<int>[0])).isLeft(),
        isTrue,
        reason: '[0] is what an empty Screen 1 field derives from',
      );
      await session.closeSpace();
      await session.open(<int>[]);
      expect(
        fixture.keystore.burns,
        0,
        reason: 'an empty tap on Screen 1 must never burn',
      );
    });

    test(
      'with no space open, an add is refused and a removal is silent',
      () async {
        expect((await duress.add(b(coerced))).isLeft(), isTrue);
        await duress.remove(b(coerced));
      },
    );
  });

  group('removal', () {
    test('with the duress secret: after the sitting commits it opens nothing '
        'and burns nothing', () async {
      await createEverydayWithDuress();
      await open(everyday);
      await duress.remove(b(coerced));
      await session.closeSpace();

      expect((await session.open(b(coerced))).isLeft(), isTrue);
      expect(fixture.keystore.burns, 0);
    });

    test('with a wrong secret: nothing is removed', () async {
      await createEverydayWithDuress();
      await open(everyday);
      await duress.remove(b('не той'));
      await session.closeSpace();

      await open(coerced);
      expect(
        fixture.keystore.burns,
        1,
        reason: 'the duress secret still works — only it can remove itself',
      );
    });

    // The screen says "done" the moment the removal is queued; the removal
    // becomes a fact only in this sitting's commit, on leaving.
    test('a removal whose sitting\'s commit is lost: done was said, and the '
        'secret still opens and burns', () async {
      await createEverydayWithDuress();
      await open(everyday);

      // The screen's own claim, through the real Cubit over the real
      // repository — not a restatement of what the repository returns.
      final cubit = DuressCubit(duress: duress);
      addTearDown(cubit.close);
      await cubit.submit(
        secret: Uint8List.fromList(b(coerced)),
        repeat: Uint8List.fromList(b(coerced)),
        action: DuressAction.remove,
      );
      expect(
        cubit.state,
        isA<DuressDone>(),
        reason:
            'the screen says done at queue time; the commit that carries '
            'the removal has not even begun',
      );

      await fixture.source.last!.close();
      await session.closeSpace();
      expect(
        session.lastCommit,
        CommitOutcome.lost,
        reason:
            'the premise: this sitting\'s commit must actually fail, '
            'or the rest of the test asserts nothing',
      );

      // The lost commit undid the removal with the whole sitting: the duress
      // root is still on the disk, and under coercion the secret the user
      // believes is gone still opens and still burns.
      await open(coerced);
      expect(
        fixture.keystore.burns,
        1,
        reason:
            'the removal rode the session like every other write, and '
            'a lost session carries it away too',
      );
    });
  });

  test(
    'an add made in a sitting that then closes is on disk after the close',
    () async {
      // What the screen says (`duressWhen`): the change takes effect when the
      // user leaves. Leaving is the commit; after it the secret works.
      expect((await session.create(b(everyday))).isRight(), isTrue);
      expect((await duress.add(b(coerced))).isRight(), isTrue);
      await session.closeSpace();
      await open(coerced);
      expect(fixture.keystore.burns, 1);
    },
  );

  // Asked of the code, not of memory.
  test('several duress secrets: one per space and two on one space all open '
      'their own space, and each burns the class', () async {
    // Every success this test demands is one the geometry permits. The salt is
    // fresh per fixture, so a fixed secret's chain can meet a slot this sitting
    // already queued (≈ 3.1 % for А2) or find no free pair (≈ 0.4–9 % for the
    // burn spaces, by how full the reserve is).
    expect((await session.create(b('простір А'))).isRight(), isTrue);
    expect((await duress.add(b('аварійний А1'))).isRight(), isTrue);
    final a2 = await addable('аварійний А2');
    expect((await duress.add(b(a2))).isRight(), isTrue);
    session.workspace!.upsertNote(
      id: session.workspace!.newRecordId(),
      text: 'запис А',
      now: DateTime(2026, 9),
    );
    await session.closeSpace();
    final spaceB = await creatable('простір Б');
    expect((await session.create(b(spaceB))).isRight(), isTrue);
    expect((await duress.add(b('аварійний Б'))).isRight(), isTrue);
    session.workspace!.upsertNote(
      id: session.workspace!.newRecordId(),
      text: 'запис Б',
      now: DateTime(2026, 9),
    );
    await session.closeSpace();

    // A burn-class space that the first duress open must destroy.
    final burn1 = await creatable('згорає 1', spaceClass: SpaceClass.burn);
    expect(
      (await session.create(b(burn1), spaceClass: SpaceClass.burn)).isRight(),
      isTrue,
    );
    await session.closeSpace();

    await open('аварійний А1');
    expect(notes(), <String>['запис А']);
    expect(fixture.keystore.burns, 1);
    await session.closeSpace();
    expect((await session.open(b(burn1))).isLeft(), isTrue);

    await open(a2);
    expect(notes(), <String>['запис А']);
    await session.closeSpace();

    await open('аварійний Б');
    expect(notes(), <String>['запис Б']);
    await session.closeSpace();
    expect(
      fixture.keystore.burns,
      3,
      reason: 'every duress open burns, whichever space it opens',
    );

    // A burn-class space created AFTER a burn lives under the regenerated key —
    // and the next duress open, from any space, destroys it too.
    final burn2 = await creatable('згорає 2', spaceClass: SpaceClass.burn);
    expect(
      (await session.create(b(burn2), spaceClass: SpaceClass.burn)).isRight(),
      isTrue,
    );
    await session.closeSpace();
    await open(burn2);
    await session.closeSpace();
    await open('аварійний Б');
    await session.closeSpace();
    expect((await session.open(b(burn2))).isLeft(), isTrue);
  });
}
