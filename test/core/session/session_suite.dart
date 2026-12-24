/// Every assertion here is a way of asking whether that survived contact with
/// code.
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:chaff/core/container/block.dart';
import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/block_key.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/copy_on_write.dart';
import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/container/index_block.dart';
import 'package:chaff/core/container/occupancy_store.dart';
import 'package:chaff/core/container/reserve_ledger.dart';
import 'package:chaff/core/container/root_block.dart';
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/container/space_allocator.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/session/session_plan.dart';
import 'package:chaff/core/session/space_session.dart';
import 'package:chaff/core/session/write_budget.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/initialised_container.dart';

void runSessionSuite() {
  late SecureKeyAllocator allocator;
  late CryptoPrimitives crypto;
  late BlockCodec codec;
  late RootLocator locator;
  late CopyOnWriteWriter writer;
  late OccupancyStore store;
  late Directory tmp;

  setUpAll(() {
    final sodium = LibsodiumBindings.open();
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    crypto = CryptoPrimitives(sodium);
    codec = BlockCodec(crypto: crypto, random: Random(41));
    locator = RootLocator(crypto: crypto, allocator: allocator);
    writer = CopyOnWriteWriter(codec: codec, locator: locator);
    store = OccupancyStore(codec: codec);
  });

  setUp(() => tmp = Directory.systemTemp.createTempSync('chaff_session'));
  tearDown(() => tmp.deleteSync(recursive: true));

  SecureKey keyOf(List<int> seed) {
    final k = allocator.allocate(32);
    k.bytes.fillRange(0, 32, 0);
    k.bytes.setRange(0, seed.length, seed);
    return k;
  }

  group('the budget quantises, and nothing below it is visible', () {
    const budget = WriteBudget(base: 8);

    test('a session that writes nothing still writes N', () {
      expect(budget.levelFor(0), 8);
      expect(
        budget.paddingFor(0),
        8,
        reason:
            'opening a space and closing it without typing must look '
            'exactly like a session of work',
      );
    });

    test('one write and seven writes are the same size on disk', () {
      expect(budget.levelFor(1), budget.levelFor(7));
      expect(budget.levelFor(1), 8);
    });

    test('levels step by four, not smoothly', () {
      expect(budget.levelFor(8), 8);
      expect(budget.levelFor(9), 32);
      expect(budget.levelFor(32), 32);
      expect(budget.levelFor(33), 128);
      // The step is visible — that is unavoidable — but it is a few-valued
      // signal rather than a continuous one.
      expect(budget.levelFor(200), 512);
    });

    test('the real budget is 512 blocks', () {
      expect(writeBudgetBlocks, 512);
      expect(const WriteBudget().levelFor(0), 512);
    });
  });

  group('a commit is shaped, not sized by activity', () {
    /// Builds a container with a bitmap, a ledger and one space.
    Future<
      ({
        ContainerFile container,
        Occupancy occupancy,
        SpaceOwnership ownership,
        List<int> grant,
      })
    >
    scenario(SecureKey occKey, {int blocks = 64}) async {
      // The shared initialiser, at this suite's old seed so the chosen occupied
      // set is unchanged.
      final container = await initialisedContainer(
        file: File('${tmp.path}/c.bin'),
        allocator: allocator,
        codec: codec,
        store: store,
        occupancyKey: occKey,
        blocks: blocks,
        seed: 29,
      );

      final occ = (await store.load(
        container: container,
        occupancyKey: occKey,
      ))!;

      final ownership = SpaceOwnership(const <BlockRun>[]);
      // Seeded placement, and the reason is this fixture's, not taste. The root
      // below is written at a KEK-derived position this scenario never takes
      // out of the ledger.
      final grant =
          SpaceAllocator(
            policy: RandomisedGrantPolicy(
              random: Random(31),
              minimumBlocks: 16,
              maximumBlocks: 24,
            ),
            random: Random(41),
          ).claim(
            ledger: occ.ledger,
            ownership: ownership,
            needed: 4,
            totalBlocks: container.geometry.totalBlocks,
          );
      return (
        container: container,
        occupancy: occ,
        ownership: ownership,
        grant: grant,
      );
    }

    SpaceSession sessionFor(
      ({
        ContainerFile container,
        Occupancy occupancy,
        SpaceOwnership ownership,
        List<int> grant,
      })
      s,
      SecureKey dek, {
      int base = 8,
    }) => SpaceSession(
      container: s.container,
      writer: writer,
      planner: SessionPlanner(random: Random(37)),
      ownership: s.ownership,
      ledger: s.occupancy.ledger,
      dek: dek,
      blockKeys: BlockKeyDeriver(crypto: crypto, allocator: allocator),
      budget: WriteBudget(base: base),
    );

    Future<CommitShape> commitWith(
      SpaceSession session,
      SecureKey kek,
      SecureKey dek,
      int indexHead, {
      List<({int from, int to})>? relocations,
    }) {
      // The index head follows its block if padding relocates it. Building the
      // root lazily is what makes that possible: a root captured before the
      // padding was planned would name a block that is now noise.
      var head = indexHead;
      return session.commit(
        kek: kek,
        rootProbe: 0,
        root: () => RootBlock(
          formatVersion: RootBlock.currentVersion,
          generation: 1,
          dek: Uint8List.fromList(dek.bytes),
          indexHead: head,
          indexBlocks: 1,
          ownedBlocks: 4,
          flags: const SpaceFlags(0),
          createdProfile: 0,
        ),
        ephemeralKey: () => keyOf([0x22]),
        onRelocated: ({required int from, required int to}) {
          if (from == head) head = to;
          relocations?.add((from: from, to: to));
        },
      );
    }

    test('a miscounted last seal is its own Error, never folded into the '
        'one failure', () async {
      final occKey = keyOf([1]);
      final s = await scenario(occKey);
      addTearDown(s.container.close);
      final kek = keyOf([2]);
      final dek = keyOf([3]);
      final session = sessionFor(s, dek);

      await expectLater(
        session.commit(
          kek: kek,
          rootProbe: 0,
          root: () => throw StateError('not reached'),
          ephemeralKey: () => keyOf([0x22]),
          onRelocated: ({required int from, required int to}) {},
          sealLast: () => <PendingWrite>[
            PendingWrite(position: s.grant.first, bytes: Uint8List(blockBytes)),
          ],
        ),
        throwsA(isA<SealCountMismatch>()),
        reason:
            'an ArgumentError here is caught by SpaceWorkspace.commit\'s '
            'blanket catch with every data cause, and the sitting is lost '
            'without a word',
      );
    });

    test('an empty session writes exactly N blocks', () async {
      final occKey = keyOf([1]);
      final s = await scenario(occKey);
      addTearDown(s.container.close);
      final kek = keyOf([2]);
      final dek = keyOf([3]);

      final shape = await commitWith(
        sessionFor(s, dek),
        kek,
        dek,
        s.grant.first,
      );

      expect(shape.realBlocks, 0);
      expect(
        shape.totalBlocks,
        8,
        reason: 'a session that writes nothing still writes N',
      );
      expect(shape.paddingBlocks, 8);

      for (final k in [occKey, kek, dek]) {
        k.dispose();
      }
    });

    test('a position queued twice is one write, and the level counts it once '
        '', () async {
      final occKey = keyOf([4]);
      final s = await scenario(occKey);
      addTearDown(s.container.close);
      final kek = keyOf([5]);
      final dek = keyOf([6]);
      // Base 1, so the levels one write and two writes draw differ (1 and 4N =
      // 4). At base 2 both draw 2 and the level assertion is blind.
      final session = sessionFor(s, dek, base: 1);
      for (var i = 0; i < 2; i++) {
        session.enqueue(
          QueuedWrite(
            position: s.grant.first,
            payload: BlockPayload(
              type: BlockType.indexBlock,
              flags: 0,
              body: Uint8List(16),
            ),
          ),
        );
      }
      final shape = await commitWith(session, kek, dek, s.grant.first);

      expect(shape.realBlocks, 1);
      expect(
        shape.totalBlocks,
        1,
        reason:
            'counted over writes, two queued writes to one block would '
            'draw the level for two and reach the disk as one',
      );
      for (final k in [occKey, kek, dek]) {
        k.dispose();
      }
    });

    test(
      'sessions differing only in activity are the same size on disk',
      () async {
        final shapes = <int>[];
        for (final activity in [0, 1, 5]) {
          final occKey = keyOf([9]);
          final s = await scenario(occKey);
          final kek = keyOf([2]);
          final dek = keyOf([3]);
          final session = sessionFor(s, dek);
          for (var i = 0; i < activity; i++) {
            session.enqueue(
              QueuedWrite(
                position: s.grant[i % s.grant.length],
                payload: BlockPayload(
                  type: BlockType.indexBlock,
                  flags: 0,
                  body: Uint8List(16),
                ),
              ),
            );
          }
          final shape = await commitWith(session, kek, dek, s.grant.first);
          shapes.add(shape.totalBlocks);
          await s.container.close();
          for (final k in [occKey, kek, dek]) {
            k.dispose();
          }
        }
        expect(
          shapes.toSet().length,
          1,
          reason:
              'block counts $shapes differ, so the number of blocks '
              'written tracks activity — which is exactly what the write budget removes',
        );
      },
    );

    test('padding re-encrypts the space own occupied blocks, verified on '
        'disk', () async {
      final occKey = keyOf([5]);
      // 256 blocks, not the default 64. A level of 64 needs 64 distinct blocks,
      // and a 64-block container at 85 % occupancy cannot supply them.
      final s = await scenario(occKey, blocks: 256);
      addTearDown(s.container.close);
      final kek = keyOf([6]);
      final dek = keyOf([7]);
      final keys = BlockKeyDeriver(crypto: crypto, allocator: allocator);

      // The space must actually hold content before padding can move it.
      final content = <int, Uint8List>{};
      final filled = s.grant.take(s.grant.length ~/ 2).toList();
      expect(filled, isNotEmpty, reason: 'the grant is too small to test with');

      final first = sessionFor(s, dek, base: 8);
      for (final b in filled) {
        final body = Uint8List.fromList(
          List<int>.generate(64, (i) => (b * 7 + i) & 0xFF),
        );
        content[b] = body;
        first.enqueue(
          QueuedWrite(
            position: b,
            payload: BlockPayload(
              type: BlockType.extentBlock,
              flags: 0,
              body: body,
            ),
          ),
        );
      }
      await commitWith(first, kek, dek, s.grant.first);

      Future<Uint8List?> bodyAt(int position) async {
        final key = keys.keyFor(dek: dek, index: position);
        try {
          final payload = codec.open(
            key: key,
            block: await s.container.readBlock(position),
          );
          return payload?.body;
        } finally {
          key.dispose();
        }
      }

      for (final b in filled) {
        expect(
          await bodyAt(b),
          content[b],
          reason: 'the fixture write itself did not land',
        );
      }

      // Now a second session whose padding may draw on those blocks.
      final session = sessionFor(s, dek, base: 64);
      for (final b in filled) {
        session.noteOccupied(b);
      }

      final before = <int, Uint8List>{};
      for (final b in s.grant) {
        before[b] = await s.container.readBlock(b);
      }

      final relocations = <({int from, int to})>[];
      final shape = await commitWith(
        session,
        kek,
        dek,
        s.grant.first,
        relocations: relocations,
      );
      expect(shape.totalBlocks, 64);

      var rewritten = 0;
      for (final b in s.grant) {
        final now = await s.container.readBlock(b);
        if (!_sameBytes(before[b]!, now)) rewritten++;
      }

      expect(
        rewritten,
        greaterThan(0),
        reason:
            'no block the space already owned was re-encrypted. '
            'If churn is confined to free space, the set of blocks that '
            'never change converges on OTHER spaces\' blocks, and the '
            'multi-snapshot adversary\'s question flips from "what moved?" '
            'to "what never moves?" — which such a design answers perfectly',
      );

      expect(
        relocations,
        isNotEmpty,
        reason:
            'padding variant (a) never ran, so this test would pass on an '
            'implementation that only ever noises the reserve',
      );

      // The assertion the old test was missing. It checked that the bytes
      // CHANGED, and a rewrite that destroys the block changes them too.
      for (final move in relocations) {
        expect(
          await bodyAt(move.to),
          content[move.from],
          reason:
              'relocation lost the block\'s content'
              'says SAME PLAINTEXT at a new copy-on-write position',
        );
        expect(
          await bodyAt(move.from),
          isNull,
          reason:
              'the vacated block still decrypts; relocation requires '
              'container[old_pos] <- NOISE_BLOCK() immediately, not eventually',
        );
        content[move.to] = content.remove(move.from)!;
      }

      // Nothing the space held before the session is gone after it.
      for (final entry in content.entries) {
        expect(
          await bodyAt(entry.key),
          entry.value,
          reason: 'a record the space owned did not survive the session',
        );
      }

      for (final k in [occKey, kek, dek]) {
        k.dispose();
      }
    });

    test('a relocation whose source does not read moves nothing — the '
        'read-back guard has a lock', () async {
      // `copy_on_write.dart` refuses to relocate a block it could not read: "a
      // padding path that can write without having successfully read is a
      // padding path that can destroy a user's record".
      final occKey = keyOf([5]);
      final s = await scenario(occKey, blocks: 256);
      addTearDown(s.container.close);
      final kek = keyOf([6]);
      final dek = keyOf([7]);

      final damaged = s.grant.take(s.grant.length ~/ 2).toList();
      expect(
        damaged,
        isNotEmpty,
        reason: 'the grant is too small to test with',
      );
      final rng = Random(53);
      for (final b in damaged) {
        await s.container.writeBlock(
          b,
          Uint8List.fromList(
            List<int>.generate(blockBytes, (_) => rng.nextInt(256)),
          ),
        );
      }

      final session = sessionFor(s, dek, base: 64);
      for (final b in damaged) {
        session.noteOccupied(b);
      }
      final relocations = <({int from, int to})>[];
      await commitWith(
        session,
        kek,
        dek,
        s.grant.last,
        relocations: relocations,
      );

      expect(
        relocations,
        isEmpty,
        reason:
            'a block that did not read was moved: its new position holds '
            'whatever the relocation made up, and its old one became noise',
      );

      for (final k in [occKey, kek, dek]) {
        k.dispose();
      }
    });

    test('write order is shuffled', () {
      final planner = SessionPlanner(random: Random(5));
      final plan = List<PendingWrite>.generate(
        64,
        (i) => PendingWrite(position: i, bytes: Uint8List(blockBytes)),
      );
      final shuffled = planner.shuffle(plan);
      expect(shuffled.length, plan.length);
      expect(
        shuffled.map((w) => w.position).toSet(),
        plan.map((w) => w.position).toSet(),
      );
      expect(
        shuffled.map((w) => w.position).toList(),
        isNot(plan.map((w) => w.position).toList()),
        reason:
            'an order that put real data first and padding last would '
            'make the real count readable from write timing alone',
      );
    });

    test('a space may take only one grant per session', () async {
      final occKey = keyOf([8]);
      final s = await scenario(occKey);
      addTearDown(s.container.close);
      final dek = keyOf([9]);
      final session = sessionFor(s, dek);
      final alloc = SpaceAllocator(
        policy: RandomisedGrantPolicy(
          random: Random(2),
          minimumBlocks: 4,
          maximumBlocks: 8,
        ),
      );

      session.takeGrant(
        allocator: alloc,
        needed: 1,
        totalBlocks: s.container.geometry.totalBlocks,
      );
      expect(
        () => session.takeGrant(
          allocator: alloc,
          needed: 1,
          totalBlocks: s.container.geometry.totalBlocks,
        ),
        throwsA(isA<GrantAlreadyTaken>()),
        reason:
            'M3 converts filling the container into dozens of open/close '
            'cycles, each paying OPEN_TIME_BUDGET',
      );
      occKey.dispose();
      dek.dispose();
    });

    test('the portion claimed at open is not the session\'s one grant '
        '', () async {
      // The rewording, at the only level where it can fail cleanly. A workspace
      // test cannot see this: the top-up and the grant both end as blocks the
      // space owns, so a top-up that spent the grant still leaves a sitting
      // with more room than it had.
      final occKey = keyOf([14]);
      final s = await scenario(occKey);
      addTearDown(s.container.close);
      final dek = keyOf([15]);
      final session = sessionFor(s, dek);
      // A portion larger than the fixture's own grant, so the space's stock is
      // genuinely short and the branch under test is the one that runs.
      final alloc = SpaceAllocator(
        policy: RandomisedGrantPolicy(
          random: Random(4),
          minimumBlocks: 40,
          maximumBlocks: 48,
        ),
      );
      final total = s.container.geometry.totalBlocks;

      expect(
        session.topUpAtOpen(allocator: alloc, totalBlocks: total),
        isNotEmpty,
        reason: 'the premise: this space\'s stock is below a portion',
      );

      // What is asserted is the reason a claim fails, not that it succeeds.
      // This fixture's reserve is smaller than two portions, so the
      // need-triggered grant may well be refused for want of blocks — which is
      // a fact about the container.
      Object? thrown;
      try {
        session.takeGrant(allocator: alloc, needed: 1, totalBlocks: total);
      } catch (error) {
        thrown = error;
      }
      expect(
        thrown,
        isNot(isA<GrantAlreadyTaken>()),
        reason:
            'at most one NEED-TRIGGERED grant '
            'per session. A top-up that consumed it would buy room and spend '
            'the rule that makes the rest of the sitting possible',
      );
      expect(
        () =>
            session.takeGrant(allocator: alloc, needed: 1, totalBlocks: total),
        throwsA(isA<GrantAlreadyTaken>()),
        reason: 'and the limit itself is untouched',
      );
      occKey.dispose();
      dek.dispose();
    });

    test('a released position goes back to the free set, and costs no '
        'second grant', () async {
      // The chain's reservation holds one block more than the stream needs, and
      // hands the surplus back at the commit so the padding may still draw on
      // it.
      final occKey = keyOf([12]);
      final s = await scenario(occKey);
      addTearDown(s.container.close);
      final dek = keyOf([13]);
      final session = sessionFor(s, dek);
      final alloc = SpaceAllocator(
        policy: RandomisedGrantPolicy(
          random: Random(3),
          minimumBlocks: 4,
          maximumBlocks: 8,
        ),
      );
      final total = s.container.geometry.totalBlocks;

      final first = session.positionsFor(
        count: 2,
        allocator: alloc,
        totalBlocks: total,
      );
      final second = session.positionsFor(
        count: 2,
        allocator: alloc,
        totalBlocks: total,
      );
      expect(
        second.toSet().intersection(first.toSet()),
        isEmpty,
        reason: 'the premise: a handed-out block is not handed out twice',
      );

      session.release(first);

      final again = session.positionsFor(
        count: 2,
        allocator: alloc,
        totalBlocks: total,
      );
      expect(
        again.toSet(),
        first.toSet(),
        reason:
            'the released blocks are the free set\'s next answer — without '
            'this the surplus of every chain reservation would be blocks the '
            'space owns, holds nothing, and can never use again this session',
      );
      occKey.dispose();
      dek.dispose();
    });

    test('a committed session refuses further work', () async {
      final occKey = keyOf([10]);
      final s = await scenario(occKey);
      addTearDown(s.container.close);
      final kek = keyOf([11]);
      final dek = keyOf([12]);
      final session = sessionFor(s, dek);
      await commitWith(session, kek, dek, s.grant.first);
      expect(
        () => session.enqueue(
          QueuedWrite(
            position: s.grant.first,
            payload: BlockPayload(
              type: BlockType.indexBlock,
              flags: 0,
              body: Uint8List(4),
            ),
          ),
        ),
        throwsStateError,
      );
      for (final k in [occKey, kek, dek]) {
        k.dispose();
      }
    });
  });
}

bool _sameBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
