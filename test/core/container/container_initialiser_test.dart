/// Test (iii) is the negative control for "the fill loop completed".
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:chaff/core/container/bitmap_block.dart';
import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/block_key.dart';
import 'package:chaff/core/container/container_initialiser.dart';
import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/container/copy_on_write.dart';
import 'package:chaff/core/container/geometry.dart';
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
import 'package:chaff/core/session/write_budget.dart';
import 'package:chaff/core/space/create_space.dart';
import 'package:chaff/core/space/index_chain.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:chaff/core/space/open_space.dart';
import 'package:chaff/core/space/space_workspace.dart';
import 'package:flutter_test/flutter_test.dart';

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

/// Truncating to a non-block length is the cheapest way to make `openWrite`
/// throw.
class _UnopenableAfterRename implements FileTimes {
  @override
  bool reset(String path, {DateTime? to}) {
    File(path).writeAsBytesSync(Uint8List(7));
    return true;
  }
}

/// Records the key material handed to every `noiseBlock` call.
class _KeySpyCodec implements BlockCodec {
  _KeySpyCodec(this._inner);

  final BlockCodec _inner;
  final List<Uint8List> seen = <Uint8List>[];

  @override
  Uint8List noiseBlock({required SecureKey ephemeralKey}) {
    seen.add(Uint8List.fromList(ephemeralKey.bytes));
    return _inner.noiseBlock(ephemeralKey: ephemeralKey);
  }

  @override
  Uint8List randomBytes(int length) => _inner.randomBytes(length);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} on _KeySpyCodec');
}

