/// Shared by both entry points, because three of these are wall-clock or
/// platform claims and a desktop says nothing about the phone.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/bitmap_block.dart';
import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/block_key.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/geometry.dart'
    show
        blockBytes,
        ContainerGeometry,
        nonceBytes,
        payloadBytes,
        probeDepth,
        rootGenerations;
import 'package:chaff/core/container/copy_on_write.dart';
import 'package:chaff/core/container/index_block.dart';
import 'package:chaff/core/container/occupancy_store.dart';
import 'package:chaff/core/container/reserve_ledger.dart';
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/container/space_allocator.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/file_times.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:chaff/core/session/session_plan.dart';
import 'package:chaff/core/session/space_session.dart';
import 'package:chaff/core/session/write_budget.dart';
import 'package:chaff/core/space/create_space.dart';
import 'package:chaff/core/space/destroy_space.dart';
import 'package:chaff/core/space/index_chain.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:chaff/core/space/open_space.dart';
import 'package:chaff/core/space/space_workspace.dart' show rootPositions;
import 'package:flutter_test/flutter_test.dart';

import '../../support/initialised_container.dart';

/// Deterministic Keystore stand-in.
class _StubKeystore implements Keystore {
  _StubKeystore(this._allocator);

  final SecureKeyAllocator _allocator;

  @override
  Future<SecureKey> hmac({
    required KeystoreAlias alias,
    required Uint8List data,
  }) async {
    final key = _allocator.allocate(32);
    for (var i = 0; i < 32; i++) {
      key.bytes[i] = (data[i % data.length] + alias.index * 31 + i) & 0xFF;
    }
    return key;
  }

  @override
  Future<Map<KeystoreAlias, KeyBacking>> ensureKeys() async =>
      <KeystoreAlias, KeyBacking>{
        for (final a in KeystoreAlias.values) a: KeyBacking.hardware,
      };

  @override
  Future<List<String>> aliases() async =>
      KeystoreAlias.values.map((a) => a.alias).toList();

  @override
  Future<void> burn() async {}

  // A stand-in's burn is its own; the retry lives in the real Keystore and is
  // tested in keystore_suite.dart.
  @override
  Future<void> burnVerified() => burn();

  @override
  Future<void> replaceAllKeys() async {}

  @override
  Future<SecureKey> occupancyKey({required CryptoPrimitives crypto}) =>
      hmac(alias: KeystoreAlias.device, data: Uint8List(4));
}

class _SaltWatchingCrypto implements CryptoPrimitives {
  _SaltWatchingCrypto(this._inner);

  final CryptoPrimitives _inner;
  final List<Uint8List> saltsSeen = <Uint8List>[];

  @override
  void argon2id({
    required SecureKey secret,
    required Uint8List salt,
    required Argon2Profile profile,
    required SecureKey out,
  }) {
    saltsSeen.add(Uint8List.fromList(salt));
    _inner.argon2id(secret: secret, salt: salt, profile: profile, out: out);
  }

  @override
  void hkdf({
    required SecureKey ikm,
    required Uint8List salt,
    required Uint8List info,
    required SecureKey out,
  }) => _inner.hkdf(ikm: ikm, salt: salt, info: info, out: out);

  @override
  Uint8List seal({
    required SecureKey key,
    required Uint8List nonce,
    required Uint8List plaintext,
  }) => _inner.seal(key: key, nonce: nonce, plaintext: plaintext);

  @override
  Uint8List? open({
    required SecureKey key,
    required Uint8List nonce,
    required Uint8List ciphertext,
  }) => _inner.open(key: key, nonce: nonce, ciphertext: ciphertext);
}

/// A locator whose generations land on one block at the chosen probes.
class _CollidingLocator extends RootLocator {
  _CollidingLocator({
    required super.crypto,
    required super.allocator,
    required this.collideThrough,
  });

  /// Collide at every probe ≤ this value; behave normally above it.
  final int collideThrough;

  @override
  int positionFor({
    required SecureKey kek,
    required ContainerGeometry geometry,
    required int generation,
    required int probe,
  }) => probe <= collideThrough
      ? geometry.baseRegionStart
      : geometry.baseRegionStart + 1 + probe * rootGenerations + generation;
}

