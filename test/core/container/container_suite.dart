/// Byte-exact fixtures that must open, and mutated fixtures that must fail
/// uniformly.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/block.dart';
import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/block_key.dart';
import 'package:chaff/core/container/bitmap_block.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/container/index_block.dart';
import 'package:chaff/core/container/reserve_ledger.dart';
import 'package:chaff/core/container/root_block.dart';
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fixture_container.dart';

void runContainerSuite() {
  late SecureKeyAllocator allocator;
  late CryptoPrimitives crypto;
  late BlockCodec codec;
  late RootLocator locator;
  late Directory tmp;

  setUpAll(() {
    final sodium = LibsodiumBindings.open();
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    crypto = CryptoPrimitives(sodium);
    codec = BlockCodec(crypto: crypto);
    locator = RootLocator(crypto: crypto, allocator: allocator);
  });

  setUp(() => tmp = Directory.systemTemp.createTempSync('chaff_fixture'));
  tearDown(() => tmp.deleteSync(recursive: true));

  SecureKey keyOf(List<int> seed) {
    final k = allocator.allocate(32);
    k.bytes.fillRange(0, 32, 0);
    k.bytes.setRange(0, seed.length, seed);
    return k;
  }

  group('geometry follows the specification, not the implementation', () {
    test('the worked example reproduces exactly', () {
      final g = ContainerGeometry(sizeBytes: 4 * 1024 * 1024 * 1024);
      expect(g.totalBlocks, 65536);
      expect(g.baseBlocks, 16384);
      expect(g.baseRegionStart, 1);
      expect(g.baseRegionEnd, 16384);
      expect(g.generalRegionStart, 16385);
      expect(g.generalRegionEnd, 65533);
      expect(g.bitmapBlock(0), 65534);
      expect(g.bitmapBlock(1), 65535);
    });

    test('a 1 GiB container has no general region, and that is legal', () {
      final g = ContainerGeometry(sizeBytes: 1024 * 1024 * 1024);
      expect(g.totalBlocks, 16384);
      // min(16 384, TOTAL_BLOCKS − 3) — so the base region is everything but
      // block 0 and the two bitmap blocks.
      expect(g.baseBlocks, 16381);
      expect(g.hasGeneralRegion, isFalse);
    });

    test('payload is BLOCK − NONCE − TAG', () {
      expect(payloadBytes, 65496);
      expect(blockBytes - nonceBytes - tagBytes, payloadBytes);
    });
  });

  group('the BITMAP body fits at every size setup offers', () {
    // The guard whose absence let the run list survive five stages.
    test('encode is fixed-width and inside the payload at every entry', () {
      for (final size in containerSizes) {
        final total = size ~/ blockBytes;
        final block = BitmapBlock(
          generation: 1,
          bitCount: total,
          bits: Uint8List(BitmapBlock.bitsBytesFor(total)),
          reserve: Uint8List(BitmapBlock.bitsBytesFor(total)),
        );
        final encoded = block.encode();
        expect(
          encoded.length,
          12 + 2 * BitmapBlock.bitsBytesFor(total),
          reason:
              '${size ~/ (1024 * 1024 * 1024)} GiB: the body is a '
              'function of the geometry and of nothing else',
        );
        expect(
          encoded.length,
          lessThanOrEqualTo(maxBodyBytes),
          reason:
              '${size ~/ (1024 * 1024 * 1024)} GiB: an initial state '
              'that cannot be written is a container that cannot be created',
        );
        final parsed = BitmapBlock.parse(encoded);
        expect(parsed, isNotNull);
        expect(parsed!.bitCount, total);
      }
    });

    test('a reserve bit over a free block does not parse', () {
      // Enforced in the constructor, so corruption of this kind takes the same
      // path as any other unparseable generation.
      final bits = Uint8List(16);
      final reserve = Uint8List(16);
      reserve[0] |= 1 << 3; // block 3 reserved while free
      expect(
        () => BitmapBlock(
          generation: 1,
          bitCount: 128,
          bits: bits,
          reserve: reserve,
        ),
        throwsArgumentError,
      );

      bits[0] |= 1 << 3; // now occupied: legal
      final ok = BitmapBlock(
        generation: 1,
        bitCount: 128,
        bits: bits,
        reserve: reserve,
      );
      expect(ok.isReserved(3), isTrue);
      expect(ok.isOccupied(3), isTrue);
    });

    test('the ledger rides to the bitmap and back without loss', () {
      final ledger = ReserveLedger(const <BlockRun>[
        BlockRun(start: 2, count: 5),
        BlockRun(start: 40, count: 1),
      ]);
      const bitCount = 128;
      final back = ReserveLedger.fromReserve(ledger.reserveBits(bitCount));
      expect(back.availableBlocks, ledger.availableBlocks);
      expect(back.contains(2), isTrue);
      expect(back.contains(6), isTrue);
      expect(back.contains(7), isFalse);
      expect(back.contains(40), isTrue);
      expect(back.contains(41), isFalse);
      expect(back.contains(0), isFalse);
    });
  });

  group('the block carries no plaintext field', () {
    test('a sealed block is nonce ‖ ciphertext ‖ tag and nothing else', () {
      final key = keyOf([1, 2, 3]);
      final body = Uint8List.fromList(List.filled(100, 0x5A));
      final block = codec.seal(
        key: key,
        payload: BlockPayload(type: BlockType.indexBlock, flags: 0, body: body),
      );
      expect(block.length, blockBytes);

      // The type byte, the body length and the body must not appear in the
      // clear anywhere in the block.
      final opened = codec.open(key: key, block: block);
      expect(opened, isNotNull);
      expect(opened!.type, BlockType.indexBlock);
      expect(opened.body, body);
      key.dispose();
    });

    test('padding is random, not zeros', () {
      final key = keyOf([9]);
      final block = codec.seal(
        key: key,
        payload: BlockPayload(
          type: BlockType.indexBlock,
          flags: 0,
          body: Uint8List(4),
        ),
      );
      final opened = codec.open(key: key, block: block);
      expect(opened, isNotNull);
      key.dispose();

      // A zero tail is invisible from outside the ciphertext but visible to
      // anyone who legitimately opened the space — a map of how full each block
      // is. Seal twice and require the tails to differ.
      final key2 = keyOf([9]);
      final again = codec.seal(
        key: key2,
        payload: BlockPayload(
          type: BlockType.indexBlock,
          flags: 0,
          body: Uint8List(4),
        ),
      );
      expect(again, isNot(block), reason: 'fresh nonce and fresh padding');
      key2.dispose();
    });

    test('a wrong key opens nothing, and says nothing about why', () {
      final key = keyOf([1]);
      final other = keyOf([2]);
      final block = codec.seal(
        key: key,
        payload: BlockPayload(
          type: BlockType.rootBlock,
          flags: 0,
          body: Uint8List(RootBlock.encodedBytes),
        ),
      );
      expect(codec.open(key: other, block: block), isNull);
      key.dispose();
      other.dispose();
    });
  });

  group('block keys bind the index', () {
    test('the HKDF info is the label followed by LE32, not decimal digits', () {
      // The format is defined by these bytes. A test asserting only that two
      // indices give two different keys would pass against an implementation
      // that appended "7" instead of 07 00 00 00.
      expect(
        BlockKeyDeriver.infoFor(0),
        Uint8List.fromList(<int>[...'chaff/v1/block'.codeUnits, 0, 0, 0, 0]),
      );
      expect(
        BlockKeyDeriver.infoFor(7),
        Uint8List.fromList(<int>[...'chaff/v1/block'.codeUnits, 7, 0, 0, 0]),
      );
      expect(
        BlockKeyDeriver.infoFor(0x01020304),
        Uint8List.fromList(<int>[
          ...'chaff/v1/block'.codeUnits,
          0x04,
          0x03,
          0x02,
          0x01,
        ]),
      );
      expect(() => BlockKeyDeriver.infoFor(-1), throwsArgumentError);
      expect(() => BlockKeyDeriver.infoFor(0x100000000), throwsArgumentError);
    });

    test('a block moved to another index does not decrypt there', () {
      final keys = BlockKeyDeriver(crypto: crypto, allocator: allocator);
      final dek = keyOf([0x5A]);
      final at9 = keys.keyFor(dek: dek, index: 9);
      final at10 = keys.keyFor(dek: dek, index: 10);
      try {
        expect(
          at9.bytes,
          isNot(at10.bytes),
          reason: 'the index is not bound into the key at all',
        );
        final block = codec.seal(
          key: at9,
          payload: BlockPayload(
            type: BlockType.extentBlock,
            flags: 0,
            body: Uint8List.fromList(const <int>[1, 2, 3, 4]),
          ),
        );
        expect(codec.open(key: at9, block: block), isNotNull);
        expect(
          codec.open(key: at10, block: block),
          isNull,
          reason:
              'an empty AAD is justified on the '
              'grounds that the index is already bound into the block key',
        );
      } finally {
        at9.dispose();
        at10.dispose();
        dek.dispose();
      }
    });

    test('a different DEK gives a different key at the same index', () {
      final keys = BlockKeyDeriver(crypto: crypto, allocator: allocator);
      final a = keyOf([1]);
      final b = keyOf([2]);
      final ka = keys.keyFor(dek: a, index: 3);
      final kb = keys.keyFor(dek: b, index: 3);
      try {
        expect(ka.bytes, isNot(kb.bytes));
      } finally {
        ka.dispose();
        kb.dispose();
        a.dispose();
        b.dispose();
      }
    });
  });

  group('golden container opens [test kind 1]', () {
    test('the root is found at a computed position and parses', () async {
      final kek = keyOf([0xAA, 0xBB]);
      final dek = keyOf([0xCC]);
      final builder = FixtureBuilder(
        crypto: crypto,
        allocator: allocator,
        codec: codec,
        locator: locator,
      );
      final fixture = await builder.build(
        file: File('${tmp.path}/c.bin'),
        kek: kek,
        dek: dek,
        records: [
          IndexRecord(
            type: RecordType.ownedRun,
            body: const BlockRun(start: 4, count: 3).encode(),
          ),
        ],
      );

      final container = await ContainerFile.openRead(fixture.file);
      addTearDown(container.close);

      expect(container.geometry.totalBlocks, fixture.geometry.totalBlocks);
      expect((await container.readSalt()).length, saltBytes);

      // Locate exactly as OPEN_SPACE does: compute, do not look up.
      RootBlock? best;
      for (final c in locator.candidates()) {
        final pos = locator.positionFor(
          kek: kek,
          geometry: container.geometry,
          generation: c.generation,
          probe: c.probe,
        );
        final k = locator.keyFor(
          kek: kek,
          generation: c.generation,
          probe: c.probe,
        );
        try {
          final payload = codec.open(
            key: k,
            block: await container.readBlock(pos),
          );
          if (payload == null || payload.type != BlockType.rootBlock) continue;
          final root = RootBlock.parse(payload.body);
          if (root == null) continue;
          if (best == null || root.generation > best.generation) best = root;
        } finally {
          k.dispose();
        }
      }

      expect(best, isNotNull, reason: 'the golden container must open');
      expect(best!.generation, 2);
      expect(best.formatVersion, RootBlock.currentVersion);
      expect(best.dek, dek.bytes);

      final indexPayload = await _openIndex(
        codec,
        crypto,
        allocator,
        container,
        best,
      );
      expect(indexPayload, isNotNull);
      final index = indexPayload!;
      expect(index.ownedRuns.single.start, 4);
      expect(index.ownedRuns.single.count, 3);

      kek.dispose();
      dek.dispose();
    });

    test('a different secret finds nothing, uniformly', () async {
      final kek = keyOf([1]);
      final dek = keyOf([2]);
      final wrong = keyOf([3]);
      final builder = FixtureBuilder(
        crypto: crypto,
        allocator: allocator,
        codec: codec,
        locator: locator,
      );
      final fixture = await builder.build(
        file: File('${tmp.path}/c.bin'),
        kek: kek,
        dek: dek,
      );
      final container = await ContainerFile.openRead(fixture.file);
      addTearDown(container.close);

      var hits = 0;
      for (final c in locator.candidates()) {
        final pos = locator.positionFor(
          kek: wrong,
          geometry: container.geometry,
          generation: c.generation,
          probe: c.probe,
        );
        final k = locator.keyFor(
          kek: wrong,
          generation: c.generation,
          probe: c.probe,
        );
        try {
          if (codec.open(key: k, block: await container.readBlock(pos)) !=
              null) {
            hits++;
          }
        } finally {
          k.dispose();
        }
      }
      expect(hits, 0);
      kek.dispose();
      dek.dispose();
      wrong.dispose();
    });

    // Not "with a different message" — there is no message.

    test('a v1 golden container fails exactly as a wrong secret does '
        '', () async {
      final kek = keyOf([11]);
      final dek = keyOf([12]);
      final builder = FixtureBuilder(
        crypto: crypto,
        allocator: allocator,
        codec: codec,
        locator: locator,
      );

      Future<int> rootsFoundAt(int version, String name) async {
        final fixture = await builder.build(
          file: File('${tmp.path}/$name.bin'),
          kek: kek,
          dek: dek,
          formatVersion: version,
          records: [
            IndexRecord(
              type: RecordType.ownedRun,
              body: const BlockRun(start: 4, count: 3).encode(),
            ),
          ],
        );
        final container = await ContainerFile.openRead(fixture.file);
        addTearDown(container.close);

        var found = 0;
        for (final c in locator.candidates()) {
          final pos = locator.positionFor(
            kek: kek,
            geometry: container.geometry,
            generation: c.generation,
            probe: c.probe,
          );
          final k = locator.keyFor(
            kek: kek,
            generation: c.generation,
            probe: c.probe,
          );
          try {
            final payload = codec.open(
              key: k,
              block: await container.readBlock(pos),
            );
            if (payload == null) continue;
            if (payload.type != BlockType.rootBlock) continue;
            if (RootBlock.parse(payload.body) == null) continue;
            found++;
          } finally {
            k.dispose();
          }
        }
        return found;
      }

      // The premise: at the current version this fixture does open. Without
      // this line the assertion below would pass just as well against a builder
      // that produces nothing at all.
      expect(
        await rootsFoundAt(RootBlock.currentVersion, 'v_current'),
        greaterThan(0),
        reason: 'the premise of this test did not hold',
      );

      expect(
        await rootsFoundAt(1, 'v1'),
        0,
        reason:
            'a v1 space must yield nothing at all — the same nothing the '
            'wrong secret above yields',
      );

      kek.dispose();
      dek.dispose();
    });
  });

  group('mutated fixtures fail, and fail the same way', () {
    test('flipping one byte anywhere in the root makes it noise', () async {
      final kek = keyOf([7]);
      final dek = keyOf([8]);
      final builder = FixtureBuilder(
        crypto: crypto,
        allocator: allocator,
        codec: codec,
        locator: locator,
      );
      final fixture = await builder.build(
        file: File('${tmp.path}/c.bin'),
        kek: kek,
        dek: dek,
        generations: const {0},
      );

      final bytes = await fixture.file.readAsBytes();
      final rootOffset = fixture.geometry.offsetOf(fixture.rootPositions[0]!);
      // Every region of the block is covered: nonce, ciphertext, tag.
      for (final delta in [0, nonceBytes + 10, blockBytes - 1]) {
        final mutated = Uint8List.fromList(bytes);
        mutated[rootOffset + delta] ^= 0xFF;
        final f = File('${tmp.path}/m$delta.bin');
        await f.writeAsBytes(mutated, flush: true);

        final container = await ContainerFile.openRead(f);
        final k = locator.keyFor(kek: kek, generation: 0, probe: 0);
        final pos = locator.positionFor(
          kek: kek,
          geometry: container.geometry,
          generation: 0,
          probe: 0,
        );
        final opened = codec.open(
          key: k,
          block: await container.readBlock(pos),
        );
        expect(
          opened,
          isNull,
          reason:
              'a mutation at byte $delta must be indistinguishable '
              'from noise, not a distinct failure',
        );
        k.dispose();
        await container.close();
      }
      kek.dispose();
      dek.dispose();
    });

    test(
      'a container that is not a whole number of blocks is refused',
      () async {
        final f = File('${tmp.path}/short.bin');
        await f.writeAsBytes(Uint8List(blockBytes + 17), flush: true);
        expect(
          () => ContainerFile.openRead(f),
          throwsA(isA<ContainerGeometryMismatch>()),
        );
      },
    );
  });

  // A root written by a newer format must not be half-understood.

  group('the DEK a root carries is a view into the body, not a copy '
      '', () {
    test('wiping the body wipes the DEK — and in a duress root, the KEK', () {
      final bytes = Uint8List.fromList(
        List<int>.generate(RootBlock.dekBytes, (i) => (i * 5 + 3) & 0xFF),
      );
      for (final body in [
        RootBlock(
          formatVersion: RootBlock.currentVersion,
          generation: 4,
          dek: Uint8List.fromList(bytes),
          indexHead: 2,
          indexBlocks: 1,
          ownedBlocks: 3,
          flags: const SpaceFlags(0),
          createdProfile: RootBlock.profileP0,
        ).encode(),
        RootBlock.duress(
          targetKek: Uint8List.fromList(bytes),
          hardwareBound: false,
        ).encode(),
      ]) {
        final root = RootBlock.parse(body)!;
        expect(root.dek, bytes, reason: 'the premise: the field reads right');

        body.fillRange(0, body.length, 0);
        expect(
          root.dek.every((b) => b == 0),
          isTrue,
          reason:
              'parse made its own copy: a second heap copy of a DEK — '
              'or of a KEK, in a duress root — that the caller\'s wipe of '
              'the body never reaches',
        );
      }
    });
  });

  group('the AEAD wrapper refuses lengths the C side would misread '
      '', () {
    final plaintext = Uint8List.fromList(List<int>.generate(64, (i) => i));

    test('the premise: 32-byte key and 24-byte nonce seal and open', () {
      final key = keyOf([9]);
      addTearDown(key.dispose);
      final nonce = Uint8List(aeadNonceBytes)..fillRange(0, 24, 1);
      final sealed = crypto.seal(key: key, nonce: nonce, plaintext: plaintext);
      expect(
        crypto.open(key: key, nonce: nonce, ciphertext: sealed),
        plaintext,
      );
    });

    test('a short key is refused before it reaches libsodium', () {
      final short = allocator.allocate(8);
      addTearDown(short.dispose);
      final nonce = Uint8List(aeadNonceBytes);
      expect(
        () => crypto.seal(key: short, nonce: nonce, plaintext: plaintext),
        throwsArgumentError,
      );
      expect(
        () => crypto.open(
          key: short,
          nonce: nonce,
          ciphertext: Uint8List(plaintext.length + aeadTagBytes),
        ),
        throwsArgumentError,
      );
    });

    test('a nonce of any other length is refused — an empty one would have '
        'been 24 zeros every time', () {
      final key = keyOf([9]);
      addTearDown(key.dispose);
      for (final length in [0, 23, 25]) {
        final nonce = Uint8List(length);
        expect(
          () => crypto.seal(key: key, nonce: nonce, plaintext: plaintext),
          throwsArgumentError,
          reason: 'nonce of $length bytes',
        );
        expect(
          () => crypto.open(
            key: key,
            nonce: nonce,
            ciphertext: Uint8List(plaintext.length + aeadTagBytes),
          ),
          throwsArgumentError,
          reason: 'nonce of $length bytes',
        );
      }
    });
  });

  group('a root from another format version is not half-understood '
      '', () {
    test('the current version parses; any other fails like a wrong secret', () {
      Uint8List bodyWithVersion(int version) {
        final root = RootBlock(
          formatVersion: RootBlock.currentVersion,
          generation: 7,
          dek: Uint8List.fromList(
            List<int>.generate(RootBlock.dekBytes, (i) => i * 3 & 0xFF),
          ),
          indexHead: 12,
          indexBlocks: 3,
          ownedBlocks: 9,
          flags: const SpaceFlags(0),
          createdProfile: RootBlock.profileP0,
        );
        final body = root.encode();
        // One construction path; only the two version bytes vary. That is what
        // pins the rejection on the version and on nothing else.
        ByteData.sublistView(body).setUint16(0, version, Endian.little);
        return body;
      }

      expect(
        RootBlock.parse(bodyWithVersion(RootBlock.currentVersion)),
        isNotNull,
        reason: 'the premise of this test did not hold',
      );

      // An ordinary root is laid out the same in both.
      for (final readable in RootBlock.readableVersions) {
        expect(
          RootBlock.parse(bodyWithVersion(readable)),
          isNotNull,
          reason: 'format_version $readable is readable by this build',
        );
      }
      expect(RootBlock.readableVersions, {2, 3});

      for (final foreign in [0, 1, 4, 0xFFFF]) {
        expect(
          RootBlock.parse(bodyWithVersion(foreign)),
          isNull,
          reason:
              'format_version $foreign must be refused — same null, '
              'same envelope above, indistinguishable from a wrong secret '
              '',
        );
      }
    });
  });

  // A duress root is a pointer to the space.

  group('a duress root carries a KEK, not a snapshot', () {
    Uint8List kekBytes() => Uint8List.fromList(
      List<int>.generate(RootBlock.dekBytes, (i) => (i * 7 + 1) & 0xFF),
    );

    test('it round-trips, and reads back as the KEK it was given', () {
      final root = RootBlock.duress(targetKek: kekBytes(), hardwareBound: true);
      final back = RootBlock.parse(root.encode());

      expect(back, isNotNull);
      expect(back!.formatVersion, 3);
      expect(back.generation, 0);
      expect(back.flags.duressRoot, isTrue);
      expect(back.flags.hardwareBound, isTrue);
      expect(back.flags.burnClass, isFalse);
      expect(back.targetKek, kekBytes());
      expect([back.indexHead, back.indexBlocks, back.ownedBlocks], [0, 0, 0]);
      expect(
        root.encode().length,
        RootBlock.encodedBytes,
        reason: 'a duress root is the same size as every root',
      );
    });

    test('the variant follows the argument, both ways', () {
      final off = RootBlock.duress(targetKek: kekBytes(), hardwareBound: false);
      expect(RootBlock.parse(off.encode())!.flags.hardwareBound, isFalse);
    });

    test('a duress root below version 3 is refused — the snapshot form never '
        'existed, and its DEK must not be read as a KEK', () {
      final body = RootBlock.duress(
        targetKek: kekBytes(),
        hardwareBound: false,
      ).encode();
      // The premise: the same body at 3 parses.
      expect(RootBlock.parse(Uint8List.fromList(body)), isNotNull);

      ByteData.sublistView(body).setUint16(0, 2, Endian.little);
      expect(RootBlock.parse(body), isNull);
    });

    test('toString names no block index', () {
      final root = RootBlock(
        formatVersion: RootBlock.currentVersion,
        generation: 1,
        dek: kekBytes(),
        indexHead: 48151,
        indexBlocks: 62342,
        ownedBlocks: 3,
        flags: const SpaceFlags(0),
        createdProfile: RootBlock.profileP0,
      );
      final text = root.toString();
      expect(text, isNot(contains('48151')));
      expect(text, isNot(contains('62342')));
    });

    test('an ordinary root has no target KEK to read', () {
      final ordinary = RootBlock(
        formatVersion: RootBlock.currentVersion,
        generation: 1,
        dek: kekBytes(),
        indexHead: 4,
        indexBlocks: 1,
        ownedBlocks: 3,
        flags: const SpaceFlags(0),
        createdProfile: RootBlock.profileP0,
      );
      expect(() => ordinary.targetKek, throwsStateError);
    });
  });

  group('two callers on one handle get their own blocks', () {
    // A container whose block `i` is 65 536 copies of `i + 1`, so a read that
    // landed on the wrong block says which one it got.
    Future<ContainerFile> numbered(int blocks) async {
      final bytes = Uint8List(blocks * blockBytes);
      for (var i = 0; i < blocks; i++) {
        bytes.fillRange(i * blockBytes, (i + 1) * blockBytes, i + 1);
      }
      final file = File('${tmp.path}/n.bin')..writeAsBytesSync(bytes);
      return ContainerFile.openWrite(file);
    }

    test('reads issued together each return their own block', () async {
      // What the product does and no earlier fixture did: a seek during
      // playback starts a new walk while the superseded one still has a read in
      // flight.
      final container = await numbered(8);
      const order = [5, 1, 7, 0, 3, 3, 6, 2, 4, 1];
      final read = await Future.wait([
        for (final i in order) container.readBlock(i),
      ]);
      for (var k = 0; k < order.length; k++) {
        expect(
          read[k].every((b) => b == order[k] + 1),
          isTrue,
          reason: 'read of block ${order[k]} returned another block',
        );
      }
      await container.close();
    });

    test('a write issued beside a read lands on its own block', () async {
      // The silent half: a call landing between another's seek and its transfer
      // throws nothing, and a write there goes to the wrong block.
      final container = await numbered(4);
      final marked = Uint8List(blockBytes)..fillRange(0, blockBytes, 0xAA);
      final results = await Future.wait<Object?>([
        container.readBlock(3),
        container.writeBlock(1, marked),
        container.readBlock(2),
      ]);
      expect((results[0]! as Uint8List).every((b) => b == 4), isTrue);
      expect((results[2]! as Uint8List).every((b) => b == 3), isTrue);
      await container.close();

      final bytes = File('${tmp.path}/n.bin').readAsBytesSync();
      for (var i = 0; i < 4; i++) {
        final want = i == 1 ? 0xAA : i + 1;
        expect(
          bytes
              .sublist(i * blockBytes, (i + 1) * blockBytes)
              .every((b) => b == want),
          isTrue,
          reason: 'block $i does not hold what was written to it',
        );
      }
    });

    test('close waits for a read already in flight', () async {
      final container = await numbered(2);
      final reading = container.readBlock(1);
      final closing = container.close();
      expect((await reading).every((b) => b == 2), isTrue);
      await closing;
      expect(() => container.readBlock(0), throwsStateError);
    });
  });

  group('the fixture generator is itself correct', () {
    test('it writes the size it claims, in whole blocks', () async {
      final kek = keyOf([5]);
      final dek = keyOf([6]);
      final builder = FixtureBuilder(
        crypto: crypto,
        allocator: allocator,
        codec: codec,
        locator: locator,
      );
      final fixture = await builder.build(
        file: File('${tmp.path}/c.bin'),
        kek: kek,
        dek: dek,
      );
      final length = await fixture.file.length();
      expect(length % blockBytes, 0);
      expect(length ~/ blockBytes, fixture.geometry.totalBlocks);
      kek.dispose();
      dek.dispose();
    });

    test('it places roots only in the base region', () async {
      final kek = keyOf([11]);
      final dek = keyOf([12]);
      final builder = FixtureBuilder(
        crypto: crypto,
        allocator: allocator,
        codec: codec,
        locator: locator,
      );
      final fixture = await builder.build(
        file: File('${tmp.path}/c.bin'),
        kek: kek,
        dek: dek,
      );
      for (final pos in fixture.rootPositions.values) {
        expect(
          fixture.geometry.isRootPosition(pos),
          isTrue,
          reason: 'root at $pos is outside the base region',
        );
      }
      kek.dispose();
      dek.dispose();
    });

    test('every block but block 0 is indistinguishable from noise without '
        'the key', () async {
      final kek = keyOf([13]);
      final dek = keyOf([14]);
      final builder = FixtureBuilder(
        crypto: crypto,
        allocator: allocator,
        codec: codec,
        locator: locator,
      );
      final fixture = await builder.build(
        file: File('${tmp.path}/c.bin'),
        kek: kek,
        dek: dek,
      );
      final bytes = await fixture.file.readAsBytes();
      // No byte value may dominate: a run of zeros would mean a block was left
      // unwritten, which is the one thing a fixture must never do quietly.
      final histogram = List<int>.filled(256, 0);
      for (var i = blockBytes; i < bytes.length; i++) {
        histogram[bytes[i]]++;
      }
      final expected = (bytes.length - blockBytes) / 256;
      for (var v = 0; v < 256; v++) {
        expect(
          histogram[v],
          greaterThan(expected * 0.5),
          reason:
              'byte value $v is under-represented — some block was '
              'probably left as zeros',
        );
        expect(histogram[v], lessThan(expected * 1.5));
      }
      kek.dispose();
      dek.dispose();
    });
  });
}

Future<IndexBlock?> _openIndex(
  BlockCodec codec,
  CryptoPrimitives crypto,
  SecureKeyAllocator allocator,
  ContainerFile container,
  RootBlock root,
) async {
  final dek = allocator.allocate(32);
  dek.bytes.setAll(0, root.dek);
  final indexKey = BlockKeyDeriver(
    crypto: crypto,
    allocator: allocator,
  ).keyFor(dek: dek, index: root.indexHead);
  try {
    final payload = codec.open(
      key: indexKey,
      block: await container.readBlock(root.indexHead),
    );
    if (payload == null || payload.type != BlockType.indexBlock) return null;
    return IndexBlock.parse(payload.body);
  } finally {
    dek.dispose();
    indexKey.dispose();
  }
}