void main() {
  late LibsodiumBindings sodium;
  late CryptoPrimitives crypto;
  late SecureKeyAllocator allocator;
  late BlockCodec codec;
  late OccupancyStore store;
  late Directory tmp;

  setUpAll(() {
    sodium = LibsodiumBindings.open();
    crypto = CryptoPrimitives(sodium);
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    codec = BlockCodec(crypto: crypto);
    store = OccupancyStore(codec: codec);
  });

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('chaff_initialiser');
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
    allocator.disposeAll();
  });

  File targetOf([String name = 'container']) => File('${tmp.path}/$name');

  /// Raises the requested size on this host into whole blocks.
  int sizeOf(int blocks) => blocks * blockBytes;

  ContainerInitialiser init({void Function(int)? onProgress}) =>
      ContainerInitialiser(
        codec: codec,
        allocator: allocator,
        store: store,
        fileTimes: FileTimes(),
      );

  group('INITIALISE_CONTAINER produces the container the format '
      'describes', () {
    test('(i) the file exists at EXACTLY the requested length', () async {
      const blocks = 16;
      final opened = await init().initialise(
        target: targetOf(),
        sizeBytes: sizeOf(blocks),
        occupancyKey: () =>
            _StubKeystore(allocator).occupancyKey(crypto: crypto),
      );
      expect(opened, isNotNull);
      addTearDown(opened!.close);
      expect(targetOf().lengthSync(), sizeOf(blocks));
    });

    test('(ii) generation 1 on disk; ⌊0.85·TOTAL⌋ occupied inside '
        '{1…TOTAL−3}; reserve begins as the same set', () async {
      const blocks = 32;
      final opened = await init().initialise(
        target: targetOf(),
        sizeBytes: sizeOf(blocks),
        occupancyKey: () =>
            _StubKeystore(allocator).occupancyKey(crypto: crypto),
        subsetRandom: Random(11),
      );
      addTearDown(opened!.close);

      final key = await _StubKeystore(allocator).occupancyKey(crypto: crypto);
      final occ = await store.load(container: opened, occupancyKey: key);
      key.dispose();

      expect(occ, isNotNull, reason: 'the bitmap must decrypt under it');
      final bitmap = occ!.bitmap;
      expect(
        bitmap.generation,
        1,
        reason: 'setup builds BitmapBlock(generation: 0) and save lands g1',
      );
      expect(bitmap.occupiedCount, (blocks * occupancyTarget).floor());
      for (var b = 0; b < blocks; b++) {
        final chosen = bitmap.isOccupied(b);
        if (b == 0 || b >= blocks - 2) {
          expect(chosen, isFalse, reason: 'block $b is not allocatable');
        }
        // Reserve mirrors occupied exactly at birth.
        expect(bitmap.isReserved(b), chosen, reason: 'bit $b');
      }
      expect(occ.ledger.availableBlocks, bitmap.occupiedCount);
    });

    test(
      '(iii) NO all-zero block anywhere — control for the fill loop',
      () async {
        const blocks = 16;
        final opened = await init().initialise(
          target: targetOf(),
          sizeBytes: sizeOf(blocks),
          occupancyKey: () =>
              _StubKeystore(allocator).occupancyKey(crypto: crypto),
        );
        addTearDown(opened!.close);

        var zeroBlocks = 0;
        for (var b = 0; b < blocks; b++) {
          final raw = await opened.readBlock(b);
          if (raw.every((byte) => byte == 0)) zeroBlocks++;
        }
        expect(
          zeroBlocks,
          0,
          reason:
              '$zeroBlocks block(s) are entirely zero — the fill loop '
              'skipped them or wrote plaintext padding, and block 0 above all '
              'must be filled (it carries the Argon2id salt)',
        );
      },
    );

    test('(iv) reset_mtime ran', () async {
      final opened = await init().initialise(
        target: targetOf(),
        sizeBytes: sizeOf(24),
        occupancyKey: () =>
            _StubKeystore(allocator).occupancyKey(crypto: crypto),
      );
      addTearDown(opened!.close);

      final modified = targetOf().lastModifiedSync();
      expect(
        modified.difference(FileTimes.epoch).inSeconds.abs(),
        lessThanOrEqualTo(2),
        reason: 'mtime $modified is not the epoch the format claims',
      );
    });

    test('(v) the salt (block 0, first 16 bytes) is not all-zero', () async {
      final opened = await init().initialise(
        target: targetOf(),
        sizeBytes: sizeOf(24),
        occupancyKey: () =>
            _StubKeystore(allocator).occupancyKey(crypto: crypto),
      );
      addTearDown(opened!.close);
      final salt = await opened.readSalt();
      expect(salt.any((byte) => byte != 0), isTrue);
    });

    test('(vi) REFUSES when the final file already exists', () async {
      // Thirty-two blocks ON PURPOSE: an eight-block ask dies inside the bitmap
      // arithmetic before any refusal logic matters, and this test would then
      // stay green for the WRONG reason.
      final victim = targetOf();
      victim.writeAsBytesSync(List<int>.filled(128, 0xAB));
      final before = victim.readAsBytesSync();

      final opened = await init().initialise(
        target: victim,
        sizeBytes: sizeOf(32),
        occupancyKey: () =>
            _StubKeystore(allocator).occupancyKey(crypto: crypto),
      );
      expect(opened, isNull);
      expect(
        victim.readAsBytesSync(),
        before,
        reason: 'a refusal may not touch the file it refused to take over',
      );
    });

    test('a failure AFTER the rename leaves no container and no permanent '
        'refusal', () async {
      final target = targetOf();
      final failing = ContainerInitialiser(
        codec: codec,
        allocator: allocator,
        store: store,
        fileTimes: _UnopenableAfterRename(),
      );
      final result = await failing.initialise(
        target: target,
        sizeBytes: sizeOf(32),
        occupancyKey: () =>
            _StubKeystore(allocator).occupancyKey(crypto: crypto),
      );

      expect(result, isNull, reason: 'one failure, one null');
      expect(
        target.existsSync(),
        isFalse,
        reason:
            'a failed initialisation must not leave the name that means '
            'the container exists',
      );
      expect(File('${target.path}.part').existsSync(), isFalse);

      // The consequence that made it permanent: a retry must now succeed.
      final retry = await init().initialise(
        target: target,
        sizeBytes: sizeOf(32),
        occupancyKey: () =>
            _StubKeystore(allocator).occupancyKey(crypto: crypto),
      );
      expect(retry, isNotNull, reason: 'setup must be repairable by retrying');
      await retry!.close();
    });

    test('a post-rename failure is returned as null, never thrown '
        '', () async {
      // The method documented to return "Null for any failure" threw
      // `ContainerGeometryMismatch` straight at its caller.
      final target = targetOf('thrower');
      final failing = ContainerInitialiser(
        codec: codec,
        allocator: allocator,
        store: store,
        fileTimes: _UnopenableAfterRename(),
      );
      await expectLater(
        failing.initialise(
          target: target,
          sizeBytes: sizeOf(32),
          occupancyKey: () =>
              _StubKeystore(allocator).occupancyKey(crypto: crypto),
        ),
        completion(isNull),
      );
    });

    test('every block gets FRESH key material, though the allocation is '
        'reused', () async {
      // The optimisation: one `sodium_malloc` for the whole fill instead of one
      // per block.
      final spy = _KeySpyCodec(codec);
      final opened =
          await ContainerInitialiser(
            codec: spy,
            allocator: allocator,
            store: store,
            fileTimes: FileTimes(),
          ).initialise(
            target: targetOf(),
            sizeBytes: sizeOf(32),
            occupancyKey: () =>
                _StubKeystore(allocator).occupancyKey(crypto: crypto),
          );
      addTearDown(opened!.close);

      expect(spy.seen, hasLength(32), reason: 'one call per block');
      final distinct = spy.seen.map(base64Encode).toSet();
      expect(
        distinct,
        hasLength(spy.seen.length),
        reason:
            'two blocks were sealed under the same ephemeral key — the '
            'allocation may be reused, the key material may not be',
      );
      expect(
        spy.seen.every((k) => k.any((b) => b != 0)),
        isTrue,
        reason: 'an all-zero key is what an unseeded reused buffer looks like',
      );
    });

    test('the fill holds exactly ONE live allocation, start to finish '
        '', () async {
      // Previously true only in sequence — allocate, free, allocate — which a
      // peak counter could not distinguish from a leak that happened to stay
      // under the ceiling. Now it is one allocation for the whole fill, and the
      // peak is the assertion.
      allocator.disposeAll();
      final before = allocator.highWaterMark;
      final opened = await init().initialise(
        target: targetOf('peak'),
        sizeBytes: sizeOf(48),
        occupancyKey: () =>
            _StubKeystore(allocator).occupancyKey(crypto: crypto),
      );
      addTearDown(opened!.close);
      expect(
        allocator.highWaterMark - before,
        lessThanOrEqualTo(1),
        reason:
            'a 48-block fill must never hold two locked allocations at once; '
            'the ephemeral key is disposed before occupancy_key is fetched',
      );
      expect(allocator.liveCount, 0, reason: 'and nothing outlives the fill');
    });

    test('a geometry no bitmap can fit is refused, not half-built', () async {
      // ⌊0.85·8⌋ = 6 occupied demanded of the five allocatable slots {1…5}.
      final opened = await init().initialise(
        target: targetOf(),
        sizeBytes: sizeOf(8),
        occupancyKey: () =>
            _StubKeystore(allocator).occupancyKey(crypto: crypto),
      );
      expect(opened, isNull);
      expect(targetOf().existsSync(), isFalse);
      expect(File('${targetOf().path}.part').existsSync(), isFalse);
    });

    test('(vii) an interruption mid-fill leaves nothing claiming to be a '
        'container, and a re-run succeeds', () async {
      // Viable bitmap geometry: see the tiny-container refusal above.
      const blocks = 32;
      var killed = false;
      final opened =
          await ContainerInitialiser(
            codec: codec,
            allocator: allocator,
            store: store,
            fileTimes: FileTimes(),
          ).initialise(
            target: targetOf(),
            sizeBytes: sizeOf(blocks),
            occupancyKey: () =>
                _StubKeystore(allocator).occupancyKey(crypto: crypto),
            subsetRandom: Random(3),
            onFillProgress: (done) {
              if (!killed && done == 5) {
                killed = true;
                throw StateError('the power went off');
              }
            },
          );
      expect(killed, isTrue, reason: 'the premise: the fill was interrupted');
      expect(opened, isNull);
      expect(
        targetOf().existsSync(),
        isFalse,
        reason: 'no half-container sits at the name that means "ready"',
      );
      expect(
        File('${targetOf().path}.part').existsSync(),
        isFalse,
        reason:
            'the scratch died with the failed attempt — the failure path '
            'cleans up rather than leaving ballast beside every refusal',
      );

      // Retry lands clean: the initialiser never saw the first attempt.
      final retried = await init().initialise(
        target: targetOf(),
        sizeBytes: sizeOf(blocks),
        occupancyKey: () =>
            _StubKeystore(allocator).occupancyKey(crypto: crypto),
        subsetRandom: Random(3),
      );
      expect(retried, isNotNull);
      addTearDown(retried!.close);
      expect(targetOf().lengthSync(), sizeOf(blocks));
    });

    test('(viii) THE JOIN: a space is created, committed and reopened '
        'over a freshly set up container', () async {
      final opened = await init().initialise(
        target: targetOf(),
        sizeBytes: sizeOf(64),
        occupancyKey: () =>
            _StubKeystore(allocator).occupancyKey(crypto: crypto),
        subsetRandom: Random(11),
      );
      addTearDown(opened!.close);

      final keystore = _StubKeystore(allocator);
      final locator = RootLocator(crypto: crypto, allocator: allocator);
      final writer = CopyOnWriteWriter(codec: codec, locator: locator);
      final blockKeys = BlockKeyDeriver(crypto: crypto, allocator: allocator);

      Future<SecureKey> occKey() => keystore.occupancyKey(crypto: crypto);

      SecureKey secretOf(String text) {
        final bytes = utf8.encode(text);
        final key = allocator.allocate(bytes.length);
        key.bytes.setAll(0, bytes);
        return key;
      }

      final creator = SpaceCreator(
        opener: SpaceOpener(
          crypto: crypto,
          allocator: allocator,
          kekDeriver: KekDeriver(
            crypto: crypto,
            allocator: allocator,
            keystore: keystore,
          ),
          locator: locator,
          codec: codec,
          burnClassKeys: () async {},
          budget: Duration.zero,
          sleep: (_) async {},
        ),
        crypto: crypto,
        allocator: allocator,
        kekDeriver: KekDeriver(
          crypto: crypto,
          allocator: allocator,
          keystore: keystore,
        ),
        locator: locator,
        writer: writer,
        codec: codec,
        chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
        occupancy: store,
        spaceAllocator: SpaceAllocator(
          policy: RandomisedGrantPolicy(minimumBlocks: 10, maximumBlocks: 20),
        ),
        fileTimes: FileTimes(),
        budget: Duration.zero,
        sleep: (_) async {},
      );

      OpenedSpace? space;
      final secret = secretOf('налаштування → створення → відкриття');
      try {
        space = await creator.create(
          container: opened,
          secret: secret,
          occupancyKey: await occKey(),
        );
        expect(space, isNotNull, reason: 'CREATE_SPACE accepts the container');
      } finally {
        secret.dispose();
      }
      addTearDown(space!.dispose);

      final ws = await SpaceWorkspaceOpener(
        reader: IndexChainReader(codec: codec, blockKeys: blockKeys),
        chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
        occupancy: store,
        writer: writer,
        locator: locator,
        codec: codec,
        blockKeys: blockKeys,
        allocator: allocator,
        spaceAllocator: SpaceAllocator(
          policy: RandomisedGrantPolicy(minimumBlocks: 10, maximumBlocks: 20),
        ),
        fileTimes: FileTimes(),
        budget: WriteBudget(base: 8),
      ).open(container: opened, space: space, occupancyKey: occKey);
      expect(ws, isNotNull);

      final recordId = ws!.newRecordId();
      expect(
        ws.upsertNote(
          id: recordId,
          text: 'написано поверх контейнера',
          now: DateTime.fromMillisecondsSinceEpoch(1000),
        ),
        isTrue,
      );
      expect(await ws.commit(), isNotNull);
      space.dispose();

      final secretAgain = secretOf('налаштування → створення → відкриття');
      OpenedSpace? again;
      try {
        again = await SpaceOpener(
          crypto: crypto,
          allocator: allocator,
          kekDeriver: KekDeriver(
            crypto: crypto,
            allocator: allocator,
            keystore: keystore,
          ),
          locator: locator,
          codec: codec,
          burnClassKeys: () async {},
          budget: Duration.zero,
          sleep: (_) async {},
        ).open(container: opened, secret: secretAgain);
      } finally {
        secretAgain.dispose();
      }
      expect(again, isNotNull, reason: 'the reopened space authenticates');
      addTearDown(again!.dispose);

      final reread = await SpaceWorkspaceOpener(
        reader: IndexChainReader(codec: codec, blockKeys: blockKeys),
        chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
        occupancy: store,
        writer: writer,
        locator: locator,
        codec: codec,
        blockKeys: blockKeys,
        allocator: allocator,
        spaceAllocator: SpaceAllocator(
          policy: RandomisedGrantPolicy(minimumBlocks: 10, maximumBlocks: 20),
        ),
        fileTimes: FileTimes(),
        budget: WriteBudget(base: 8),
      ).open(container: opened, space: again, occupancyKey: occKey);
      final notes = reread!.contentRecords.whereType<NoteRecord>().toList();
      expect(notes, hasLength(1));
      expect(notes.single.text, 'написано поверх контейнера');
    });
  });
}