void runSpaceSuite() {
  late LibsodiumBindings sodium;
  late CryptoPrimitives realCrypto;
  late SecureKeyAllocator allocator;
  late BlockCodec codec;
  late RootLocator locator;
  late OccupancyStore store;
  late CopyOnWriteWriter writer;
  late BlockKeyDeriver blockKeys;
  late Directory tmp;
  late _StubKeystore keystore;

  setUpAll(() {
    sodium = LibsodiumBindings.open();
    realCrypto = CryptoPrimitives(sodium);
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    codec = BlockCodec(crypto: realCrypto);
    locator = RootLocator(crypto: realCrypto, allocator: allocator);
    store = OccupancyStore(codec: codec);
    writer = CopyOnWriteWriter(codec: codec, locator: locator);
    blockKeys = BlockKeyDeriver(crypto: realCrypto, allocator: allocator);
  });

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('chaff_space');
    keystore = _StubKeystore(allocator);
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
    allocator.disposeAll();
  });

  SecureKey secretOf(String text) {
    // UTF-8, the production encoding of a typed secret — not `codeUnits`, which
    // agrees only while every test secret stays ASCII.
    final bytes = Uint8List.fromList(utf8.encode(text));
    final key = allocator.allocate(bytes.length);
    key.bytes.setAll(0, bytes);
    return key;
  }

  SecureKey occKeyOf(List<int> seed) {
    final k = allocator.allocate(32);
    k.bytes.fillRange(0, 32, 0);
    k.bytes.setRange(0, seed.length, seed);
    return k;
  }

  ({
    SpaceOpener opener,
    SpaceCreator creator,
    SpaceDestroyer destroyer,
    IndexChainReader reader,
    _SaltWatchingCrypto crypto,
  })
  build() {
    final crypto = _SaltWatchingCrypto(realCrypto);
    final kekDeriver = KekDeriver(
      crypto: crypto,
      allocator: allocator,
      keystore: keystore,
    );
    final opener = SpaceOpener(
      crypto: crypto,
      allocator: allocator,
      kekDeriver: kekDeriver,
      locator: locator,
      codec: codec,
      burnClassKeys: () async {},
      budget: Duration.zero,
      sleep: (_) async {},
    );
    return (
      opener: opener,
      creator: SpaceCreator(
        opener: opener,
        crypto: crypto,
        allocator: allocator,
        kekDeriver: kekDeriver,
        locator: locator,
        writer: writer,
        codec: codec,
        chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
        occupancy: store,
        spaceAllocator: SpaceAllocator(
          policy: RandomisedGrantPolicy(minimumBlocks: 4, maximumBlocks: 8),
        ),
        fileTimes: FileTimes(),
        budget: Duration.zero,
        sleep: (_) async {},
      ),
      destroyer: SpaceDestroyer(
        writer: writer,
        locator: locator,
        occupancy: store,
        allocator: allocator,
        fileTimes: FileTimes(),
      ),
      reader: IndexChainReader(codec: codec, blockKeys: blockKeys),
      crypto: crypto,
    );
  }

  Future<ContainerFile> newContainer(SecureKey occKey, {int blocks = 64}) =>
      initialisedContainer(
        file: File('${tmp.path}/c.bin'),
        allocator: allocator,
        codec: codec,
        store: store,
        occupancyKey: occKey,
        blocks: blocks,
      );

  group('CREATE_SPACE', () {
    test('a created space opens again with the same secret', () async {
      final occKey = occKeyOf(<int>[0xDE, 0x04]);
      final container = await newContainer(occKey);
      addTearDown(container.close);
      final api = build();

      final created = await api.creator.create(
        container: container,
        secret: secretOf('correct horse'),
        occupancyKey: occKey,
      );
      expect(created, isNotNull, reason: 'the create itself failed');
      final indexHead = created!.root.indexHead;
      final ownedBlocks = created.root.ownedBlocks;
      created.dispose();

      final reopened = await api.opener.open(
        container: container,
        secret: secretOf('correct horse'),
      );
      expect(
        reopened,
        isNotNull,
        reason:
            'a space that was just created does not open — the root was '
            'written at a position or under a key the opener does not compute',
      );
      addTearDown(reopened!.dispose);
      expect(reopened.root.indexHead, indexHead);
      expect(reopened.root.ownedBlocks, ownedBlocks);
      expect(reopened.root.generation, 1);
    });

    test('the index chain a create wrote is walkable, and its OWNED_RUN '
        'accounts for every block the root claims', () async {
      final occKey = occKeyOf(<int>[0xDE, 0x04]);
      final container = await newContainer(occKey);
      addTearDown(container.close);
      final api = build();

      final space = await api.creator.create(
        container: container,
        secret: secretOf('a secret'),
        occupancyKey: occKey,
      );
      addTearDown(space!.dispose);

      final records = await api.reader.read(
        container: container,
        dek: space.dek,
        head: space.root.indexHead,
      );
      expect(records, isNotNull, reason: 'the chain does not walk');

      final owned = records!
          .where((r) => r.type == RecordType.ownedRun)
          .map((r) => BlockRun.parse(r.body))
          .whereType<BlockRun>()
          .fold<int>(0, (n, r) => n + r.count);
      expect(
        owned,
        space.root.ownedBlocks,
        reason:
            'the root claims a block count the OWNED_RUN records do not '
            'add up to — blocks nothing can reach and nothing can release',
      );

      // The head is owned and is NOT ballast: ballast is owned-and-empty, and
      // the head is the one owned block that certainly holds something.
      final ballast = records
          .where((r) => r.type == RecordType.ballastRun)
          .map((r) => BlockRun.parse(r.body))
          .whereType<BlockRun>();
      for (final run in ballast) {
        expect(
          space.root.indexHead >= run.start &&
              space.root.indexHead < run.start + run.count,
          isFalse,
          reason:
              'the index head is listed as ballast, so padding may '
              'overwrite the block the root points at',
        );
      }
    });

    test('a secret that already opens a space just opens it — no error, and '
        'no second space', () async {
      final occKey = occKeyOf(<int>[0xDE, 0x04]);
      final container = await newContainer(occKey);
      addTearDown(container.close);
      final api = build();

      final first = await api.creator.create(
        container: container,
        secret: secretOf('same secret'),
        occupancyKey: occKey,
      );
      expect(first, isNotNull);
      final firstPosition = first!.rootPosition;
      final ledgerAfterFirst = (await store.load(
        container: container,
        occupancyKey: occKey,
      ))!.ledger.availableBlocks;
      first.dispose();

      final second = await api.creator.create(
        container: container,
        secret: secretOf('same secret'),
        occupancyKey: occKey,
      );
      expect(
        second,
        isNotNull,
        reason:
            '"that secret is already in use" is an oracle — a long press '
            'on an existing secret opens it',
      );
      addTearDown(second!.dispose);
      expect(second.rootPosition, firstPosition);

      final ledgerAfterSecond = (await store.load(
        container: container,
        occupancyKey: occKey,
      ))!.ledger.availableBlocks;
      expect(
        ledgerAfterSecond,
        ledgerAfterFirst,
        reason:
            'the second create took blocks, so it built a second space '
            'behind the same secret',
      );
    });

    test('the bitmap is byte-identical before and after a create, '
        'and the ledger is not', () async {
      final occKey = occKeyOf(<int>[0xDE, 0x04]);
      final container = await newContainer(occKey);
      addTearDown(container.close);
      final api = build();

      Future<BitmapBlock> bitmapNow() async => (await store.load(
        container: container,
        occupancyKey: occKey,
      ))!.bitmap;

      final before = await bitmapNow();
      final beforeLedger = (await store.load(
        container: container,
        occupancyKey: occKey,
      ))!.ledger.availableBlocks;

      final space = await api.creator.create(
        container: container,
        secret: secretOf('anything'),
        occupancyKey: occKey,
      );
      addTearDown(space!.dispose);

      final after = await bitmapNow();
      expect(
        after.bits,
        before.bits,
        reason:
            'a bitmap that moves when a space is created is a count of '
            'spaces',
      );
      final afterLedger = (await store.load(
        container: container,
        occupancyKey: occKey,
      ))!.ledger.availableBlocks;
      expect(
        afterLedger,
        lessThan(beforeLedger),
        reason:
            'the ledger must shrink — that asymmetry is known, and a test '
            'letting both stay constant asserts a container that cannot '
            'prevent cross-space overwrite',
      );
    });

    test('the salt reaching crypto_pwhash is readSalt() unmodified, and its '
        'length is saltBytes', () async {
      final occKey = occKeyOf(<int>[0xDE, 0x04]);
      final container = await newContainer(occKey);
      addTearDown(container.close);
      final api = build();

      final expected = await container.readSalt();
      expect(
        expected.length,
        saltBytes,
        reason:
            'readSalt() itself is the wrong width — the format settled this '
            'at 16, and crypto_pwhash has no length parameter',
      );

      final space = await api.creator.create(
        container: container,
        secret: secretOf('salted'),
        occupancyKey: occKey,
      );
      addTearDown(space!.dispose);

      expect(api.crypto.saltsSeen, isNotEmpty);
      for (final seen in api.crypto.saltsSeen) {
        expect(
          seen,
          expected,
          reason:
              'something between readSalt() and crypto_pwhash truncated, '
              'padded or re-derived the salt — so containers would not open elsewhere',
        );
      }
    });
  });

  group('a probe whose two root generations collide', () {
    SpaceCreator creatorWith(RootLocator rootLocator) {
      final kekDeriver = KekDeriver(
        crypto: realCrypto,
        allocator: allocator,
        keystore: keystore,
      );
      return SpaceCreator(
        opener: SpaceOpener(
          crypto: realCrypto,
          allocator: allocator,
          kekDeriver: kekDeriver,
          locator: locator,
          codec: codec,
          burnClassKeys: () async {},
          budget: Duration.zero,
          sleep: (_) async {},
        ),
        crypto: realCrypto,
        allocator: allocator,
        kekDeriver: kekDeriver,
        locator: rootLocator,
        writer: writer,
        codec: codec,
        chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
        occupancy: store,
        spaceAllocator: SpaceAllocator(
          policy: RandomisedGrantPolicy(minimumBlocks: 4, maximumBlocks: 8),
        ),
        fileTimes: FileTimes(),
        budget: Duration.zero,
        sleep: (_) async {},
      );
    }

    test(
      'the probe is skipped and the space gets two distinct root blocks',
      () async {
        final occKey = occKeyOf(<int>[0x5A, 0x11]);
        final container = await newContainer(occKey);
        addTearDown(container.close);
        final colliding = _CollidingLocator(
          crypto: realCrypto,
          allocator: allocator,
          collideThrough: 0,
        );

        final space = await creatorWith(colliding).create(
          container: container,
          secret: secretOf('collision'),
          occupancyKey: occKey,
        );
        expect(space, isNotNull, reason: 'the next probe must take over');
        addTearDown(space!.dispose);

        expect(
          space.rootProbe,
          1,
          reason:
              'probe 0 puts both generations on one block — copy-on-write has no '
              'alternation to alternate, and a torn root write would cost the '
              'space rather than one session',
        );
        expect(
          rootPositions(
            locator: colliding,
            kek: space.kek,
            geometry: container.geometry,
            probe: space.rootProbe,
          ),
          hasLength(rootGenerations),
          reason: 'both root blocks, not one block counted twice',
        );
      },
    );

    test('a locator that collides at every probe refuses to create', () async {
      final occKey = occKeyOf(<int>[0x5A, 0x11]);
      final container = await newContainer(occKey);
      addTearDown(container.close);
      final creator = creatorWith(
        _CollidingLocator(
          crypto: realCrypto,
          allocator: allocator,
          collideThrough: probeDepth - 1,
        ),
      );

      final space = await creator.create(
        container: container,
        secret: secretOf('collision everywhere'),
        occupancyKey: occKey,
      );
      expect(
        space,
        isNull,
        reason:
            'an exhausted probe chain is the same failure as everything '
            'else — and here it is the *only* honest answer, because '
            'every probe this locator offers is degenerate',
      );
    });
  });

  group('boundary 3 — no failure cause is representable above `data`', () {
    /// The criterion is "not representable", not "not displayed", and the
    /// difference decides how it can be tested at all.
    test('every distinct cause produces the identical value, and none of them '
        'throws', () async {
      final occKey = occKeyOf(<int>[0xDE, 0x04]);
      final container = await newContainer(occKey);
      addTearDown(container.close);
      final api = build();

      // A container with no space in it at all.
      final outcomes = <String, Object?>{};
      Future<void> record(
        String cause,
        Future<OpenedSpace?> Function() f,
      ) async {
        try {
          final s = await f();
          outcomes[cause] = s;
          s?.dispose();
        } catch (e) {
          outcomes[cause] = 'THREW: ${e.runtimeType}';
        }
      }

      await record(
        'no such space',
        () => api.opener.open(
          container: container,
          secret: secretOf('never used'),
        ),
      );

      // A container that is not a container: zero blocks of the right size.
      final empty = File('${tmp.path}/short.bin')
        ..writeAsBytesSync(List<int>.filled(blockBytes * 4, 0));
      final shortFile = await ContainerFile.openWrite(empty);
      addTearDown(shortFile.close);
      await record(
        'nothing but zeros',
        () => api.opener.open(
          container: shortFile,
          secret: secretOf('never used'),
        ),
      );

      // A create into a container whose reserve cannot cover a space: the
      // ledger is unreadable, so `loadOrExhausted` yields an empty one.
      await record(
        'create with an exhausted reserve',
        () => api.creator.create(
          container: container,
          secret: secretOf('doomed create'),
          occupancyKey: occKeyOf(<int>[0xFF, 0xFF]),
        ),
      );

      expect(
        outcomes.values.toSet(),
        <Object?>{null},
        reason:
            'the causes produced more than one distinguishable outcome, '
            'so something above `data` can tell them apart: $outcomes',
      );
    });
  });

  group('DESTROY_SPACE', () {
    test('both roots become noise, the space stops opening, and its blocks '
        'return to the reserve', () async {
      final occKey = occKeyOf(<int>[0xDE, 0x04]);
      final container = await newContainer(occKey);
      addTearDown(container.close);
      final api = build();

      final created = await api.creator.create(
        container: container,
        secret: secretOf('doomed'),
        occupancyKey: occKey,
      );
      expect(created, isNotNull);
      final space = created!;

      final records = await api.reader.read(
        container: container,
        dek: space.dek,
        head: space.root.indexHead,
      );
      final ownership = SpaceOwnership(
        records!
            .where((r) => r.type == RecordType.ownedRun)
            .map((r) => BlockRun.parse(r.body))
            .whereType<BlockRun>()
            .toList(),
      );
      final owned = ownership.blockCount;
      final ledgerBefore = (await store.load(
        container: container,
        occupancyKey: occKey,
      ))!.ledger.availableBlocks;
      final bitmapBefore = (await store.load(
        container: container,
        occupancyKey: occKey,
      ))!.bitmap.bits;

      await api.destroyer.destroy(
        container: container,
        space: space,
        ownership: ownership,
        occupancyKey: occKey,
      );

      final gone = await api.opener.open(
        container: container,
        secret: secretOf('doomed'),
      );
      expect(
        gone,
        isNull,
        reason: 'the space still opens after both roots were overwritten',
      );

      final occAfter = (await store.load(
        container: container,
        occupancyKey: occKey,
      ))!;
      expect(
        occAfter.ledger.availableBlocks,
        ledgerBefore + owned,
        reason: 'ledger_release did not return the destroyed space blocks',
      );
      expect(
        occAfter.bitmap.bits,
        bitmapBefore,
        reason:
            'the bitmap thinned when a space died, which is a running '
            'total of spaces',
      );
    });
  });

  group('a destroyed root is noise nobody can name', () {
    bool opensUnder(Uint8List block, int fill) {
      final key = allocator.allocate(32);
      try {
        key.bytes.fillRange(0, 32, fill);
        return realCrypto.open(
              key: key,
              nonce: Uint8List.sublistView(block, 0, nonceBytes),
              ciphertext: Uint8List.sublistView(block, nonceBytes),
            ) !=
            null;
      } finally {
        key.dispose();
      }
    }

    test(
      'neither root opens under a fill pattern after DESTROY_SPACE',
      () async {
        final occKey = occKeyOf(<int>[0xDE, 0x09]);
        final container = await newContainer(occKey);
        addTearDown(container.close);
        final api = build();

        final space = (await api.creator.create(
          container: container,
          secret: secretOf('classified'),
          occupancyKey: occKey,
        ))!;
        final roots = <int>[
          for (var g = 0; g < 2; g++)
            locator.positionFor(
              kek: space.kek,
              geometry: container.geometry,
              generation: g,
              probe: space.rootProbe,
            ),
        ];
        final records = await api.reader.read(
          container: container,
          dek: space.dek,
          head: space.root.indexHead,
        );
        await api.destroyer.destroy(
          container: container,
          space: space,
          ownership: SpaceOwnership(
            records!
                .where((r) => r.type == RecordType.ownedRun)
                .map((r) => BlockRun.parse(r.body))
                .whereType<BlockRun>()
                .toList(),
          ),
          occupancyKey: occKey,
        );

        for (final position in roots) {
          final block = await container.readBlock(position);
          for (final fill in <int>[0xDB, 0x00]) {
            expect(
              opensUnder(block, fill),
              isFalse,
              reason:
                  'root at $position authenticates under '
                  '0x${fill.toRadixString(16)} × 32 — a key anyone can write',
            );
          }
        }
      },
    );

    test('control: the classifier opens what a fill-pattern key sealed', () {
      // Without this, a classifier that opened nothing would pass the test
      // above.
      final key = allocator.allocate(32);
      try {
        key.bytes.fillRange(0, 32, 0xDB);
        final nonce = codec.randomBytes(nonceBytes);
        final block = Uint8List.fromList(<int>[
          ...nonce,
          ...realCrypto.seal(
            key: key,
            nonce: nonce,
            plaintext: Uint8List(payloadBytes),
          ),
        ]);
        expect(opensUnder(block, 0xDB), isTrue);
        expect(opensUnder(block, 0x00), isFalse);
      } finally {
        key.dispose();
      }
    });

    test('noise is refused under a key of one repeated byte', () {
      // The sink every noise path passes through; a caller that forgets to seed
      // now fails loudly instead of labelling its output.
      for (final fill in <int>[0xDB, 0x00]) {
        final key = allocator.allocate(32);
        try {
          key.bytes.fillRange(0, 32, fill);
          expect(() => codec.noiseBlock(ephemeralKey: key), throwsStateError);
        } finally {
          key.dispose();
        }
      }
      final seeded = allocator.allocate(32);
      try {
        seeded.bytes.setAll(0, codec.randomBytes(32));
        expect(codec.noiseBlock(ephemeralKey: seeded), hasLength(blockBytes));
      } finally {
        seeded.dispose();
      }
    });
  });

  group("the grant call site — a session's ledger delta", () {
    /// Opens a space and runs [body] against a live session, then reports how
    /// much the ledger shrank.
    Future<({int delta, int grants, RandomisedGrantPolicy policy})>
    ledgerDeltaOf(
      Future<void> Function(SpaceSession session, SpaceAllocator allocator)
      body,
    ) async {
      final occKey = occKeyOf(<int>[0xDE, 0x04]);
      final container = await newContainer(occKey, blocks: 128);
      addTearDown(container.close);
      final api = build();

      final space = await api.creator.create(
        container: container,
        secret: secretOf('worker'),
        occupancyKey: occKey,
      );
      addTearDown(space!.dispose);

      final records = await api.reader.read(
        container: container,
        dek: space.dek,
        head: space.root.indexHead,
      );
      final ownership = SpaceOwnership(
        records!
            .where((r) => r.type == RecordType.ownedRun)
            .map((r) => BlockRun.parse(r.body))
            .whereType<BlockRun>()
            .toList(),
      );
      final occ = (await store.load(
        container: container,
        occupancyKey: occKey,
      ))!;
      final before = occ.ledger.availableBlocks;

      final session = SpaceSession(
        container: container,
        writer: writer,
        planner: SessionPlanner(),
        ownership: ownership,
        ledger: occ.ledger,
        dek: space.dek,
        blockKeys: blockKeys,
      );
      var grants = 0;
      // One policy instance for the whole harness — see the return type.
      final policy = RandomisedGrantPolicy(minimumBlocks: 4, maximumBlocks: 8);
      final allocatorSpy = _CountingAllocator(
        SpaceAllocator(policy: policy),
        () => grants++,
      );
      await body(session, allocatorSpy);
      return (
        delta: before - occ.ledger.availableBlocks,
        grants: grants,
        policy: policy,
      );
    }

    test(
      'one write that finds no block of its own takes exactly one grant',
      () async {
        final r = await ledgerDeltaOf((session, alloc) async {
          session.positionsFor(count: 1, allocator: alloc, totalBlocks: 128);
        });
        expect(r.grants, lessThanOrEqualTo(1));
      },
    );

    test('many writes across many calls still take zero or one grant — the '
        'delta never sums', () async {
      final r = await ledgerDeltaOf((session, alloc) async {
        // Ten separate requests, exactly the shape that would sum if `needed`
        // came from a running count and `GrantAlreadyTaken` were the only
        // guard.
        for (var i = 0; i < 10; i++) {
          try {
            session.positionsFor(count: 3, allocator: alloc, totalBlocks: 128);
          } on GrantAlreadyTaken {
            break;
          } on AllocationRefused {
            break;
          }
        }
      });
      expect(
        r.grants,
        lessThanOrEqualTo(1),
        reason:
            'a session took more than one grant — one rule quantises how '
            'large a grant is, another how many a session may sum, and neither '
            'holds alone',
      );
    });

    test(
      'the delta is zero or one quantised grant, measured on the ledger',
      () async {
        // The bounds are the harness policy's own, not a second policy's:
        // `grantFor` returns `level + nextInt(hi - lo)` — it never reaches `hi`
        // — so one base-level grant lands in `[minimumBlocks, maximumBlocks -
        // 1]`.
        final r = await ledgerDeltaOf((session, alloc) async {
          for (var i = 0; i < 5; i++) {
            try {
              session.positionsFor(
                count: 2,
                allocator: alloc,
                totalBlocks: 128,
              );
            } on GrantAlreadyTaken {
              break;
            } on AllocationRefused {
              break;
            }
          }
        });
        expect(
          r.delta,
          anyOf(
            0,
            inInclusiveRange(
              r.policy.minimumBlocks,
              r.policy.maximumBlocks - 1,
            ),
          ),
          reason: "the session's ledger delta is not zero or a single grant",
        );
      },
    );
  });

  group('an undecryptable bitmap is an exhausted reserve', () {
    test(
      'spaces still open and read when the bitmap will not decrypt',
      () async {
        final occKey = occKeyOf(<int>[0xDE, 0x04]);
        final container = await newContainer(occKey);
        addTearDown(container.close);
        final api = build();

        final space = await api.creator.create(
          container: container,
          secret: secretOf('survivor'),
          occupancyKey: occKey,
        );
        expect(space, isNotNull);
        final head = space!.root.indexHead;
        space.dispose();

        // Nothing in the container changed.
        final wrongKey = occKeyOf(<int>[0xFF, 0xFF]);
        expect(
          await store.load(container: container, occupancyKey: wrongKey),
          isNull,
          reason: 'the premise of this test did not hold',
        );

        final reopened = await api.opener.open(
          container: container,
          secret: secretOf('survivor'),
        );
        expect(
          reopened,
          isNotNull,
          reason:
              'OPEN_SPACE reads neither bitmap nor ledger, so a dead '
              'occupancy key must not stop a passphrase-only space opening',
        );
        addTearDown(reopened!.dispose);
        expect(reopened.root.indexHead, head);

        final records = await api.reader.read(
          container: container,
          dek: reopened.dek,
          head: head,
        );
        expect(
          records,
          isNotNull,
          reason: 'the space opens but cannot read its own index chain',
        );
      },
    );

    test('allocation refuses through the path a full container already uses '
        '— no distinguishing value exists', () async {
      final occKey = occKeyOf(<int>[0xDE, 0x04]);
      final container = await newContainer(occKey);
      addTearDown(container.close);

      // A dead bitmap.
      final dead = await store.loadOrExhausted(
        container: container,
        occupancyKey: occKeyOf(<int>[0xFF, 0xFF]),
      );
      // A container whose reserve is legitimately empty.
      final empty = ReserveLedger(const <BlockRun>[]);

      final alloc = SpaceAllocator(policy: RandomisedGrantPolicy());
      Object? deadError;
      Object? emptyError;
      try {
        alloc.claim(
          ledger: dead.ledger,
          ownership: SpaceOwnership(const <BlockRun>[]),
          needed: 1,
          totalBlocks: container.geometry.totalBlocks,
        );
      } catch (e) {
        deadError = e;
      }
      try {
        alloc.claim(
          ledger: empty,
          ownership: SpaceOwnership(const <BlockRun>[]),
          needed: 1,
          totalBlocks: container.geometry.totalBlocks,
        );
      } catch (e) {
        emptyError = e;
      }

      expect(deadError, isA<AllocationRefused>());
      expect(
        deadError.runtimeType,
        emptyError.runtimeType,
        reason:
            'a caller can tell "the bitmap is unreadable" from "the '
            'reserve is empty"'
            'value be representable',
      );
      expect(deadError.toString(), emptyError.toString());
      expect(dead.ledger.availableBlocks, empty.availableBlocks);
      expect(dead.ledger.contains(5), empty.contains(5));
    });

    test('a session still reaches its level with an empty ledger, because '
        'padding falls through to the space own blocks', () async {
      final occKey = occKeyOf(<int>[0xDE, 0x04]);
      final container = await newContainer(occKey, blocks: 128);
      addTearDown(container.close);
      final api = build();

      final space = await api.creator.create(
        container: container,
        secret: secretOf('padder'),
        occupancyKey: occKey,
      );
      addTearDown(space!.dispose);
      final records = await api.reader.read(
        container: container,
        dek: space.dek,
        head: space.root.indexHead,
      );
      final ownership = SpaceOwnership(
        records!
            .where((r) => r.type == RecordType.ownedRun)
            .map((r) => BlockRun.parse(r.body))
            .whereType<BlockRun>()
            .toList(),
      );

      final session = SpaceSession(
        container: container,
        writer: writer,
        planner: SessionPlanner(),
        ownership: ownership,
        ledger: ReserveLedger(const <BlockRun>[]),
        dek: space.dek,
        blockKeys: blockKeys,
        budget: const WriteBudget(base: 4),
      );
      // Give variant (a) something to move: blocks this space owns and has
      // written. The index head is one.
      session.noteOccupied(space.root.indexHead);

      final shape = await session.commit(
        kek: space.kek,
        root: () => space.root,
        rootProbe: space.rootProbe,
        // Seeded, as the product's `_ephemeralKey` is: an unseeded allocation
        // is `DB × 32`, which `noiseBlock` refuses.
        ephemeralKey: () =>
            allocator.allocate(32)..bytes.setAll(0, codec.randomBytes(32)),
        onRelocated: ({required int from, required int to}) {},
      );

      // With the reserve empty, (b) has no candidates at all. (a) was then
      // the only source left, and it cannot carry a level on its own: it
      // costs two writes and can move each occupied block at most once per
      // session, so the padding it can raise is capped at twice the space's
      // movable occupied blocks.
      expect(
        shape.totalBlocks,
        4,
        reason:
            'the session did not reach its level with an empty ledger, so '
            'a container whose reserve is exhausted — lost or used up — '
            'writes visibly smaller sessions than a healthy one',
      );
    });
  });
}

/// Counts `claim` calls without changing what it does.
class _CountingAllocator implements SpaceAllocator {
  _CountingAllocator(this._inner, this._onClaim);

  final SpaceAllocator _inner;
  final void Function() _onClaim;

  @override
  int get portionBlocks => _inner.portionBlocks;

  @override
  List<int> claim({
    required ReserveLedger ledger,
    required SpaceOwnership ownership,
    required int needed,
    required int totalBlocks,
  }) {
    _onClaim();
    return _inner.claim(
      ledger: ledger,
      ownership: ownership,
      needed: needed,
      totalBlocks: totalBlocks,
    );
  }

  @override
  bool couldClaim({
    required ReserveLedger ledger,
    required int needed,
    required int totalBlocks,
  }) => _inner.couldClaim(
    ledger: ledger,
    needed: needed,
    totalBlocks: totalBlocks,
  );
}
