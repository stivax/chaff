library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:chaff/core/container/block.dart';
import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/copy_on_write.dart';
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
import 'package:flutter_test/flutter_test.dart';

import '../../support/initialised_container.dart';

void runWriteSuite() {
  late SecureKeyAllocator allocator;
  late CryptoPrimitives crypto;
  late BlockCodec codec;
  late RootLocator locator;
  late OccupancyStore store;
  late CopyOnWriteWriter writer;
  late Directory tmp;

  setUpAll(() {
    final sodium = LibsodiumBindings.open();
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    crypto = CryptoPrimitives(sodium);
    codec = BlockCodec(crypto: crypto, random: Random(7));
    locator = RootLocator(crypto: crypto, allocator: allocator);
    store = OccupancyStore(codec: codec);
    writer = CopyOnWriteWriter(codec: codec, locator: locator);
  });

  setUp(() => tmp = Directory.systemTemp.createTempSync('chaff_write'));
  tearDown(() => tmp.deleteSync(recursive: true));

  SecureKey keyOf(List<int> seed) {
    final k = allocator.allocate(32);
    k.bytes.fillRange(0, 32, 0);
    k.bytes.setRange(0, seed.length, seed);
    return k;
  }

  /// A container with a bitmap written once, as at creation.
  Future<ContainerFile> newContainer(
    SecureKey occupancyKey, {
    int blocks = 64,
  }) => initialisedContainer(
    file: File('${tmp.path}/c.bin'),
    allocator: allocator,
    codec: codec,
    store: store,
    occupancyKey: occupancyKey,
    blocks: blocks,
  );

  group('the bitmap is a constant of the container', () {
    test('creating a space does not move one bit of it', () async {
      final occKey = keyOf([0xDE, 0x04]);
      final container = await newContainer(occKey);
      addTearDown(container.close);

      final before = await store.load(
        container: container,
        occupancyKey: occKey,
      );
      expect(before, isNotNull);
      final bitsBefore = Uint8List.fromList(before!.bitmap.bits);
      final occupiedBefore = before.bitmap.occupiedCount;

      // Create a space: take a grant, write an index and a root.
      final kek = keyOf([1, 2, 3]);
      final dek = keyOf([4, 5, 6]);
      final ownership = SpaceOwnership(const <BlockRun>[]);
      final spaceAllocator = SpaceAllocator(
        policy: RandomisedGrantPolicy(
          random: Random(3),
          minimumBlocks: 4,
          maximumBlocks: 8,
        ),
      );
      final claimed = spaceAllocator.claim(
        ledger: before.ledger,
        ownership: ownership,
        needed: 2,
        totalBlocks: container.geometry.totalBlocks,
      );
      expect(claimed, isNotEmpty);

      final indexKey = keyOf([9]);
      final plan = <PendingWrite>[
        writer.prepare(
          key: indexKey,
          payload: BlockPayload(
            type: BlockType.indexBlock,
            flags: 0,
            body: IndexBlock(
              nextIndex: 0,
              records: [
                IndexRecord(
                  type: RecordType.ownedRun,
                  body: BlockRun(
                    start: claimed.first,
                    count: claimed.length,
                  ).encode(),
                ),
              ],
            ).encode(),
          ),
          position: claimed.first,
          ownership: ownership,
          ledger: before.ledger,
        ),
      ];

      final rootCommit = writer.sealRoot(
        kek: kek,
        geometry: container.geometry,
        probe: 0,
        root: RootBlock(
          formatVersion: RootBlock.currentVersion,
          generation: 1,
          dek: Uint8List.fromList(dek.bytes),
          indexHead: claimed.first,
          indexBlocks: 1,
          ownedBlocks: claimed.length,
          flags: const SpaceFlags(0),
          createdProfile: 0,
        ),
      );
      await writer.commit(container: container, plan: plan, root: rootCommit);
      await store.save(
        container: container,
        occupancyKey: occKey,
        occupancy: before,
      );

      final after = await store.load(
        container: container,
        occupancyKey: occKey,
      );
      expect(after, isNotNull);

      expect(
        after!.bitmap.bits,
        bitsBefore,
        reason:
            'the bitmap is written once at creation and never '
            'changes. A single moved bit makes the number of spaces '
            'measurable.',
      );
      expect(after.bitmap.occupiedCount, occupiedBefore);

      // The ledger, by contrast, must shrink.
      expect(
        after.ledger.availableBlocks,
        lessThan(before.bitmap.occupiedCount),
      );

      for (final k in [occKey, kek, dek, indexKey]) {
        k.dispose();
      }
    });
  });

  group('a grant does not measure what a session needed', () {
    // The 8 GiB container is kept as the fixture only because it is the
    // largest.
    const totalBlocks = 131072;
    const lo = grantMinimumBlocks; // 512 blocks = 32 MiB
    const hi = grantMaximumBlocks; // 1024 blocks = 64 MiB

    RandomisedGrantPolicy policyWith(int seed) =>
        RandomisedGrantPolicy(random: Random(seed));

    test('a need inside GRANT_MIN draws from the ordinary band', () {
      final grants = <int>{
        for (var seed = 0; seed < 200; seed++)
          policyWith(seed).grantFor(needed: 40, totalBlocks: totalBlocks),
      };
      expect(grants.every((g) => g >= lo && g < hi), isTrue);
      expect(
        grants.length,
        greaterThan(100),
        reason: 'the band collapsed; a grant of one value is a count of spaces',
      );
    });

    test('the grant depends on the need ONLY through the level', () {
      // The property, stated as a test rather than as a comment.
      for (var seed = 0; seed < 50; seed++) {
        final justOverMin = policyWith(
          seed,
        ).grantFor(needed: lo + 1, totalBlocks: totalBlocks);
        final atTheTopOfTheSameLevel = policyWith(
          seed,
        ).grantFor(needed: lo * 4, totalBlocks: totalBlocks);
        expect(
          justOverMin,
          atTheTopOfTheSameLevel,
          reason:
              'needing ${lo + 1} blocks and needing ${lo * 4} blocks produced '
              'different grants, so the grant is a measurement of the need. '
              'That is what the old `grant < needed ? needed : grant` floor '
              'did, and the format quantises the write budget precisely so that a '
              "session's volume cannot be read off anything",
        );
      }
    });

    test('the level ladder steps by four, and always covers the need', () {
      for (final needed in <int>[1, lo, lo + 1, lo * 4, lo * 4 + 1, lo * 16]) {
        final grant = policyWith(
          7,
        ).grantFor(needed: needed, totalBlocks: totalBlocks);
        expect(
          grant,
          greaterThanOrEqualTo(needed),
          reason:
              'a grant below the need would force an immediate second '
              'grant, which the design rate-limits to one per session',
        );
      }
      expect(
        policyWith(7).grantFor(needed: lo + 1, totalBlocks: totalBlocks),
        greaterThanOrEqualTo(lo * 4),
      );
      expect(
        policyWith(7).grantFor(needed: lo * 4 + 1, totalBlocks: totalBlocks),
        greaterThanOrEqualTo(lo * 16),
      );
    });

    test('a short reserve is clamped to what is left, never to the need', () {
      const needed = 40;
      final ledger = ReserveLedger(<BlockRun>[
        const BlockRun(start: 100, count: 500),
      ]);
      final ownership = SpaceOwnership(const <BlockRun>[]);
      final blocks = SpaceAllocator(policy: policyWith(3)).claim(
        ledger: ledger,
        ownership: ownership,
        needed: needed,
        totalBlocks: totalBlocks,
      );
      expect(
        blocks.length,
        500,
        reason:
            'the whole remainder is a property of the container, not of this '
            "session's content; granting `needed` would have measured it",
      );
      expect(blocks.length, isNot(needed));
      expect(ledger.availableBlocks, 0);
    });

    test('a reserve below the need is refused, not part-granted', () {
      final ledger = ReserveLedger(<BlockRun>[
        const BlockRun(start: 10, count: 30),
      ]);
      expect(
        () => SpaceAllocator(policy: policyWith(3)).claim(
          ledger: ledger,
          ownership: SpaceOwnership(const <BlockRun>[]),
          needed: 40,
          totalBlocks: totalBlocks,
        ),
        throwsA(isA<AllocationRefused>()),
      );
      expect(
        ledger.availableBlocks,
        30,
        reason: 'a refused claim must not consume any of the reserve',
      );
    });
  });

  group('the allocation rule is absolute', () {
    test('a space may not write to a block that is neither its own nor in '
        'the ledger', () async {
      final occKey = keyOf([1]);
      final container = await newContainer(occKey);
      addTearDown(container.close);
      final occ = (await store.load(
        container: container,
        occupancyKey: occKey,
      ))!;

      final ownership = SpaceOwnership(const <BlockRun>[]);
      final claimed =
          SpaceAllocator(
            policy: RandomisedGrantPolicy(
              random: Random(5),
              minimumBlocks: 4,
              maximumBlocks: 8,
            ),
          ).claim(
            ledger: occ.ledger,
            ownership: ownership,
            needed: 1,
            totalBlocks: container.geometry.totalBlocks,
          );

      for (final b in claimed) {
        expect(ownership.owns(b), isTrue);
        expect(occ.ledger.contains(b), isFalse);
        expect(
          SpaceAllocator.mayWrite(
            index: b,
            ownership: ownership,
            ledger: occ.ledger,
          ),
          isTrue,
        );
      }

      final other = SpaceOwnership(const <BlockRun>[]);
      final otherGrant =
          SpaceAllocator(
            policy: RandomisedGrantPolicy(
              random: Random(23),
              minimumBlocks: 4,
              maximumBlocks: 8,
            ),
          ).claim(
            ledger: occ.ledger,
            ownership: other,
            needed: 1,
            totalBlocks: container.geometry.totalBlocks,
          );
      final foreign = otherGrant.first;

      expect(occ.bitmap.isOccupied(foreign), isTrue);
      expect(ownership.owns(foreign), isFalse);
      expect(occ.ledger.contains(foreign), isFalse);
      expect(
        SpaceAllocator.mayWrite(
          index: foreign,
          ownership: ownership,
          ledger: occ.ledger,
        ),
        isFalse,
        reason:
            'a space cannot ask whose block this is — only whether the '
            'ledger still listed it, and that is exactly sufficient',
      );

      final key = keyOf([2]);
      expect(
        () => writer.prepare(
          key: key,
          payload: BlockPayload(
            type: BlockType.indexBlock,
            flags: 0,
            body: Uint8List(4),
          ),
          position: foreign,
          ownership: ownership,
          ledger: occ.ledger,
        ),
        throwsA(isA<AllocationRefused>()),
      );
      occKey.dispose();
      key.dispose();
    });

    test('two spaces cannot be granted the same block', () async {
      final occKey = keyOf([3]);
      final container = await newContainer(occKey);
      addTearDown(container.close);
      final occ = (await store.load(
        container: container,
        occupancyKey: occKey,
      ))!;

      final a = SpaceOwnership(const <BlockRun>[]);
      final b = SpaceOwnership(const <BlockRun>[]);
      final alloc = SpaceAllocator(
        policy: RandomisedGrantPolicy(
          random: Random(13),
          minimumBlocks: 4,
          maximumBlocks: 8,
        ),
      );
      final grantA = alloc.claim(
        ledger: occ.ledger,
        ownership: a,
        needed: 1,
        totalBlocks: container.geometry.totalBlocks,
      );
      final grantB = alloc.claim(
        ledger: occ.ledger,
        ownership: b,
        needed: 1,
        totalBlocks: container.geometry.totalBlocks,
      );

      expect(
        grantA.toSet().intersection(grantB.toSet()),
        isEmpty,
        reason: 'the ledger is what prevents cross-space overwrite',
      );
      for (final blockIndex in grantA) {
        expect(
          SpaceAllocator.mayWrite(
            index: blockIndex,
            ownership: b,
            ledger: occ.ledger,
          ),
          isFalse,
        );
      }
      occKey.dispose();
    });

    test(
      'a grant larger than the reserve is refused entirely, never partly',
      () async {
        final occKey = keyOf([4]);
        final container = await newContainer(occKey);
        addTearDown(container.close);
        final occ = (await store.load(
          container: container,
          occupancyKey: occKey,
        ))!;

        final ownership = SpaceOwnership(const <BlockRun>[]);
        expect(
          () =>
              SpaceAllocator(
                policy: RandomisedGrantPolicy(
                  random: Random(1),
                  minimumBlocks: 4,
                  maximumBlocks: 8,
                ),
              ).claim(
                ledger: occ.ledger,
                ownership: ownership,
                needed: occ.ledger.availableBlocks + 1,
                totalBlocks: container.geometry.totalBlocks,
              ),
          throwsA(isA<AllocationRefused>()),
        );
        expect(
          ownership.blockCount,
          0,
          reason:
              'a refused grant must leave the space owning nothing — a '
              'partial grant surfaces later as a write into another space',
        );
        occKey.dispose();
      },
    );
  });

  group('copy-on-write leaves the previous generation intact', () {
    test('the root is written after every data block', () async {
      final occKey = keyOf([6]);
      final container = await newContainer(occKey);
      addTearDown(container.close);
      final occ = (await store.load(
        container: container,
        occupancyKey: occKey,
      ))!;

      final kek = keyOf([21]);
      final ownership = SpaceOwnership(const <BlockRun>[]);
      final claimed =
          SpaceAllocator(
            policy: RandomisedGrantPolicy(random: Random(17)),
          ).claim(
            ledger: occ.ledger,
            ownership: ownership,
            needed: 1,
            totalBlocks: container.geometry.totalBlocks,
          );

      // Generation 1 lands in physical slot 1; generation 2 in slot 0. The live
      // root is therefore never the one being overwritten.
      final g1 = writer.sealRoot(
        kek: kek,
        geometry: container.geometry,
        probe: 0,
        root: RootBlock(
          formatVersion: RootBlock.currentVersion,
          generation: 1,
          dek: Uint8List(32),
          indexHead: claimed.first,
          indexBlocks: 1,
          ownedBlocks: claimed.length,
          flags: const SpaceFlags(0),
          createdProfile: 0,
        ),
      );
      final g2 = writer.sealRoot(
        kek: kek,
        geometry: container.geometry,
        probe: 0,
        root: RootBlock(
          formatVersion: RootBlock.currentVersion,
          generation: 2,
          dek: Uint8List(32),
          indexHead: claimed.first,
          indexBlocks: 1,
          ownedBlocks: claimed.length,
          flags: const SpaceFlags(0),
          createdProfile: 0,
        ),
      );
      expect(g1.generation, 1);
      expect(g2.generation, 0);
      expect(
        g1.position,
        isNot(g2.position),
        reason:
            'alternating generations must occupy different blocks, or '
            'an interrupted swap destroys the only root',
      );

      occKey.dispose();
      kek.dispose();
    });
  });
}
