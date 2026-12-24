/// The suite has one body and two entry points, like every other, because two
/// copies would drift and the drift would be invisible until a container failed
/// to open.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/block.dart'
    show maxBodyBytes, BlockPayload, BlockType;
import 'package:chaff/core/container/bitmap_block.dart';
import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/block_key.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/container/copy_on_write.dart';
import 'package:chaff/core/container/geometry.dart';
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
import 'package:chaff/core/session/write_budget.dart';
import 'package:chaff/core/space/create_space.dart';
import 'package:chaff/core/space/duress_secret.dart';
import 'package:chaff/core/space/index_chain.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:chaff/core/space/open_space.dart';
import 'package:chaff/core/space/space_workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:chaff/core/platform/adts.dart';

import '../../support/initialised_container.dart';
import '../../support/recording_codec.dart';
import '../../support/root_preflight.dart';
import '../platform/adts_suite.dart' show adtsFrame;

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

/// A container that stops writing part-way through, once.
class _FailsMidPlan implements ContainerFile {
  _FailsMidPlan(this._inner, {required this.failAfterWrites});

  final ContainerFile _inner;
  final int failAfterWrites;
  int writes = 0;

  @override
  ContainerGeometry get geometry => _inner.geometry;

  @override
  String get path => _inner.path;

  @override
  int get blocksRead => _inner.blocksRead;

  @override
  Future<Uint8List> readBlock(int index) => _inner.readBlock(index);

  @override
  Future<Uint8List> readSalt() => _inner.readSalt();

  @override
  Future<void> writeBlock(int index, Uint8List bytes) async {
    if (writes >= failAfterWrites) {
      throw const FileSystemException('the power went off');
    }
    writes++;
    await _inner.writeBlock(index, bytes);
  }

  @override
  Future<void> flush() => _inner.flush();

  @override
  Future<void> close() => _inner.close();
}

/// A planner that always draws variant (a) first —'s instrument.
class _OwnOccupiedFirst extends SessionPlanner {
  _OwnOccupiedFirst({super.random});

  @override
  PaddingSource chooseOne() => PaddingSource.ownOccupied;
}

/// Records every position a commit writes, and may throw right after one.
class _RecordingWrites implements ContainerFile {
  _RecordingWrites(
    this._inner, {
    required Set<int> forbidden,
    bool failOnTouch = false,
  }) : _forbidden = forbidden,
       _failOnTouch = failOnTouch;

  final ContainerFile _inner;
  final Set<int> _forbidden;
  final bool _failOnTouch;

  final List<int> written = <int>[];
  final Set<int> touchedForbidden = <int>{};

  @override
  ContainerGeometry get geometry => _inner.geometry;

  @override
  String get path => _inner.path;

  @override
  int get blocksRead => _inner.blocksRead;

  @override
  Future<Uint8List> readBlock(int index) => _inner.readBlock(index);

  @override
  Future<Uint8List> readSalt() => _inner.readSalt();

  @override
  Future<void> writeBlock(int index, Uint8List bytes) async {
    await _inner.writeBlock(index, bytes);
    written.add(index);
    if (_forbidden.contains(index)) {
      touchedForbidden.add(index);
      if (_failOnTouch) {
        throw const FileSystemException('the power went off on the extent');
      }
    }
  }

  @override
  Future<void> flush() => _inner.flush();

  @override
  Future<void> close() => _inner.close();
}

/// A writer whose first seal throws — everything after it is unreachable.
class _SealThrowsWriter extends CopyOnWriteWriter {
  const _SealThrowsWriter({required super.codec, required super.locator});

  @override
  PendingWrite prepare({
    required SecureKey key,
    required BlockPayload payload,
    required int position,
    required SpaceOwnership ownership,
    required ReserveLedger ledger,
  }) => throw StateError('sealing is broken in this fixture');
}

/// A writer whose seal of extent payloads throws.
class _ExtentSealBreaker extends CopyOnWriteWriter {
  _ExtentSealBreaker({required super.codec, required super.locator});

  bool breakExtents = false;

  @override
  PendingWrite prepare({
    required SecureKey key,
    required BlockPayload payload,
    required int position,
    required SpaceOwnership ownership,
    required ReserveLedger ledger,
  }) {
    if (breakExtents && payload.type == BlockType.extentBlock) {
      throw StateError('this fixture cannot place extent blocks');
    }
    return super.prepare(
      key: key,
      payload: payload,
      position: position,
      ownership: ownership,
      ledger: ledger,
    );
  }
}

/// Blocks whose bytes differ between two images of the same container.
Set<int> changedBlocksOf(Uint8List before, Uint8List after) {
  final geometry = ContainerGeometry(sizeBytes: before.length);
  final changed = <int>{};
  for (var i = 0; i < geometry.totalBlocks; i++) {
    final start = geometry.offsetOf(i);
    for (var b = 0; b < blockBytes; b++) {
      if (before[start + b] != after[start + b]) {
        changed.add(i);
        break;
      }
    }
  }
  return changed;
}

/// [timeout] reaches every test here, and it has to arrive this way. On a
/// device the tests are registered through `flutter_test`'s own declarer, which
/// never reads the entry file's `@Timeout`, so every `test()` is cut at the 30
/// s default whatever the annotation says.
void runWorkspaceSuite({Timeout? timeout}) {
  late LibsodiumBindings sodium;
  late CryptoPrimitives crypto;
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
    crypto = CryptoPrimitives(sodium);
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    codec = BlockCodec(crypto: crypto);
    locator = RootLocator(crypto: crypto, allocator: allocator);
    store = OccupancyStore(codec: codec);
    writer = CopyOnWriteWriter(codec: codec, locator: locator);
    blockKeys = BlockKeyDeriver(crypto: crypto, allocator: allocator);
  });

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('chaff_workspace');
    keystore = _StubKeystore(allocator);
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
    allocator.disposeAll();
  });

  SecureKey secretOf(String text) {
    final bytes = Uint8List.fromList(utf8.encode(text));
    final key = allocator.allocate(bytes.length);
    key.bytes.setAll(0, bytes);
    return key;
  }

  Future<SecureKey> occupancyKey() => keystore.occupancyKey(crypto: crypto);

  KekDeriver kekDeriver() =>
      KekDeriver(crypto: crypto, allocator: allocator, keystore: keystore);

  SpaceOpener openerOf({Future<void> Function()? onBurn}) => SpaceOpener(
    crypto: crypto,
    allocator: allocator,
    kekDeriver: kekDeriver(),
    locator: locator,
    codec: codec,
    burnClassKeys: onBurn ?? () async {},
    budget: Duration.zero,
    sleep: (_) async {},
  );

  SpaceCreator creatorOf(SpaceOpener opener) => SpaceCreator(
    opener: opener,
    crypto: crypto,
    allocator: allocator,
    kekDeriver: kekDeriver(),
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

  SpaceWorkspaceOpener workspacesOf({
    int base = 8,
    int? plannerSeed,
    int? grantSeed,
    int grantMin = 10,
    int grantMax = 20,
    CopyOnWriteWriter? sealWriter,
    SessionPlanner Function()? planner,
    BlockCodec? codecOverride,
  }) => SpaceWorkspaceOpener(
    reader: IndexChainReader(codec: codec, blockKeys: blockKeys),
    chain: IndexChainWriter(writer: sealWriter ?? writer, blockKeys: blockKeys),
    occupancy: store,
    writer: sealWriter ?? writer,
    locator: locator,
    codec: codecOverride ?? codec,
    blockKeys: blockKeys,
    allocator: allocator,
    spaceAllocator: SpaceAllocator(
      // Seeded only where two runs are compared.
      policy: RandomisedGrantPolicy(
        minimumBlocks: grantMin,
        maximumBlocks: grantMax,
        random: grantSeed == null ? null : Random(grantSeed),
      ),
    ),
    fileTimes: FileTimes(),
    budget: WriteBudget(base: base),
    planner:
        planner ??
        (plannerSeed == null
            ? null
            : () => SessionPlanner(random: Random(plannerSeed))),
  );

  Future<ContainerFile> newContainer({int blocks = 64}) async {
    final key = await occupancyKey();
    try {
      return await initialisedContainer(
        file: File('${tmp.path}/c.bin'),
        allocator: allocator,
        codec: codec,
        store: store,
        occupancyKey: key,
        blocks: blocks,
      );
    } finally {
      key.dispose();
    }
  }

  /// A secret [container] can create a space under — a free pair of root slots
  /// on one probe and the creation's two blocks behind it, asked of the ledger
  /// before the creator runs.
  Future<String> creatableSecret(ContainerFile container, String base) async {
    final key = await occupancyKey();
    try {
      final ledger = (await store.load(
        container: container,
        occupancyKey: key,
      ))!.ledger;
      final check = RootPreflight(
        crypto: crypto,
        allocator: allocator,
        kekDeriver: kekDeriver(),
        locator: locator,
      );
      return await RootPreflight.choose(
        base,
        (secret) async => RootPreflight.createPossible(
          await check.chains(container: container, secret: secret),
          free: ledger.contains,
          available: ledger.availableBlocks,
        ),
      );
    } finally {
      key.dispose();
    }
  }

  /// Creates a space and returns it open.
  Future<OpenedSpace> createSpace(
    ContainerFile container,
    String secret,
  ) async {
    final opener = openerOf();
    final key = secretOf(secret);
    final occ = await occupancyKey();
    try {
      final space = await creatorOf(
        opener,
      ).create(container: container, secret: key, occupancyKey: occ);
      expect(space, isNotNull, reason: 'the space must be creatable');
      return space!;
    } finally {
      key.dispose();
      occ.dispose();
    }
  }

  Future<OpenedSpace> reopen(ContainerFile container, String secret) async {
    final key = secretOf(secret);
    try {
      final space = await openerOf().open(container: container, secret: key);
      expect(space, isNotNull, reason: 'the space must reopen');
      return space!;
    } finally {
      key.dispose();
    }
  }

  Future<SpaceWorkspace> workspaceFor(
    ContainerFile container,
    OpenedSpace space, {
    int base = 8,
    int? plannerSeed,
    int? grantSeed,
    int grantMin = 10,
    int grantMax = 20,
    SessionPlanner Function()? planner,
  }) async {
    final ws = await workspacesOf(
      base: base,
      plannerSeed: plannerSeed,
      grantSeed: grantSeed,
      grantMin: grantMin,
      grantMax: grantMax,
      planner: planner,
    ).open(container: container, space: space, occupancyKey: occupancyKey);
    expect(ws, isNotNull, reason: 'the workspace must open');
    return ws!;
  }

  group('the NOTE record encodes exactly what the format says', () {
    test(timeout: timeout, 'a note survives encode → parse unchanged', () {
      final note = NoteRecord(
        id: Uint8List.fromList(List<int>.generate(16, (i) => i * 7 & 0xFF)),
        created: 1755000000000,
        modified: 1755000123456,
        text: 'Позиція 4, дві машини, 14:20\nдругий рядок',
      );

      final back = NoteRecord.parse(note.encode());

      expect(back, isNotNull);
      expect(back!.text, note.text);
      expect(back.created, note.created);
      expect(back.modified, note.modified);
      expect(back.id, note.id);
    });

    test(
      timeout: timeout,
      'the fields sit at the offsets the specification names',
      () {
        // `id 16B, created u64, modified u64, text_len u32, text UTF-8, name`,
        // little-endian throughout. Asserted on the bytes rather than through
        // `parse`, which would only prove the encoder agrees with itself.
        const text = 'ок';
        const name = 'блокпост';
        final note = NoteRecord(
          id: Uint8List(16)..fillRange(0, 16, 0xAB),
          created: 0x0102030405060708,
          modified: 0x1112131415161718,
          text: text,
          name: name,
        );
        final bytes = note.encode();
        final view = ByteData.sublistView(bytes);
        final textBytes = utf8.encode(text);
        final nameBytes = utf8.encode(name);

        expect(bytes.sublist(0, 16), everyElement(0xAB));
        expect(view.getUint64(16, Endian.little), 0x0102030405060708);
        expect(view.getUint64(24, Endian.little), 0x1112131415161718);
        expect(view.getUint32(32, Endian.little), textBytes.length);
        expect(bytes.sublist(36, 36 + textBytes.length), textBytes);

        // `name_len u16` then the bytes, immediately after the text.
        final nameAt = 36 + textBytes.length;
        expect(view.getUint16(nameAt, Endian.little), nameBytes.length);
        expect(bytes.sublist(nameAt + 2), nameBytes);
        // Nothing follows the name: the body ends where the name ends.
        expect(bytes.length, nameAt + 2 + nameBytes.length);
      },
    );

    test(
      timeout: timeout,
      'text_len counts UTF-8 bytes and not runes — with the control that '
      'would pass if it counted runes',
      () {
        // Ukrainian is the primary locale, so this is not an edge case: every
        // Cyrillic letter is two bytes. A `text_len` in runes would parse cleanly
        // on ASCII fixtures and truncate in the field.
        const text = 'Позиція';
        final note = NoteRecord(
          id: Uint8List(16),
          created: 1,
          modified: 2,
          text: text,
        );

        expect(utf8.encode(text).length, isNot(text.runes.length));
        expect(
          ByteData.sublistView(note.encode()).getUint32(32, Endian.little),
          utf8.encode(text).length,
        );

        // The negative control. Hand-build the same record with a rune-count
        // length and assert the parser does not return the text — if this ever
        // passes, the length field means something else.
        final wrong = Uint8List.fromList(note.encode());
        ByteData.sublistView(
          wrong,
        ).setUint32(32, text.runes.length, Endian.little);
        expect(NoteRecord.parse(wrong)?.text, isNot(text));
      },
    );
  });

  // 1b. The `name` field, on all three bodies

  group('a record may carry a name', () {
    final id = Uint8List.fromList(List<int>.generate(16, (i) => i * 5 & 0xFF));
    const extents = <Extent>[
      Extent(start: 30, blocks: 2),
      Extent(start: 40, blocks: 1),
    ];

    NoteRecord note(String name) => NoteRecord(
      id: id,
      created: 1755000000000,
      modified: 1755000123456,
      text: 'Позиція 4, дві машини',
      name: name,
    );
    AudioRecord audio(String name) => AudioRecord(
      id: id,
      created: 1755000000000,
      durationMs: 9800,
      byteLength: 123456,
      codecConfig: Uint8List.fromList(const [0x12, 0x08]),
      extents: extents,
      name: name,
    );
    PhotoRecord photo(String name) => PhotoRecord(
      id: id,
      created: 1755000000000,
      width: 4080,
      height: 3072,
      byteLength: 654321,
      extents: extents,
      name: name,
    );

    // Exactly 64 bytes of Ukrainian: 32 two-byte letters. Computed rather than
    // counted by eye, and asserted — a fixture that was 63 or 65 would test the
    // wrong side of the boundary and look identical in the diff.
    final at64 =
        'абвгдежзийклмнопрстуфхцчшщьюя'
        'абв';
    final over64 = '$at64а';

    test(
      timeout: timeout,
      'the boundary fixtures are the lengths this group claims',
      () {
        expect(utf8.encode(at64).length, ContentRecord.maximumNameBytes);
        expect(
          utf8.encode(over64).length,
          greaterThan(ContentRecord.maximumNameBytes),
        );
        expect(
          at64.length,
          lessThan(utf8.encode(at64).length),
          reason: 'the cap must be exercised in bytes, not characters',
        );
      },
    );

    for (final name in <String>['', 'схема блокпоста']) {
      final label = name.isEmpty ? 'absent' : 'present';
      test(timeout: timeout, 'a NOTE round-trips with a name $label', () {
        final back = NoteRecord.parse(note(name).encode());
        expect(back, isNotNull);
        expect(back!.name, name);
        expect(back.text, note(name).text);
        expect(back.created, note(name).created);
      });

      test(timeout: timeout, 'an AUDIO round-trips with a name $label', () {
        final back = AudioRecord.parse(audio(name).encode());
        expect(back, isNotNull);
        expect(back!.name, name);
        expect(back.codecConfig, audio(name).codecConfig);
        expect(back.extents, extents);
        expect(back.durationMs, 9800);
        expect(back.byteLength, 123456);
      });

      test(timeout: timeout, 'a PHOTO round-trips with a name $label', () {
        final back = PhotoRecord.parse(photo(name).encode());
        expect(back, isNotNull);
        expect(back!.name, name);
        expect(back.extents, extents);
        expect(back.width, 4080);
        expect(back.height, 3072);
      });
    }

    test(
      timeout: timeout,
      'a name of exactly 64 bytes round-trips on all three',
      () {
        expect(NoteRecord.parse(note(at64).encode())!.name, at64);
        expect(AudioRecord.parse(audio(at64).encode())!.name, at64);
        expect(PhotoRecord.parse(photo(at64).encode())!.name, at64);
      },
    );

    test(
      timeout: timeout,
      'a name past 64 bytes is refused by the encoder, not truncated',
      () {
        // Truncating would store a name ending mid-sequence, which renders as
        // replacement characters and reports nothing.
        expect(() => note(over64).encode(), throwsArgumentError);
        expect(() => audio(over64).encode(), throwsArgumentError);
        expect(() => photo(over64).encode(), throwsArgumentError);
      },
    );

    test(
      timeout: timeout,
      'a body claiming a name longer than the cap is malformed',
      () {
        // The read side of the same bound. Hand-built, because the encoder
        // refuses to produce one — which is exactly why the parser needs its own
        // check rather than trusting that only this build writes records.
        final bytes = Uint8List.fromList(photo('').encode());
        final view = ByteData.sublistView(bytes);
        final nameAt = bytes.length - 2;
        view.setUint16(
          nameAt,
          ContentRecord.maximumNameBytes + 1,
          Endian.little,
        );
        expect(PhotoRecord.parse(bytes), isNull);
      },
    );

    test(
      timeout: timeout,
      'a body with the name field missing entirely is malformed',
      () {
        final v2 = photo('').encode();
        expect(PhotoRecord.parse(v2.sublist(0, v2.length - 2)), isNull);
      },
    );

    test(
      timeout: timeout,
      'an edit keeps the name a rename gave the record',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        final space = await createSpace(container, 'секрет для назви');
        final ws = await workspaceFor(container, space);
        final noteId = ws.newRecordId();

        expect(
          ws.upsertNote(
            id: noteId,
            text: 'перший текст',
            now: DateTime.fromMillisecondsSinceEpoch(1755000000000),
          ),
          isTrue,
        );

        expect(ws.renameRecord(id: noteId, name: 'позиція 4'), isTrue);

        expect(
          ws.upsertNote(
            id: noteId,
            text: 'другий текст',
            now: DateTime.fromMillisecondsSinceEpoch(1755000200000),
          ),
          isTrue,
        );

        final after = ws.contentRecords.whereType<NoteRecord>().single;
        expect(after.text, 'другий текст');
        expect(
          after.name,
          'позиція 4',
          reason: 'an edit must not clear the name',
        );
        expect(
          after.created,
          1755000000000,
          reason: 'the existing carry-across must still work',
        );

        // An empty name is the clear, and there is no third state.
        expect(ws.renameRecord(id: noteId, name: ''), isTrue);
        expect(ws.contentRecords.whereType<NoteRecord>().single.name, '');

        // An id that names nothing is the same refusal as everything else.
        expect(ws.renameRecord(id: ws.newRecordId(), name: 'нічого'), isFalse);
        space.dispose();
      },
    );

    test(
      timeout: timeout,
      'a name survives a commit, a close and a fresh open',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        final space = await createSpace(container, 'секрет назви на диску');
        final ws = await workspaceFor(container, space);
        final noteId = ws.newRecordId();
        expect(
          ws.upsertNote(
            id: noteId,
            text: 'текст',
            now: DateTime.fromMillisecondsSinceEpoch(1755000000000),
          ),
          isTrue,
        );
        expect(ws.renameRecord(id: noteId, name: 'розмова по рації'), isTrue);
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final reopened = await reopen(container, 'секрет назви на диску');
        final reread = await workspaceFor(container, reopened);
        expect(
          reread.contentRecords.whereType<NoteRecord>().single.name,
          'розмова по рації',
        );
        reopened.dispose();
      },
    );
  });

  group('the previous root, read for recovery, is wiped', () {
    test(
      timeout: timeout,
      'opening a workspace leaves no root body unwiped',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        final space = await createSpace(container, 'секрет відновлення');
        final first = await workspaceFor(container, space);
        first.upsertNote(
          id: first.newRecordId(),
          text: 'щоб обидва покоління були різними',
          now: DateTime.fromMillisecondsSinceEpoch(1000),
        );
        expect(await first.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'секрет відновлення');
        addTearDown(again.dispose);
        final recording = RecordingCodec(crypto: crypto);
        final ws = await workspacesOf(
          codecOverride: recording,
        ).open(container: container, space: again, occupancyKey: occupancyKey);
        expect(ws, isNotNull);
        expect(
          recording.roots,
          isNotEmpty,
          reason: 'the premise: the workspace read the other generation',
        );
        for (final root in recording.roots) {
          expect(
            isWiped(root.body),
            isTrue,
            reason:
                'the previous root carries the same DEK as the live one, '
                'and _previousChain read it and wiped nothing',
          );
        }
      },
    );
  });

  group('a note reaches the container and survives a close', () {
    test(
      timeout: timeout,
      'written, committed, and found again by a fresh open',
      () async {
        final container = await newContainer();
        addTearDown(container.close);

        final space = await createSpace(container, 'перший секрет');
        final ws = await workspaceFor(container, space);
        final id = ws.newRecordId();
        expect(
          ws.upsertNote(
            id: id,
            text: 'Три БТР на схід від переїзду',
            now: DateTime.fromMillisecondsSinceEpoch(1755000000000),
          ),
          isTrue,
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'перший секрет');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again);
        final notes = reread.contentRecords.whereType<NoteRecord>().toList();

        expect(notes, hasLength(1));
        expect(notes.single.text, 'Три БТР на схід від переїзду');
        expect(notes.single.created, 1755000000000);
      },
    );

    test(
      timeout: timeout,
      'editing keeps created, moves modified, and does not duplicate',
      () async {
        final container = await newContainer();
        addTearDown(container.close);

        final space = await createSpace(container, 'секрет два');
        final first = await workspaceFor(container, space);
        final id = first.newRecordId();
        first.upsertNote(
          id: id,
          text: 'чернетка',
          now: DateTime.fromMillisecondsSinceEpoch(1000),
        );
        expect(await first.commit(), isNotNull);
        space.dispose();

        final open2 = await reopen(container, 'секрет два');
        final second = await workspaceFor(container, open2);
        final stored = second.contentRecords.whereType<NoteRecord>().single;
        second.upsertNote(
          id: stored.id,
          text: 'чернетка, доповнена',
          now: DateTime.fromMillisecondsSinceEpoch(9000),
        );
        expect(await second.commit(), isNotNull);
        open2.dispose();

        final open3 = await reopen(container, 'секрет два');
        addTearDown(open3.dispose);
        final third = await workspaceFor(container, open3);
        final notes = third.contentRecords.whereType<NoteRecord>().toList();

        expect(notes, hasLength(1), reason: 'an edit is not a second note');
        expect(notes.single.text, 'чернетка, доповнена');
        expect(
          notes.single.created,
          1000,
          reason:
              'Screen 2 orders by created — an edit must not move a note to '
              'the top of the list',
        );
        expect(notes.single.modified, 9000);
      },
    );

    test(
      timeout: timeout,
      'several notes all come back, in the order they were added',
      () async {
        final container = await newContainer();
        addTearDown(container.close);

        final space = await createSpace(container, 'секрет три');
        addTearDown(space.dispose);
        final ws = await workspaceFor(container, space);
        for (var i = 0; i < 12; i++) {
          ws.upsertNote(
            id: ws.newRecordId(),
            text: 'нотатка $i',
            now: DateTime.fromMillisecondsSinceEpoch(1000 + i),
          );
        }
        expect(await ws.commit(), isNotNull);

        final again = await reopen(container, 'секрет три');
        addTearDown(again.dispose);
        final notes = (await workspaceFor(
          container,
          again,
        )).contentRecords.whereType<NoteRecord>().toList();

        expect(notes, hasLength(12));
        expect(notes.map((n) => n.text), [
          for (var i = 0; i < 12; i++) 'нотатка $i',
        ]);
      },
    );
  });

  group('the write shape does not track what the user did', () {
    /// Blocks whose bytes differ between two images of the same container.
    Set<int> changedBlocks(Uint8List before, Uint8List after) {
      final geometry = ContainerGeometry(sizeBytes: before.length);
      final changed = <int>{};
      for (var i = 0; i < geometry.totalBlocks; i++) {
        final start = geometry.offsetOf(i);
        for (var b = 0; b < blockBytes; b++) {
          if (before[start + b] != after[start + b]) {
            changed.add(i);
            break;
          }
        }
      }
      return changed;
    }

    Future<Set<int>> blocksTouchedBy(int noteCount) async {
      final file = File('${tmp.path}/shape$noteCount.bin');
      final key = await occupancyKey();
      final container = await initialisedContainer(
        file: file,
        allocator: allocator,
        codec: codec,
        store: store,
        occupancyKey: key,
        blocks: 64,
      );
      key.dispose();

      final space = await createSpace(container, 'форма');
      await container.flush();
      final before = await file.readAsBytes();

      final ws = await workspaceFor(container, space);
      for (var i = 0; i < noteCount; i++) {
        ws.upsertNote(
          id: ws.newRecordId(),
          text: 'x' * 40,
          now: DateTime.fromMillisecondsSinceEpoch(1000 + i),
        );
      }
      expect(await ws.commit(), isNotNull);
      space.dispose();
      await container.close();

      return changedBlocks(before, await file.readAsBytes());
    }

    /// The occupancy block is written on every session, including one that took
    /// no grant. Writing it only when the ledger changed would make "did this
    /// session take a grant?" answerable from a diff of two container images.
    const perSession = 8 + 1 + 2;

    test(
      timeout: timeout,
      'a session that wrote nothing still writes N blocks',
      () async {
        expect(
          (await blocksTouchedBy(0)).length,
          perSession,
          reason:
              'opening a space and closing it without typing anything '
              'must be indistinguishable from a session of work',
        );
      },
    );

    test(
      timeout: timeout,
      'one note and forty notes are the same size on disk',
      () async {
        final none = await blocksTouchedBy(0);
        final one = await blocksTouchedBy(1);
        final many = await blocksTouchedBy(40);

        expect(<int>{none.length, one.length, many.length}, hasLength(1));
        expect(one.length, perSession);
      },
    );

    /// The note is written and committed in a first session, so the second
    /// session starts from a record that already exists — which is what a
    /// rename always does, and what makes this the write-shape question rather
    /// than the note-writing one.
    Future<Set<int>> blocksTouchedByRenaming({required bool rename}) async {
      final file = File('${tmp.path}/rename\$rename.bin');
      final key = await occupancyKey();
      final container = await initialisedContainer(
        file: file,
        allocator: allocator,
        codec: codec,
        store: store,
        occupancyKey: key,
        blocks: 64,
      );
      key.dispose();

      const secret = 'перейменування';
      final space = await createSpace(container, secret);
      final first = await workspaceFor(container, space);
      final id = first.newRecordId();
      expect(
        first.upsertNote(
          id: id,
          text: 'x' * 40,
          now: DateTime.fromMillisecondsSinceEpoch(1000),
        ),
        isTrue,
      );
      expect(await first.commit(), isNotNull);
      space.dispose();
      await container.flush();
      final before = await file.readAsBytes();

      // A fresh open, because the generation swapped under the commit above:
      // this is the second sitting, which is the only sitting a rename can
      // happen in.
      final reopened = await reopen(container, secret);
      final second = await workspaceFor(container, reopened);
      if (rename) {
        expect(second.renameRecord(id: id, name: 'позиція 4'), isTrue);
      }
      expect(await second.commit(), isNotNull);
      reopened.dispose();
      await container.close();

      return changedBlocks(before, await file.readAsBytes());
    }

    test(
      timeout: timeout,
      'a session that renamed a record and one that did nothing are the '
      'same size on disk',
      () async {
        // A name must cost nothing observable. The record is rewritten inside the
        // index, and the index is rewritten every session anyway — so the
        // question is whether the number of blocks touched moves, and it must
        // not.
        final renamed = await blocksTouchedByRenaming(rename: true);
        final idle = await blocksTouchedByRenaming(rename: false);

        expect(renamed.length, idle.length);
        expect(renamed.length, perSession);
      },
    );

    test(
      timeout: timeout,
      'the occupancy block moves even when no grant was taken',
      () async {
        // A container image taken before and after a session must not reveal
        // whether the reserve shrank. The block is rewritten either way, under
        // a fresh nonce, so its ciphertext differs in both cases.
        final file = File('${tmp.path}/occ.bin');
        final key = await occupancyKey();
        final container = await initialisedContainer(
          file: file,
          allocator: allocator,
          codec: codec,
          store: store,
          occupancyKey: key,
          blocks: 64,
        );
        key.dispose();
        final space = await createSpace(container, 'облік');
        await container.flush();

        final geometry = container.geometry;
        Uint8List bitmapBytes(Uint8List image, int g) {
          final index = geometry.bitmapBlock(g);
          return image.sublist(
            geometry.offsetOf(index),
            geometry.offsetOf(index) + blockBytes,
          );
        }

        final before = await file.readAsBytes();
        final ws = await workspaceFor(container, space);
        // Deliberately no note, so nothing asks for a block and no grant can be
        // taken. This is the case a lazy implementation would skip.
        expect(ws.hasUnsavedWork, isFalse);
        expect(await ws.commit(), isNotNull);
        space.dispose();
        await container.close();
        final after = await file.readAsBytes();

        expect(
          <bool>[
            bitmapBytes(before, 0) != bitmapBytes(after, 0),
            bitmapBytes(before, 1) != bitmapBytes(after, 1),
          ],
          contains(true),
          reason:
              'a session that took no grant must still move the occupancy '
              'block, or the absence of the write is the signal',
        );
      },
    );

    test(
      timeout: timeout,
      'the bitmap bits are identical across a session',
      () async {
        final file = File('${tmp.path}/bitmap.bin');
        final key = await occupancyKey();
        final container = await initialisedContainer(
          file: file,
          allocator: allocator,
          codec: codec,
          store: store,
          occupancyKey: key,
          blocks: 64,
        );
        key.dispose();
        final space = await createSpace(container, 'бітмапа');

        /// The decrypted bits, not the block's bytes.
        Future<Uint8List> bits() async {
          final k = await occupancyKey();
          try {
            final occ = await store.load(container: container, occupancyKey: k);
            expect(occ, isNotNull, reason: 'the bitmap must be readable');
            return Uint8List.fromList(occ!.bitmap.bits);
          } finally {
            k.dispose();
          }
        }

        final before = await bits();

        final ws = await workspaceFor(container, space);
        ws.upsertNote(
          id: ws.newRecordId(),
          text: 'щось',
          now: DateTime.fromMillisecondsSinceEpoch(1),
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        expect(
          await bits(),
          before,
          reason:
              'a bitmap that moved when a space was used would make '
              'occupancy a measurement instead of a constant',
        );

        // The negative control: the assertion above must be capable of failing.
        // If `bits()` returned a constant, this would pass too.
        expect(before, isNot(everyElement(0)));
        await container.close();
      },
    );
  });

  group('a root generation on disk keeps its chain', () {
    test(
      timeout: timeout,
      'after two saves the previous generation still walks its chain',
      () async {
        final container = await newContainer();
        addTearDown(container.close);

        final space = await createSpace(container, 'дві генерації');
        final first = await workspaceFor(container, space);
        first.upsertNote(
          id: first.newRecordId(),
          text: 'перша',
          now: DateTime.fromMillisecondsSinceEpoch(1),
        );
        expect(await first.commit(), isNotNull);
        space.dispose();

        final open2 = await reopen(container, 'дві генерації');
        final generationAfterFirst = open2.root.generation;
        final headAfterFirst = open2.root.indexHead;
        final second = await workspaceFor(container, open2);
        second.upsertNote(
          id: second.newRecordId(),
          text: 'друга',
          now: DateTime.fromMillisecondsSinceEpoch(2),
        );
        expect(await second.commit(), isNotNull);

        // The chain the older root names must still decrypt and walk.
        final reader = IndexChainReader(codec: codec, blockKeys: blockKeys);
        final stale = await reader.walk(
          container: container,
          dek: open2.dek,
          head: headAfterFirst,
        );
        open2.dispose();

        expect(
          stale,
          isNotNull,
          reason:
              'generation $generationAfterFirst is still on disk and still '
              'names this chain; overwriting it removes the only recovery '
              'path recovery offers',
        );
        expect(
          stale!.records.whereType<IndexRecord>(),
          isNotEmpty,
          reason: 'the stale chain must still parse, not merely decrypt',
        );
      },
    );

    test(
      timeout: timeout,
      'a third save may reuse the first chain, once no root names it',
      () async {
        final container = await newContainer();
        addTearDown(container.close);

        final space = await createSpace(container, 'три покоління');
        var open = space;
        final heads = <int>[];
        for (var i = 0; i < 3; i++) {
          heads.add(open.root.indexHead);
          final ws = await workspaceFor(container, open);
          ws.upsertNote(
            id: ws.newRecordId(),
            text: 'нотатка $i',
            now: DateTime.fromMillisecondsSinceEpoch(1000 + i),
          );
          expect(await ws.commit(), isNotNull);
          open.dispose();
          open = await reopen(container, 'три покоління');
        }
        addTearDown(open.dispose);

        // Consecutive heads must differ.
        expect(heads[0], isNot(heads[1]));
        expect(heads[1], isNot(heads[2]));

        final notes = (await workspaceFor(
          container,
          open,
        )).contentRecords.whereType<NoteRecord>().toList();
        expect(notes, hasLength(3));
      },
    );
  });

  group('a commit interrupted mid-plan loses the session, not the space', () {
    test(
      timeout: timeout,
      'the space still opens at the previous generation, with its old records',
      () async {
        final file = File('${tmp.path}/crash.bin');
        final key = await occupancyKey();
        final container = await initialisedContainer(
          file: file,
          allocator: allocator,
          codec: codec,
          store: store,
          occupancyKey: key,
          blocks: 64,
        );
        key.dispose();

        final space = await createSpace(container, 'обрив');
        final first = await workspaceFor(container, space);
        first.upsertNote(
          id: first.newRecordId(),
          text: 'записано до обриву',
          now: DateTime.fromMillisecondsSinceEpoch(1),
        );
        expect(await first.commit(), isNotNull);
        space.dispose();

        // Now interrupt the next commit part-way through its plan.
        final open2 = await reopen(container, 'обрив');
        // Two bitmap slots, then two plan blocks.
        final failing = _FailsMidPlan(container, failAfterWrites: 5);
        final doomed = await workspaceFor(failing, open2);
        doomed.upsertNote(
          id: doomed.newRecordId(),
          text: 'це не переживе',
          now: DateTime.fromMillisecondsSinceEpoch(2),
        );
        expect(
          await doomed.commit(),
          isNull,
          reason: 'a failed commit reports nothing, as every failure does',
        );
        expect(
          failing.writes,
          5,
          reason: 'the interruption must actually have landed mid-plan',
        );
        open2.dispose();

        // The container must still open, and show the state before the
        // interrupted session — copy-on-write's whole claim.
        final open3 = await reopen(container, 'обрив');
        addTearDown(open3.dispose);
        final notes = (await workspaceFor(
          container,
          open3,
        )).contentRecords.whereType<NoteRecord>().toList();

        expect(notes, hasLength(1));
        expect(notes.single.text, 'записано до обриву');
        addTearDown(container.close);
      },
    );

    test(
      timeout: timeout,
      'a retry after an interrupted commit is consistent',
      () async {
        final container = await newContainer();
        addTearDown(container.close);

        final space = await createSpace(container, 'повтор');
        final first = await workspaceFor(container, space);
        first.upsertNote(
          id: first.newRecordId(),
          text: 'база',
          now: DateTime.fromMillisecondsSinceEpoch(1),
        );
        expect(await first.commit(), isNotNull);
        space.dispose();

        final open2 = await reopen(container, 'повтор');
        // Two bitmap slots, then one plan block.
        final failing = _FailsMidPlan(container, failAfterWrites: 4);
        final doomed = await workspaceFor(failing, open2);
        doomed.upsertNote(
          id: doomed.newRecordId(),
          text: 'втрачено',
          now: DateTime.fromMillisecondsSinceEpoch(2),
        );
        expect(await doomed.commit(), isNull);
        open2.dispose();

        // The retry is a fresh open — which is what the application does, since a
        // failed commit ends the session and `onPause` has already zeroed.
        final open3 = await reopen(container, 'повтор');
        final retry = await workspaceFor(container, open3);
        retry.upsertNote(
          id: retry.newRecordId(),
          text: 'записано на другий раз',
          now: DateTime.fromMillisecondsSinceEpoch(3),
        );
        expect(await retry.commit(), isNotNull);
        open3.dispose();

        final open4 = await reopen(container, 'повтор');
        addTearDown(open4.dispose);
        final notes = (await workspaceFor(
          container,
          open4,
        )).contentRecords.whereType<NoteRecord>().toList();

        expect(notes.map((n) => n.text), <String>[
          'база',
          'записано на другий раз',
        ]);
      },
    );
  });

  // 5b.

  group('media reaches the container in extents', () {
    Uint8List pattern(int length) => Uint8List.fromList(
      List<int>.generate(length, (i) => (i * 31 + (i >> 8)) & 0xFF),
    );

    test(
      timeout: timeout,
      'a photograph larger than one block round-trips',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'фото');
        final ws = await workspaceFor(container, space);

        // Three blocks and a bit: the case a single-block implementation passes.
        final jpeg = pattern(maxBodyBytes * 3 + 1234);
        final original = Uint8List.fromList(jpeg);
        expect(
          ws.addPhoto(
            id: ws.newRecordId(),
            width: 4080,
            height: 3072,
            jpeg: jpeg,
            now: DateTime.fromMillisecondsSinceEpoch(1000),
          ),
          isTrue,
        );
        expect(
          jpeg,
          original,
          reason:
              'the caller buffer is left untouched: a channel frame '
              'is an unmodifiable view, so the workspace zeroes its own '
              'copy and never a buffer it does not own',
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'фото');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again);
        final photo = reread.contentRecords.whereType<PhotoRecord>().single;

        expect(photo.width, 4080);
        expect(photo.height, 3072);
        expect(photo.byteLength, original.length);
        expect(await reread.readObject(photo), original);
      },
    );

    test(
      timeout: timeout,
      'a recording is sealed chunk by chunk and comes back whole',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'аудіо');
        final ws = await workspaceFor(container, space);

        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(2000),
        );
        final whole = BytesBuilder();
        for (var i = 0; i < 5; i++) {
          final chunk = pattern(20000 + i);
          whole.add(chunk);
          expect(sink.append(Uint8List.fromList(chunk)), isTrue);
        }
        expect(sink.isHealthy, isTrue);
        expect(
          sink.finish(
            durationMs: 4940,
            codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
          ),
          isTrue,
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'аудіо');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again);
        final audio = reread.contentRecords.whereType<AudioRecord>().single;

        expect(audio.durationMs, 4940);
        expect(
          audio.codecConfig,
          <int>[0x12, 0x08],
          reason:
              'losing csd-0 makes the recording undecodable, and the '
              'failure appears only at playback',
        );
        expect(await reread.readObject(audio), whole.takeBytes());
      },
    );

    test(
      timeout: timeout,
      'a whole-object read that fails still reads the whole object '
      '',
      () async {
        // `ContainerFile.blocksRead` is what makes this assertable at all: it
        // counts reads at the one chokepoint every read passes through, so the
        // claim is a number rather than a stopwatch, and no machine speed can
        // change it.
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'пошкоджений об єкт');
        final ws = await workspaceFor(container, space);

        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(3000),
        );
        for (var i = 0; i < 4; i++) {
          expect(sink.append(Uint8List.fromList(pattern(50000 + i))), isTrue);
        }
        expect(
          sink.finish(
            durationMs: 2000,
            codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
          ),
          isTrue,
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final located = await reopen(container, 'пошкоджений об єкт');
        final locate = await workspaceFor(container, located);
        final record = locate.contentRecords.whereType<AudioRecord>().single;
        final positions = record.extents.expand((e) => e.positions).toList();
        located.dispose();

        // The premise.
        expect(
          positions.length,
          greaterThan(1),
          reason: 'the object must span several blocks or this proves nothing',
        );

        // Damage the first block, so a read that stops there is visibly cheaper
        // than a full pass.
        final file = File(container.path);
        final bytes = file.readAsBytesSync();
        bytes[positions.first * blockBytes + 40] ^= 0xFF;
        file.writeAsBytesSync(bytes);

        final again = await reopen(container, 'пошкоджений об єкт');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again);
        final damaged = reread.contentRecords.whereType<AudioRecord>().single;

        final before = container.blocksRead;
        expect(
          await reread.readObject(damaged),
          isNull,
          reason: 'a damaged object must be refused, not returned short',
        );
        expect(
          container.blocksRead - before,
          positions.length,
          reason:
              'the refusal must cost one pass over the object — anything '
              'less names the position of the damage',
        );
      },
    );

    // `readObjectStream` — the read path made symmetric with the write path.

    test(
      timeout: timeout,
      'a streamed read delivers exactly what readObject does',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'потокове читання');
        final ws = await workspaceFor(container, space);

        // Deliberately not a whole number of blocks: the last block is padded
        // with random to 64 KiB and that padding is not part of the object, so a
        // stream that yielded whole block bodies would be longer than the
        // recording.
        final original = pattern(3 * maxBodyBytes + 1234);
        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(2000),
        );
        expect(sink.append(Uint8List.fromList(original)), isTrue);
        expect(
          sink.finish(
            durationMs: 12345,
            codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
          ),
          isTrue,
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'потокове читання');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again);
        final audio = reread.contentRecords.whereType<AudioRecord>().single;

        final chunks = await reread.readObjectStream(audio).toList();
        final joined = BytesBuilder();
        for (final chunk in chunks) {
          joined.add(chunk);
        }
        expect(joined.takeBytes(), original);
        expect(await reread.readObject(audio), original);
      },
    );

    test(
      timeout: timeout,
      'no chunk is larger than one block — the property, asserted',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'один блок за раз');
        final ws = await workspaceFor(container, space);

        final original = pattern(4 * maxBodyBytes);
        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(2000),
        );
        expect(sink.append(Uint8List.fromList(original)), isTrue);
        expect(
          sink.finish(
            durationMs: 1000,
            codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
          ),
          isTrue,
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'один блок за раз');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again);
        final audio = reread.contentRecords.whereType<AudioRecord>().single;

        final sizes = <int>[];
        await for (final chunk in reread.readObjectStream(audio)) {
          sizes.add(chunk.length);
        }
        expect(
          sizes.length,
          greaterThan(1),
          reason: 'a four-block object must arrive in more than one piece',
        );
        expect(sizes.every((s) => s <= maxBodyBytes), isTrue);
        expect(sizes.reduce((a, b) => a + b), original.length);
      },
    );

    test(
      timeout: timeout,
      'fromByte skips the prefix and resumes on the exact byte',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'перемотка');
        final ws = await workspaceFor(container, space);

        final original = pattern(2 * maxBodyBytes + 500);
        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(2000),
        );
        expect(sink.append(Uint8List.fromList(original)), isTrue);
        expect(
          sink.finish(
            durationMs: 1000,
            codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
          ),
          isTrue,
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'перемотка');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again);
        final audio = reread.contentRecords.whereType<AudioRecord>().single;

        // Three offsets, chosen to land in three different places relative to the
        // block grid: inside the first block, exactly on a boundary, and inside
        // the last. A seek implementation that skipped whole blocks only would
        // pass the middle one alone.
        for (final from in <int>[
          7,
          maxBodyBytes,
          2 * maxBodyBytes + 13,
          original.length,
        ]) {
          final out = BytesBuilder();
          await for (final chunk in reread.readObjectStream(
            audio,
            fromByte: from,
          )) {
            out.add(chunk);
          }
          expect(
            out.takeBytes(),
            Uint8List.sublistView(original, from),
            reason: 'a seek to byte $from must resume on that byte exactly',
          );
        }

        // Past the end is a refusal, not an empty stream: a seek beyond the
        // recording is a defect in the caller, and returning silence would hide
        // it.
        expect(
          reread
              .readObjectStream(audio, fromByte: original.length + 1)
              .toList(),
          throwsA(isA<FormatException>()),
        );
        expect(
          reread.readObjectStream(audio, fromByte: -1).toList(),
          throwsA(isA<FormatException>()),
        );
      },
    );

    test(
      timeout: timeout,
      'a streamed read errors rather than ending short',
      () async {
        // A consumer that saw a clean end on a block that would not decrypt would
        // play a truncated recording as though it were whole.
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'обірване читання');
        final ws = await workspaceFor(container, space);
        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(2000),
        );
        expect(sink.append(pattern(1000)), isTrue);
        expect(
          sink.finish(
            durationMs: 100,
            codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
          ),
          isTrue,
        );
        final stored = ws.contentRecords.whereType<AudioRecord>().single;
        final broken = AudioRecord(
          id: stored.id,
          created: stored.created,
          durationMs: stored.durationMs,
          byteLength: stored.byteLength,
          codecConfig: stored.codecConfig,
          extents: const <Extent>[Extent(start: 100000, blocks: 1)],
        );
        expect(
          ws.readObjectStream(broken).toList(),
          throwsA(isA<FormatException>()),
        );
        space.dispose();
      },
    );

    test(
      timeout: timeout,
      'a recording that is never finished adds no record',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'обірваний запис');
        final ws = await workspaceFor(container, space);

        ws
            .beginAudio(
              id: ws.newRecordId(),
              now: DateTime.fromMillisecondsSinceEpoch(1),
            )
            .append(pattern(5000));
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'обірваний запис');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again);

        expect(
          reread.contentRecords.whereType<AudioRecord>(),
          isEmpty,
          reason:
              'a record naming an interrupted recording is a recording that '
              'fails at playback, which is the worst place for it to appear',
        );
      },
    );

    test(
      timeout: timeout,
      'an empty csd is refused rather than stored',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'без csd');
        addTearDown(space.dispose);
        final ws = await workspaceFor(container, space);

        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(1),
        );
        sink.append(pattern(4000));
        expect(
          sink.finish(durationMs: 100, codecConfig: Uint8List(0)),
          isFalse,
        );
      },
    );
  });

  // 4b.

  group('channel bytes reach the media path as unmodifiable views', () {
    Uint8List pattern(int length) => Uint8List.fromList(
      List<int>.generate(length, (i) => (i * 31 + (i >> 8)) & 0xFF),
    );

    test(
      timeout: timeout,
      'a photograph handed over as a channel view round-trips',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'канал-фото');
        final ws = await workspaceFor(container, space);

        // What the platform channel actually delivers: an unmodifiable view
        // over the message buffer.
        final frame = pattern(maxBodyBytes * 2 + 77);
        expect(
          ws.addPhoto(
            id: ws.newRecordId(),
            width: 4080,
            height: 3072,
            jpeg: frame.asUnmodifiableView(),
            now: DateTime.fromMillisecondsSinceEpoch(1000),
          ),
          isTrue,
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'канал-фото');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again);
        final photo = reread.contentRecords.whereType<PhotoRecord>().single;

        expect(await reread.readObject(photo), frame);
      },
    );

    test(
      timeout: timeout,
      'recording chunks handed over as channel views round-trip',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'канал-аудіо');
        final ws = await workspaceFor(container, space);

        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(2000),
        );
        final whole = BytesBuilder();
        for (var i = 0; i < 4; i++) {
          final chunk = pattern(30000 + i);
          whole.add(chunk);
          // The EventChannel delivers exactly this shape: a view that cannot
          // be written to.
          expect(sink.append(chunk.asUnmodifiableView()), isTrue);
        }
        expect(sink.isHealthy, isTrue);
        expect(
          sink.finish(
            durationMs: 4940,
            codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
          ),
          isTrue,
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'канал-аудіо');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again);
        final audio = reread.contentRecords.whereType<AudioRecord>().single;

        expect(await reread.readObject(audio), whole.takeBytes());
      },
    );

    test(
      timeout: timeout,
      'an exception inside the seal path fails the recording, not the app',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'зламане запечатування');
        addTearDown(space.dispose);
        final broken = _SealThrowsWriter(codec: codec, locator: locator);
        final ws = await workspacesOf(
          sealWriter: broken,
        ).open(container: container, space: space, occupancyKey: occupancyKey);
        expect(
          ws,
          isNotNull,
          reason: 'opening reads; it must not need the writer',
        );
        final sink = ws!.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(1),
        );

        expect(() => sink.append(pattern(maxBodyBytes + 7)), returnsNormally);
        expect(sink.isHealthy, isFalse);
        expect(sink.append(pattern(10)), isFalse);
        expect(
          sink.finish(
            durationMs: 1,
            codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
          ),
          isFalse,
          reason:
              'no record may name a recording whose chunks never sealed — it '
              'would fail at playback, the worst place',
        );
      },
    );
  });

  // 5c.

  group('a relocated extent is still readable', () {
    test(
      timeout: timeout,
      'padding may move a media block, and the record follows it',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'перенесення');

        final first = await workspaceFor(container, space, plannerSeed: 5);
        final jpeg = Uint8List.fromList(
          List<int>.generate(maxBodyBytes * 2, (i) => (i * 7) & 0xFF),
        );
        final original = Uint8List.fromList(jpeg);
        expect(
          first.addPhoto(
            id: first.newRecordId(),
            width: 640,
            height: 480,
            jpeg: jpeg,
            now: DateTime.fromMillisecondsSinceEpoch(1000),
          ),
          isTrue,
        );
        expect(await first.commit(), isNotNull);
        space.dispose();

        // Where the extents sat before any padding-only session ran.
        var open = await reopen(container, 'перенесення');
        final before = <int>{
          for (final e in (await workspaceFor(
            container,
            open,
            plannerSeed: 5,
          )).contentRecords.whereType<PhotoRecord>().single.extents)
            ...e.positions,
        };
        open.dispose();

        for (var i = 0; i < 6; i++) {
          open = await reopen(container, 'перенесення');
          final ws = await workspaceFor(container, open, plannerSeed: 5 + i);
          expect(
            await ws.commit(),
            isNotNull,
            reason: 'session $i must commit',
          );
          open.dispose();
        }

        open = await reopen(container, 'перенесення');
        addTearDown(open.dispose);
        final ws = await workspaceFor(container, open, plannerSeed: 5);
        final photo = ws.contentRecords.whereType<PhotoRecord>().single;
        final now = <int>{for (final e in photo.extents) ...e.positions};

        expect(
          now,
          before,
          reason:
              'six padding-only sessions must leave every extent exactly where '
              'both generations on disk can still read it — a moved extent is '
              'a noised extent for whichever root has not been swapped yet '
              '',
        );
        expect(
          await ws.readObject(photo),
          original,
          reason: 'and the picture is still exactly the picture',
        );
      },
    );
  });

  // 5b. What a root generation on disk depends on — the media

  /// The dependency closure of the generation named by [head], minus its root
  /// positions: its chain blocks and the extents its records name.
  Future<Set<int>> dependantsOf(
    ContainerFile container,
    OpenedSpace space,
    int head,
  ) async {
    final walk = await IndexChainReader(
      codec: codec,
      blockKeys: blockKeys,
    ).walk(container: container, dek: space.dek, head: head);
    expect(walk, isNotNull, reason: 'the old generation must still walk');
    return <int>{
      ...walk!.positions,
      for (final e
          in walk.records
              .map(ContentRecord.parse)
              .whereType<PhotoRecord>()
              .expand((r) => r.extents))
        ...e.positions,
    };
  }

  /// The bytes [head]'s records name for the one photograph, read through that
  /// generation only — the fallback's own eyes, not the live root's.
  Future<Uint8List?> photoThrough(
    ContainerFile container,
    OpenedSpace space,
    int head,
  ) async {
    final walk = await IndexChainReader(
      codec: codec,
      blockKeys: blockKeys,
    ).walk(container: container, dek: space.dek, head: head);
    if (walk == null) return null;
    PhotoRecord? photo;
    for (final r in walk.records) {
      final parsed = ContentRecord.parse(r);
      if (parsed is PhotoRecord) {
        photo = parsed;
        break;
      }
    }
    if (photo == null) return null;
    final out = BytesBuilder(copy: false);
    for (final extent in photo.extents) {
      for (final position in extent.positions) {
        final key = blockKeys.keyFor(dek: space.dek, index: position);
        try {
          final payload = codec.open(
            key: key,
            block: await container.readBlock(position),
          );
          if (payload == null || payload.type != BlockType.extentBlock) {
            return null;
          }
          out.add(payload.body);
        } finally {
          key.dispose();
        }
      }
    }
    return Uint8List.sublistView(out.takeBytes(), 0, photo.byteLength);
  }

  group('the previous generation keeps its media, not only its chain '
      '', () {
    test(
      timeout: timeout,
      'a commit forced to relocate touches no block the old generation '
      'depends on — and the old root still reads its photo',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'замикання');

        final first = await workspaceFor(container, space, plannerSeed: 5);
        final original = Uint8List.fromList(
          List<int>.generate(maxBodyBytes * 2, (i) => (i * 7) & 0xFF),
        );
        expect(
          first.addPhoto(
            id: first.newRecordId(),
            width: 640,
            height: 480,
            jpeg: original,
            now: DateTime.fromMillisecondsSinceEpoch(1000),
          ),
          isTrue,
        );
        expect(await first.commit(), isNotNull);
        space.dispose();

        final open2 = await reopen(container, 'замикання');
        final headAfterFirst = open2.root.indexHead;
        final oldDependants = await dependantsOf(
          container,
          open2,
          headAfterFirst,
        );

        // Variant (a) is offered first on every draw. The product draws
        // uniformly and would make this a coin flip.
        final recording = _RecordingWrites(container, forbidden: oldDependants);
        final second = await workspaceFor(
          recording,
          open2,
          planner: () => _OwnOccupiedFirst(random: Random(11)),
        );
        second.upsertNote(
          id: second.newRecordId(),
          text: 'друге сидіння',
          now: DateTime.fromMillisecondsSinceEpoch(2),
        );
        expect(await second.commit(), isNotNull);

        // A shape counts writes; it cannot show that one of them landed on the
        // block the previous generation still names.
        expect(
          recording.touchedForbidden,
          isEmpty,
          reason:
              'the commit wrote to a block the previous generation on disk '
              'still depends on — this is the destruction path',
        );

        expect(
          await photoThrough(container, open2, headAfterFirst),
          original,
          reason:
              'the previous generation authenticates and walks, but its '
              'photo is noise — a fallback that cannot read its media is '
              'not a fallback',
        );
        open2.dispose();
      },
    );

    test(
      timeout: timeout,
      'a power cut right after a vacated write lands on the old media '
      'destroys nothing — because no such write exists',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'обрив екстенту');

        final first = await workspaceFor(container, space, plannerSeed: 5);
        final original = Uint8List.fromList(
          List<int>.generate(maxBodyBytes * 2, (i) => (i * 11) & 0xFF),
        );
        expect(
          first.addPhoto(
            id: first.newRecordId(),
            width: 640,
            height: 480,
            jpeg: original,
            now: DateTime.fromMillisecondsSinceEpoch(1000),
          ),
          isTrue,
        );
        expect(await first.commit(), isNotNull);
        space.dispose();

        final open2 = await reopen(container, 'обрив екстенту');
        final oldDependants = await dependantsOf(
          container,
          open2,
          open2.root.indexHead,
        );
        open2.dispose();

        // The container cuts power the instant a forbidden position is written.
        final cutting = _RecordingWrites(
          container,
          forbidden: oldDependants,
          failOnTouch: true,
        );
        final doomed = await workspaceFor(
          cutting,
          await reopen(container, 'обрив екстенту'),
          planner: () => _OwnOccupiedFirst(random: Random(12)),
        );
        doomed.upsertNote(
          id: doomed.newRecordId(),
          text: 'це сидіння не повинно коштувати минулого',
          now: DateTime.fromMillisecondsSinceEpoch(2),
        );
        expect(
          await doomed.commit(),
          isNotNull,
          reason:
              'a commit that may not touch the old generation\'s media has '
              'no reason to fail — and this was once where the power '
              'cut landed',
        );
        expect(cutting.touchedForbidden, isEmpty);

        final open3 = await reopen(container, 'обрив екстенту');
        addTearDown(open3.dispose);
        final ws3 = await workspaceFor(container, open3, plannerSeed: 5);
        final photo = ws3.contentRecords.whereType<PhotoRecord>().single;
        expect(await ws3.readObject(photo), original);
      },
    );
  });

  // 5c. A session the wall starves of padding

  group('a commit whose padding sources run dry still saves the sitting '
      '', () {
    test(
      timeout: timeout,
      'at the wall the session writes short of its level, and loses nothing',
      () async {
        final container = await newContainer(blocks: 64);
        addTearDown(container.close);
        final space = await createSpace(container, 'стіна');

        final ws = await workspaceFor(
          container,
          space,
          base: 8,
          grantMin: 40,
          grantMax: 48,
          plannerSeed: 5,
        );

        final originals = <int, Uint8List>{};
        var written = 0;
        while (true) {
          final jpeg = Uint8List(1024)..fillRange(0, 1024, written & 0xFF);
          if (!ws.addPhoto(
            id: ws.newRecordId(),
            width: 32,
            height: 32,
            jpeg: jpeg,
            now: DateTime.fromMillisecondsSinceEpoch(2000 + written),
          )) {
            break;
          }
          originals[written] = Uint8List.fromList(jpeg);
          written++;
          if (written > 200) fail('the fill must terminate');
        }
        expect(
          written,
          greaterThan(32),
          reason:
              'the sitting must cross '
              'budget level 4×base, or the level never outruns the container',
        );

        // The whole file, before and after: the claim is about positions on the
        // disk, not about a shape counted in memory.
        final before = BytesBuilder(copy: false);
        for (var i = 0; i < container.geometry.totalBlocks; i++) {
          before.add(await container.readBlock(i));
        }
        final beforeImage = before.takeBytes();

        final root = await ws.commit();

        expect(root, isNotNull, reason: 'the sitting is saved, not refused');
        expect(
          root!.dek,
          everyElement(0),
          reason:
              'commit() documents its root as a sentinel whose dek is the '
              'wiped view; a live key here would be a second copy '
              'nobody wipes',
        );
        final after = BytesBuilder(copy: false);
        for (var i = 0; i < container.geometry.totalBlocks; i++) {
          after.add(await container.readBlock(i));
        }
        expect(
          changedBlocksOf(beforeImage, after.takeBytes()).length,
          lessThan(128),
          reason:
              'the physical footprint of the session is short of its level '
              '— that shortness is the wall\'s own signal, a known limit, '
              'and it is recorded as rather than hidden',
        );

        space.dispose();
        final open2 = await reopen(container, 'стіна');
        addTearDown(open2.dispose);
        final ws2 = await workspaceFor(container, open2, base: 8);
        final photos = ws2.contentRecords.whereType<PhotoRecord>().toList();
        expect(photos, hasLength(written));
        for (var i = 0; i < photos.length; i++) {
          expect(
            await ws2.readObject(photos[i]),
            originals[i],
            reason: 'photo $i must survive the short commit byte for byte',
          );
        }
      },
    );
  });

  group('a root block belongs to its space, not to the reserve', () {
    /// Every block index named by a record of [type] in the space's chain.
    Future<Set<int>> runsOf(
      ContainerFile container,
      OpenedSpace space,
      RecordType type,
    ) async {
      final walk = await IndexChainReader(
        codec: codec,
        blockKeys: blockKeys,
      ).walk(container: container, dek: space.dek, head: space.root.indexHead);
      expect(walk, isNotNull);
      final out = <int>{};
      for (final record in walk!.records.where((r) => r.type == type)) {
        final run = BlockRun.parse(record.body);
        if (run == null) continue;
        for (var i = run.start; i < run.start + run.count; i++) {
          out.add(i);
        }
      }
      return out;
    }

    Set<int> rootsOf(ContainerFile container, OpenedSpace space) =>
        rootPositions(
          locator: locator,
          kek: space.kek,
          geometry: container.geometry,
          probe: space.rootProbe,
        );

    test(
      timeout: timeout,
      'both root positions leave the ledger and enter OWNED_RUN',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        final space = await createSpace(container, 'корінь');
        addTearDown(space.dispose);

        final roots = rootsOf(container, space);
        expect(
          roots,
          hasLength(2),
          reason:
              'copy-on-write alternates generations; a space uses both positions',
        );

        final key = await occupancyKey();
        final occ = await store.load(container: container, occupancyKey: key);
        key.dispose();
        final owned = await runsOf(container, space, RecordType.ownedRun);

        for (final root in roots) {
          expect(
            occ!.ledger.contains(root),
            isFalse,
            reason:
                'a root still in the ledger is a root that root creation '
                'lets any space overwrite — with noise, or with its own data',
          );
          expect(owned, contains(root));
        }

        // The negative control. `contains` must be capable of saying yes, or the
        // four assertions above would pass against an empty ledger.
        expect(occ!.ledger.availableBlocks, greaterThan(0));
        expect(occ.ledger.contains(occ.ledger.runs.first.start), isTrue);
      },
    );

    test(timeout: timeout, 'no BALLAST_RUN covers a root block', () async {
      final container = await newContainer();
      addTearDown(container.close);
      final space = await createSpace(container, 'не баласт');
      addTearDown(space.dispose);

      final ballast = await runsOf(container, space, RecordType.ballastRun);
      for (final root in rootsOf(container, space)) {
        expect(
          ballast,
          isNot(contains(root)),
          reason:
              'ballast means owned-and-holding-nothing, and padding variant '
              "(c) overwrites it without reading first — so a root inside a "
              'BALLAST_RUN is a root the space will eventually noise itself',
        );
      }
      expect(ballast, isNotEmpty, reason: 'the control: ballast does exist');
    });

    test(
      timeout: timeout,
      'a second space is never granted a block holding the first space\'s root',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);

        final first = await createSpace(container, 'простір один');
        addTearDown(first.dispose);
        final firstRoots = rootsOf(container, first);

        // A refusal of the second space is legitimate, and it is not what this
        // test is about.
        final secret = await creatableSecret(container, 'простір два');
        final key = secretOf(secret);
        final occ = await occupancyKey();
        OpenedSpace? second;
        try {
          second = await creatorOf(
            openerOf(),
          ).create(container: container, secret: key, occupancyKey: occ);
        } finally {
          key.dispose();
          occ.dispose();
        }
        expect(second, isNotNull, reason: 'a second space must be creatable');
        addTearDown(second!.dispose);
        final secondOwned = await runsOf(
          container,
          second,
          RecordType.ownedRun,
        );

        expect(
          secondOwned.intersection(firstRoots),
          isEmpty,
          reason:
              'this is the cross-space case: a grant that hands out another '
              "space's root destroys a space nobody can report the loss of",
        );
        expect(secondOwned, isNotEmpty, reason: 'the control: it got blocks');
      },
    );

    test(
      timeout: timeout,
      'many sessions never destroy the space that runs them',
      () async {
        // The regression this group exists for, reproduced end to end: before a
        // session's padding sampled the ledger, the ledger still listed this
        // space's own root, and the space stopped opening.
        final container = await newContainer();
        addTearDown(container.close);

        var open = await createSpace(container, 'багато сесій');
        for (var i = 0; i < 6; i++) {
          final ws = await workspaceFor(container, open);
          ws.upsertNote(
            id: ws.newRecordId(),
            text: 'сесія $i',
            now: DateTime.fromMillisecondsSinceEpoch(1000 + i),
          );
          expect(
            await ws.commit(),
            isNotNull,
            reason: 'session $i must commit',
          );
          open.dispose();
          open = await reopen(container, 'багато сесій');
        }
        addTearDown(open.dispose);

        final notes = (await workspaceFor(
          container,
          open,
        )).contentRecords.whereType<NoteRecord>().toList();
        expect(notes, hasLength(6));
      },
    );
  });

  group('one session is one commit', () {
    test(
      timeout: timeout,
      'a second commit on the same workspace throws',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        final space = await createSpace(container, 'один коміт');
        addTearDown(space.dispose);

        final ws = await workspaceFor(container, space);
        expect(await ws.commit(), isNotNull);
        expect(ws.commit, throwsStateError);
      },
    );

    test(
      timeout: timeout,
      'hasUnsavedWork reports the user\'s loss, not the write',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        final space = await createSpace(container, 'буфер');
        addTearDown(space.dispose);

        final ws = await workspaceFor(container, space);
        expect(ws.hasUnsavedWork, isFalse);
        ws.upsertNote(
          id: ws.newRecordId(),
          text: 'ще не на диску',
          now: DateTime.fromMillisecondsSinceEpoch(1),
        );
        expect(
          ws.hasUnsavedWork,
          isTrue,
          reason:
              'this exists so a caller can tell whether the *user* would lose '
              'something — never to decide whether to write',
        );
      },
    );
  });

  group('a bitmap must describe this container', () {
    test(
      timeout: timeout,
      'a bit_count that is not this grid\'s is not a '
      'bitmap: the other slot is taken, and with both forged, the '
      'path',
      () async {
        // The file layer still refused the write, so nothing left the container,
        // but the capacity was a lie and a commit then failed opaquely.
        final container = await newContainer();
        addTearDown(container.close);
        (await createSpace(container, 'геометрія')).dispose();
        final key = await occupancyKey();
        addTearDown(key.dispose);
        final total = container.geometry.totalBlocks;

        final live = (await store.load(
          container: container,
          occupancyKey: key,
        ))!;
        expect(live.bitmap.bitCount, total, reason: 'the premise');

        Uint8List forged(int generation) {
          const bits = 100000;
          final width = BitmapBlock.bitsBytesFor(bits);
          return codec.seal(
            key: key,
            payload: BlockPayload(
              type: BlockType.bitmapBlock,
              flags: 0,
              body: BitmapBlock(
                generation: generation,
                bitCount: bits,
                // Every bit owned and every bit in the reserve — the constructor
                // requires the reserve to be a subset of the occupied bits.
                bits: Uint8List(width)..fillRange(0, width, 0xFF),
                reserve: Uint8List(width)..fillRange(0, width, 0xFF),
              ).encode(),
            ),
          );
        }

        // One slot, with a higher generation than the real one: it would win.
        await container.writeBlock(
          container.geometry.bitmapBlock(0),
          forged(live.bitmap.generation + 5),
        );
        final after = (await store.load(
          container: container,
          occupancyKey: key,
        ))!;
        expect(after.bitmap.bitCount, total);
        expect(after.bitmap.generation, live.bitmap.generation);
        expect(
          after.ledger.contains(total + 8),
          isFalse,
          reason: 'the reserve licensed a block past the end of the container',
        );

        await container.writeBlock(
          container.geometry.bitmapBlock(1),
          forged(live.bitmap.generation + 6),
        );
        expect(
          await store.load(container: container, occupancyKey: key),
          isNull,
        );
      },
    );
  });

  group('the exhausted stand-in is refused by save, not by its callers '
      '', () {
    test(
      timeout: timeout,
      'a committed session over two dead bitmap generations leaves both '
      'blocks byte-for-byte untouched',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        final space = await createSpace(container, 'сховище');
        addTearDown(space.dispose);

        // Bit rot, not an uninstall: the live key, both generations corrupt.
        final g0 = container.geometry.bitmapBlock(0);
        final g1 = container.geometry.bitmapBlock(1);
        final corrupted = <int, Uint8List>{};
        for (final index in [g0, g1]) {
          final mutated = Uint8List.fromList(await container.readBlock(index));
          mutated[mutated.length - 1] ^= 0xFF; // The tag — open() returns null
          await container.writeBlock(index, mutated);
          corrupted[index] = mutated;
        }
        final before = corrupted;

        // The premise held: neither generation parses any more.
        final key = await occupancyKey();
        try {
          expect(
            await store.load(container: container, occupancyKey: key),
            isNull,
            reason: 'the premise of this test did not hold',
          );
        } finally {
          key.dispose();
        }

        final reopened = await reopen(container, 'сховище');
        addTearDown(reopened.dispose);
        final ws = await workspaceFor(container, reopened);

        ws.upsertNote(
          id: ws.newRecordId(),
          text: 'запис поверх мертвої occupancy',
          now: DateTime.fromMillisecondsSinceEpoch(2),
        );
        expect(
          await ws.commit(),
          isNotNull,
          reason:
              'the design promises spaces keep working over their own blocks — '
              'a dead bitmap must not turn into "cannot commit"',
        );

        for (final index in [g0, g1]) {
          expect(
            await container.readBlock(index),
            before[index],
            reason:
                'block $index changed: the all-free lie reached the disk, '
                'which is the exact destruction R-7 forbids',
          );
        }
      },
    );
  });

  // The commit order: ledger, then chain, then root. An interruption may leak
  // capacity; it may never leave granted blocks marked free, because free is
  // what licenses another space onto them.

  // One rotten bitmap block may cost nothing but itself. With two different
  // generations on disk, losing the newer one handed the reader the older
  // reserve — authentic, parseable, and still listing every block the last save
  // gave away.

  group('losing one bitmap block never brings back an older reserve '
      '', () {
    Future<List<int>> reserved(ContainerFile container) async {
      final key = await occupancyKey();
      try {
        final occ = (await store.load(
          container: container,
          occupancyKey: key,
        ))!;
        return <int>[
          for (final run in occ.ledger.runs)
            for (var i = run.start; i < run.start + run.count; i++) i,
        ];
      } finally {
        key.dispose();
      }
    }

    Future<int> liveGeneration(ContainerFile container) async {
      final key = await occupancyKey();
      try {
        return (await store.load(
          container: container,
          occupancyKey: key,
        ))!.bitmap.generation;
      } finally {
        key.dispose();
      }
    }

    test(
      timeout: timeout,
      'a save torn between its two slots leaves the new reserve '
      'readable, and the space at its old generation',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        final space = await createSpace(container, 'між слотами');
        addTearDown(space.dispose);
        final genBefore = await liveGeneration(container);

        final failing = _FailsMidPlan(container, failAfterWrites: 1);
        final doomed = await workspaceFor(failing, space);
        doomed.upsertNote(
          id: doomed.newRecordId(),
          text: 'не переживе',
          now: DateTime.fromMillisecondsSinceEpoch(1),
        );
        expect(await doomed.commit(), isNull);
        expect(failing.writes, 1, reason: 'the premise did not hold');

        expect(
          await liveGeneration(container),
          genBefore + 1,
          reason:
              'the slot that landed carries the newer reserve, and the '
              'newer reserve is the one to believe',
        );
        final reopened = await reopen(container, 'між слотами');
        addTearDown(reopened.dispose);
        final notes = (await workspaceFor(
          container,
          reopened,
        )).contentRecords.whereType<NoteRecord>();
        expect(notes, isEmpty);
      },
    );

    for (final rotten in const ['the newer', 'the older']) {
      test(
        timeout: timeout,
        '$rotten slot rots after a space is created: none of its blocks '
        'is free again, and the next space does not land on it',
        () async {
          final container = await newContainer(blocks: 96);
          addTearDown(container.close);

          final before = (await reserved(container)).toSet();
          final a = await createSpace(container, 'перший простір');
          addTearDown(a.dispose);
          final after = (await reserved(container)).toSet();
          final claimed = before.difference(after);
          expect(
            claimed,
            isNotEmpty,
            reason:
                'the premise of this test did not hold: creation claimed '
                'nothing',
          );

          // The slot the last save targeted is `generation mod 2`; that is the
          // newer one under the old alternation and one of two equals now.
          final live = await liveGeneration(container);
          final slot = rotten == 'the newer' ? live % 2 : (live + 1) % 2;
          final index = container.geometry.bitmapBlock(slot);
          final mutated = Uint8List.fromList(await container.readBlock(index));
          mutated[mutated.length - 1] ^= 0xFF; // The tag — open() returns null
          await container.writeBlock(index, mutated);
          await container.flush();

          final now = (await reserved(container)).toSet();
          expect(
            now.intersection(claimed),
            isEmpty,
            reason:
                'blocks the first space owns are back in the reserve: '
                'every other space is licensed to overwrite them',
          );

          // The consequence, not only the premise: a second space takes its grant
          // from whatever the reserve now says, and the first space must still
          // open and walk its chain afterwards.
          final b = await createSpace(
            container,
            await creatableSecret(container, 'другий простір'),
          );
          addTearDown(b.dispose);
          final reopened = await reopen(container, 'перший простір');
          addTearDown(reopened.dispose);
          await workspaceFor(container, reopened);
        },
      );
    }
  });

  // The reserve's shape must not count spaces.

  group('the reserve does not count spaces by its shape', () {
    test(
      timeout: timeout,
      'holes ahead of the frontier are not the roots: a reader with '
      'bits and reserve sees grants scattered like them',
      () async {
        final container = await newContainer(blocks: 512);
        addTearDown(container.close);
        const spaces = 3;
        for (var i = 0; i < spaces; i++) {
          final s = await createSpace(container, 'простір номер $i');
          s.dispose();
        }

        final key = await occupancyKey();
        final Occupancy occ;
        try {
          occ = (await store.load(container: container, occupancyKey: key))!;
        } finally {
          key.dispose();
        }
        final bitmap = occ.bitmap;
        var frontier = 0;
        while (!bitmap.isReserved(frontier)) {
          frontier++;
        }
        final holes = <int>[
          for (var i = frontier + 1; i < bitmap.bitCount; i++)
            if (bitmap.isOccupied(i) && !bitmap.isReserved(i)) i,
        ];

        expect(
          holes.length,
          greaterThan(2 * spaces + 10),
          reason:
              'the removed blocks ahead of the frontier are only the '
              'roots: a reader of the bitmap counts ${holes.length} / 2 spaces '
              '',
        );
      },
    );
  });

  group('the ledger lands before the bytes it licenses', () {
    test(
      timeout: timeout,
      'a session killed on its very first write has already spent the '
      'reserve',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        final space = await createSpace(container, 'порядок');
        addTearDown(space.dispose);

        var genBefore = -1;
        var blocksBefore = -1;
        final key = await occupancyKey();
        try {
          final live = (await store.load(
            container: container,
            occupancyKey: key,
          ))!;
          genBefore = live.bitmap.generation;
          blocksBefore = live.ledger.availableBlocks;
        } finally {
          key.dispose();
        }

        final failing = _FailsMidPlan(container, failAfterWrites: 2);
        final doomed = await workspaceFor(failing, space);
        doomed.upsertNote(
          id: doomed.newRecordId(),
          text: 'це не переживе',
          now: DateTime.fromMillisecondsSinceEpoch(2),
        );
        expect(await doomed.commit(), isNull);
        expect(
          failing.writes,
          2,
          reason:
              'the interruption must land exactly between the ledger and '
              'the chain',
        );

        // The one write that survived was the ledger: its generation advanced
        // though not one chain byte did. Under the previous order this same
        // failure left the reserve untouched instead.
        final key2 = await occupancyKey();
        try {
          final live = (await store.load(
            container: container,
            occupancyKey: key2,
          ))!;
          expect(
            live.bitmap.generation,
            genBefore + 1,
            reason: 'the reserve is the FIRST write of a commit',
          );
          expect(
            live.ledger.availableBlocks,
            lessThanOrEqualTo(blocksBefore),
            reason: 'an interruption may spend capacity, never invent it',
          );
        } finally {
          key2.dispose();
        }

        final reopened = await reopen(container, 'порядок');
        addTearDown(reopened.dispose);
        final notes = (await workspaceFor(
          container,
          reopened,
        )).contentRecords.whereType<NoteRecord>().toList();
        expect(notes, isEmpty);
      },
    );

    test(
      timeout: timeout,
      'a creation killed after its first write leaves the space absent '
      'and the reserve spent',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        final alpha = await createSpace(container, 'альфа');
        addTearDown(alpha.dispose);

        var genBefore = -1;
        var blocksBefore = -1;
        final key = await occupancyKey();
        try {
          final live = (await store.load(
            container: container,
            occupancyKey: key,
          ))!;
          genBefore = live.bitmap.generation;
          blocksBefore = live.ledger.availableBlocks;
        } finally {
          key.dispose();
        }

        // The creation must be able to reach its first write.
        final beta = await creatableSecret(container, 'бета');

        final failing = _FailsMidPlan(container, failAfterWrites: 2);
        final secret = secretOf(beta);
        final occKey = await occupancyKey();
        OpenedSpace? created;
        try {
          created = await creatorOf(
            openerOf(),
          ).create(container: failing, secret: secret, occupancyKey: occKey);
        } finally {
          secret.dispose();
          occKey.dispose();
        }
        expect(created, isNull);
        expect(
          failing.writes,
          2,
          reason:
              'the interruption must land exactly between the ledger and '
              'the chain',
        );

        final key2 = await occupancyKey();
        try {
          final live = (await store.load(
            container: container,
            occupancyKey: key2,
          ))!;
          expect(live.bitmap.generation, genBefore + 1);
          expect(
            live.ledger.availableBlocks,
            lessThan(blocksBefore),
            reason:
                'the claim and both root slots left the reserve before any '
                'chain byte was written',
          );
        } finally {
          key2.dispose();
        }

        final ghost = secretOf(beta);
        try {
          expect(
            await openerOf().open(container: container, secret: ghost),
            isNull,
          );
        } finally {
          ghost.dispose();
        }

        final reopened = await reopen(container, 'альфа');
        addTearDown(reopened.dispose);
      },
    );
  });

  // exactly at the boundary

  group('audio chunks coalesce into full extent blocks', () {
    Uint8List pattern(int length) => Uint8List.fromList(
      List<int>.generate(length, (i) => (i * 31 + (i >> 8)) & 0xFF),
    );
    final csdTwo = Uint8List.fromList(<int>[0x12, 0x08]);

    /// Runs one recording through the sink, commits, reopens, and returns the
    /// byte stream next to the reopened record. The readback assertion lives
    /// here because every count below is worthless if the coalescing changed
    /// what comes back.
    Future<(Uint8List, AudioRecord)> roundTrip({
      required List<Uint8List> chunks,
      required String secret,
    }) async {
      final container = await newContainer(blocks: 96);
      addTearDown(container.close);
      final open = await createSpace(container, secret);
      final ws = await workspaceFor(container, open);
      final sink = ws.beginAudio(id: ws.newRecordId(), now: DateTime(1));
      for (final chunk in chunks) {
        expect(sink.append(chunk), isTrue);
      }
      expect(sink.isHealthy, isTrue);
      expect(
        sink.finish(
          durationMs: 1,
          codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
        ),
        isTrue,
      );
      expect(await ws.commit(), isNotNull);
      open.dispose();

      final again = await reopen(container, secret);
      addTearDown(again.dispose);
      final reread = await workspaceFor(container, again);
      final audio = reread.contentRecords.whereType<AudioRecord>().single;
      final whole = BytesBuilder();
      for (final c in chunks) {
        whole.add(c);
      }
      expect(await reread.readObject(audio), whole.takeBytes());
      return (whole.takeBytes(), audio);
    }

    /// Every extent block the finished recording consumed.
    int blockCount(AudioRecord record) =>
        record.extents.fold<int>(0, (sum, e) => sum + e.blocks);

    test(
      timeout: timeout,
      'the constant the buffer is built from is payload − header',
      () {
        expect(payloadBytes, blockBytes - nonceBytes - tagBytes);
        expect(maxBodyBytes, payloadBytes - 8);
        expect(maxBodyBytes, 65488);
      },
    );

    test(
      timeout: timeout,
      '350 chunks × 187 B = 65 450 B → exactly ONE extent block',
      () async {
        final (_, audio) = await roundTrip(
          chunks: List<Uint8List>.generate(350, (_) => pattern(187)),
          secret: 'злиття',
        );
        expect(
          blockCount(audio),
          1,
          reason:
              'per-chunk sealing here would give 350 extents — the ≈70-minute '
              'figure the format claims for AAC 64 kbit/s is true only '
              'when blocks fill',
        );
      },
    );

    test(
      timeout: timeout,
      '+1 chunk crosses the boundary → exactly TWO',
      () async {
        final (_, audio) = await roundTrip(
          chunks: <Uint8List>[
            ...List<Uint8List>.generate(350, (_) => pattern(187)),
            pattern(187),
          ],
          secret: 'два блоки',
        );
        expect(blockCount(audio), 2);
      },
    );

    test(
      timeout: timeout,
      'exactly maxBodyBytes in one chunk → still exactly one block',
      () async {
        final (_, audio) = await roundTrip(
          chunks: <Uint8List>[pattern(maxBodyBytes)],
          secret: 'рівно межа',
        );
        expect(blockCount(audio), 1);
      },
    );

    test(
      timeout: timeout,
      'a single chunk larger than maxBodyBytes splits correctly',
      () async {
        // Three bodies and a remainder: the per-flush behaviour must not depend
        // on how the bytes were framed into chunks.
        final (_, audio) = await roundTrip(
          chunks: <Uint8List>[pattern(maxBodyBytes * 3 + 1234)],
          secret: 'розкол',
        );
        expect(blockCount(audio), 4);
      },
    );

    test(
      timeout: timeout,
      'a refusal at the first boundary flush fails the recording quietly, '
      'and the commit still succeeds',
      () async {
        // Extent payloads only: the chain and the root seal through the same
        // writer on purpose, so a breakage scoped any wider could not answer
        // "does the commit survive?" without answering it for the wrong reason.
        final breaker = _ExtentSealBreaker(codec: codec, locator: locator)
          ..breakExtents = true;
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'тиха відмова');
        addTearDown(space.dispose);
        final ws = await workspacesOf(
          sealWriter: breaker,
        ).open(container: container, space: space, occupancyKey: occupancyKey);
        expect(ws, isNotNull);

        // The buffer fills only once more than maxBodyBytes has arrived, so this
        // single append is where the first boundary flush happens — and where the
        // failure must latch.
        final sink = ws!.beginAudio(id: ws.newRecordId(), now: DateTime(1));
        expect(sink.append(pattern(maxBodyBytes + 7)), isFalse);
        expect(sink.isHealthy, isFalse);
        // Latched: later chunks neither throw nor resurrect it.
        expect(sink.append(pattern(64)), isFalse);
        expect(
          sink.finish(
            durationMs: 1,
            codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
          ),
          isFalse,
          reason: 'no record may name a half-placed recording',
        );
        expect(ws.contentRecords.whereType<AudioRecord>(), isEmpty);
        expect(
          await ws.commit(),
          isNotNull,
          reason:
              'the already-sealed extent is ballast — owned, unnamed, and '
              'no reason to lose the session that holds everything else',
        );
      },
    );

    test(
      timeout: timeout,
      'a refusal only at the finish flush keeps appends healthy and still '
      'records nothing',
      () async {
        final breaker = _ExtentSealBreaker(codec: codec, locator: locator);
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'фінальний зрив');
        addTearDown(space.dispose);
        final ws = await workspacesOf(
          sealWriter: breaker,
        ).open(container: container, space: space, occupancyKey: occupancyKey);
        expect(ws, isNotNull);
        final sink = ws!.beginAudio(id: ws.newRecordId(), now: DateTime(1));
        expect(sink.append(pattern(4096)), isTrue);
        expect(sink.isHealthy, isTrue);
        breaker.breakExtents = true;
        expect(sink.finish(durationMs: 1, codecConfig: csdTwo), isFalse);
        expect(ws.contentRecords.whereType<AudioRecord>(), isEmpty);
        expect(
          await ws.commit(),
          isNotNull,
          reason:
              'the partial remainder never sealed, no record was ever '
              'added, so the session itself stands',
        );
      },
    );

    test(
      timeout: timeout,
      'unmodifiable-view chunks are accepted across a boundary',
      () async {
        final (_, audio) = await roundTrip(
          chunks: List<Uint8List>.generate(
            3,
            (_) => pattern(30000),
          ).map((c) => c.asUnmodifiableView()).toList(),
          secret: 'канальний вигляд',
        );
        expect(blockCount(audio), 2);
      },
    );
  });

  group('a capture refused for room costs that capture alone', () {
    Uint8List pattern(int length) => Uint8List.fromList(
      List<int>.generate(length, (i) => (i * 37 + (i >> 7)) & 0xFF),
    );

    /// Blocks whose bytes differ between two images of the same container.
    Set<int> changedBlocks(Uint8List before, Uint8List after) {
      final geometry = ContainerGeometry(sizeBytes: before.length);
      final changed = <int>{};
      for (var i = 0; i < geometry.totalBlocks; i++) {
        final start = geometry.offsetOf(i);
        for (var b = 0; b < blockBytes; b++) {
          if (before[start + b] != after[start + b]) {
            changed.add(i);
            break;
          }
        }
      }
      return changed;
    }

    /// Photographs into [ws] until one is refused.
    int fillUntilRefused(SpaceWorkspace ws, {int cap = 400}) {
      var kept = 0;
      for (var i = 0; i < cap; i++) {
        final stored = ws.addPhoto(
          id: ws.newRecordId(),
          width: 64,
          height: 64,
          jpeg: pattern(maxBodyBytes * 2 + 11),
          now: DateTime.fromMillisecondsSinceEpoch(1700000000000 + i),
        );
        if (!stored) return kept;
        kept++;
      }
      fail('the fixture never reached the wall in $cap photographs');
    }

    test(
      timeout: timeout,
      'the session commits, and the work before the refusal survives '
      'leave → reopen',
      () async {
        final container = await newContainer(blocks: 64);
        addTearDown(container.close);
        final space = await createSpace(container, 'вичерпання');
        final ws = await workspaceFor(container, space);

        final noteId = ws.newRecordId();
        expect(
          ws.upsertNote(
            id: noteId,
            text: 'нотатка, написана до стіни',
            now: DateTime.fromMillisecondsSinceEpoch(1700000000000),
          ),
          isTrue,
        );

        final kept = fillUntilRefused(ws);

        expect(
          await ws.commit(),
          isNotNull,
          reason:
              'a refusal costs the capture; it may not cost the sitting. The '
              'chain must already have its blocks by the time media can take '
              'the last one',
        );
        space.dispose();

        final again = await reopen(container, 'вичерпання');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again);

        expect(
          reread.contentRecords.whereType<NoteRecord>().single.text,
          'нотатка, написана до стіни',
        );
        expect(
          reread.contentRecords.whereType<PhotoRecord>().length,
          kept,
          reason: 'every photograph taken before the wall is still there',
        );
      },
    );

    test(
      timeout: timeout,
      'a session that refused a photograph writes exactly what the same '
      'session without the refusal writes [test kind 3]',
      () async {
        // Two runs over the same bytes. The container is copied after the space
        // is created, so both sessions see the identical salt, the identical root
        // positions and the identical ownership.
        final file = File('${tmp.path}/refused.bin');
        final key = await occupancyKey();
        final container = await initialisedContainer(
          file: file,
          allocator: allocator,
          codec: codec,
          store: store,
          occupancyKey: key,
          blocks: 64,
        );
        key.dispose();
        const secret = 'та сама форма';
        final space = await createSpace(container, secret);
        space.dispose();
        await container.flush();
        await container.close();

        final image = await file.readAsBytes();
        final twin = File('${tmp.path}/refused-twin.bin');
        await twin.writeAsBytes(image);

        /// Runs one session and returns what it kept and what it changed.
        Future<(int, Set<int>)> session(File on, {int? limit}) async {
          final open = await ContainerFile.openWrite(on);
          final space = await reopen(open, secret);
          final ws = await workspaceFor(
            open,
            space,
            plannerSeed: 7,
            grantSeed: 11,
          );
          var kept = 0;
          for (var i = 0; i < 400; i++) {
            if (limit != null && kept == limit) break;
            final stored = ws.addPhoto(
              id: ws.newRecordId(),
              width: 64,
              height: 64,
              jpeg: pattern(maxBodyBytes * 2 + 11),
              now: DateTime.fromMillisecondsSinceEpoch(1700000000000 + i),
            );
            if (!stored) break;
            kept++;
          }
          expect(await ws.commit(), isNotNull);
          space.dispose();
          await open.flush();
          await open.close();
          return (kept, changedBlocks(image, await on.readAsBytes()));
        }

        final (kept, refused) = await session(file);
        final (keptAgain, short) = await session(twin, limit: kept);

        expect(
          keptAgain,
          kept,
          reason: 'the premise: the same work both times',
        );
        expect(
          short.length,
          refused.length,
          reason:
              'the refusal is not allowed to show on disk. A reserved '
              'block that went unused is noise-filled exactly as the spare '
              'block always was, and a session one block off its level is the '
              'activity signal the quantisation exists to remove',
        );
      },
    );

    test(
      timeout: timeout,
      'past the wall a note is refused rather than taken, and the '
      'session still commits',
      () async {
        // The bound, asserted where it can be seen. The reservation holds room
        // for one more record than the stream carries, so the first note after
        // the wall still fits — that is the guarantee, not an accident — and the
        // next one does not, and says so.
        final container = await newContainer(blocks: 64);
        addTearDown(container.close);
        final space = await createSpace(container, 'нотатка об стіну');
        final ws = await workspaceFor(container, space);

        expect(
          ws.upsertNote(
            id: ws.newRecordId(),
            text: 'перша',
            now: DateTime.fromMillisecondsSinceEpoch(1700000000000),
          ),
          isTrue,
        );
        fillUntilRefused(ws);

        // Half a block each, so every second note costs the chain a block. Short
        // notes would pass this test for a reason that has nothing to do with the
        // reservation: a thousand of them fit in the spare block the chain has
        // always carried.
        final long = 'я' * 16000;
        var notes = 1;
        var refused = false;
        for (var i = 0; i < 200 && !refused; i++) {
          refused = !ws.upsertNote(
            id: ws.newRecordId(),
            text: long,
            now: DateTime.fromMillisecondsSinceEpoch(1700000001000 + i),
          );
          if (!refused) notes++;
        }
        expect(
          refused,
          isTrue,
          reason:
              'the wall is a wall for records too — a stream that can grow '
              'without bound past it is a commit waiting to fail',
        );

        expect(await ws.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'нотатка об стіну');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again);
        expect(
          reread.contentRecords.whereType<NoteRecord>().length,
          notes,
          reason: 'every note that was accepted is on the disk',
        );
      },
    );

    test(
      timeout: timeout,
      'the refusal is still a refusal — nothing is stored for it',
      () async {
        final container = await newContainer(blocks: 64);
        addTearDown(container.close);
        final space = await createSpace(container, 'відмова лишається');
        addTearDown(space.dispose);
        final ws = await workspaceFor(container, space);

        final kept = fillUntilRefused(ws);
        expect(
          ws.contentRecords.whereType<PhotoRecord>().length,
          kept,
          reason:
              'the negative control: a refused capture must not appear as a '
              'record. A reservation that made every capture succeed would '
              'pass the test above and be a worse defect than the one it fixes',
        );
      },
    );
  });

  group('a space claims one portion at open when its stock is short '
      '', () {
    /// What the disk says the space owns, read back through a real open.
    Future<int> ownedOnDisk(ContainerFile container, String secret) async {
      final space = await reopen(container, secret);
      final owned = space.root.ownedBlocks;
      space.dispose();
      return owned;
    }

    test(
      timeout: timeout,
      'a stock below one portion claims exactly one, and a stock above it '
      'claims nothing',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        const secret = 'порція на відкритті';
        final space = await createSpace(container, secret);
        space.dispose();
        final before = await ownedOnDisk(container, secret);

        // A portion larger than anything this space can hold, so the condition
        // under test is the one that fires. The band is seeded, so what is
        // claimed is a number this test can name rather than a range.
        final short = await reopen(container, secret);
        final ws = await workspaceFor(
          container,
          short,
          grantMin: 30,
          grantMax: 31,
          grantSeed: 5,
        );
        expect(await ws.commit(), isNotNull);
        short.dispose();
        final afterTopUp = await ownedOnDisk(container, secret);

        expect(
          afterTopUp - before,
          inInclusiveRange(30, 31),
          reason:
              'one portion — GRANT_MIN plus the random band — claimed at open, '
              'before the user had done anything. Asserted on the disk: the '
              'root the swap wrote is what a stranger with the secret reads',
        );

        final rich = await reopen(container, secret);
        final ws2 = await workspaceFor(
          container,
          rich,
          grantMin: 1,
          grantMax: 2,
          grantSeed: 5,
        );
        expect(await ws2.commit(), isNotNull);
        rich.dispose();

        expect(
          await ownedOnDisk(container, secret),
          afterTopUp,
          reason:
              'a space that already holds a portion claims nothing — otherwise '
              'the lightest user pays a portion on every opening for doing '
              'nothing, which is the worst available place for the cost',
        );
      },
    );

    test(
      timeout: timeout,
      'the top-up leaves the session its need-triggered grant '
      '',
      () async {
        // The rewording, asserted where it can fail: at most one need-triggered
        // grant per session.
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'порція і грант');
        addTearDown(space.dispose);
        final ws = await workspaceFor(
          container,
          space,
          grantMin: 12,
          grantMax: 13,
          grantSeed: 9,
        );

        // Enough photographs to exhaust the topped-up stock and force the
        // session's own grant. If the grant had been spent at open, the wall
        // arrives sooner and the count below is smaller.
        var kept = 0;
        for (var i = 0; i < 400; i++) {
          final stored = ws.addPhoto(
            id: ws.newRecordId(),
            width: 16,
            height: 16,
            jpeg: Uint8List(maxBodyBytes),
            now: DateTime.fromMillisecondsSinceEpoch(1700000000000 + i),
          );
          if (!stored) break;
          kept++;
        }
        expect(
          kept,
          greaterThan(13),
          reason:
              'more blocks than one portion means a second claim happened — '
              'the top-up at open and the session\'s own grant, which is the '
              'whole of the rewording',
        );
        expect(await ws.commit(), isNotNull);
      },
    );

    test(
      timeout: timeout,
      'a session that topped up writes what a session that did not '
      'writes [test kind 3]',
      () async {
        // Only the portion size differs, which is the one thing under test.
        final file = File('${tmp.path}/portion.bin');
        final key = await occupancyKey();
        final container = await initialisedContainer(
          file: file,
          allocator: allocator,
          codec: codec,
          store: store,
          occupancyKey: key,
          blocks: 96,
        );
        key.dispose();
        const secret = 'форма з порцією';
        final space = await createSpace(container, secret);
        space.dispose();
        await container.flush();
        await container.close();

        final image = await file.readAsBytes();
        final twin = File('${tmp.path}/portion-twin.bin');
        await twin.writeAsBytes(image);

        Future<Set<int>> session(File on, {required bool topsUp}) async {
          final open = await ContainerFile.openWrite(on);
          final space = await reopen(open, secret);
          final ws = await workspaceFor(
            open,
            space,
            plannerSeed: 3,
            grantSeed: 4,
            grantMin: topsUp ? 30 : 1,
            grantMax: topsUp ? 31 : 2,
          );
          expect(
            ws.upsertNote(
              id: ws.newRecordId(),
              text: 'однакова робота',
              now: DateTime.fromMillisecondsSinceEpoch(1700000000000),
            ),
            isTrue,
          );
          expect(await ws.commit(), isNotNull);
          space.dispose();
          await open.flush();
          await open.close();
          return changedBlocksOf(image, await on.readAsBytes());
        }

        final withTopUp = await session(file, topsUp: true);
        final without = await session(twin, topsUp: false);

        expect(
          withTopUp.length,
          without.length,
          reason:
              'the occupancy block is written every session either way, '
              'and the portion changes the ledger rather than the plan — a '
              'session that claimed one must not be a bigger session on disk',
        );
      },
    );
  });

  group('a recording is cut into segments on frame boundaries', () {
    /// An ADTS stream of [bytes] or more, in frames of varying length.
    Uint8List adtsOfAtLeast(int bytes) {
      final out = BytesBuilder();
      var i = 0;
      while (out.length < bytes) {
        out.add(
          adtsFrame(
            profile: 1,
            frequencyIndex: 4,
            channelConfiguration: 1,
            payload: Uint8List(180 + (i * 53) % 120)..fillRange(0, 1, i & 0xFF),
          ),
        );
        i++;
      }
      return out.toBytes();
    }

    /// Feeds [stream] to a sink in chunks, the way the bridge delivers it.
    void appendInChunks(AudioSink sink, Uint8List stream, {int frames = 32}) {
      var offset = 0;
      while (offset < stream.length) {
        var take = 0;
        for (var i = 0; i < frames && offset + take < stream.length; i++) {
          take += readAdtsFrameLength(stream, offset + take);
        }
        sink.append(Uint8List.sublistView(stream, offset, offset + take));
        offset += take;
      }
    }

    test(
      timeout: timeout,
      'a recording past the cap becomes two records, and they join back '
      'into the same stream [test kind 1]',
      () async {
        // Big enough to cross one cap and no bigger: `audioSegmentBytes` is ≈
        // 4.98 MB, and the container has to hold it twice over plus the space's
        // own blocks.
        final container = await newContainer(blocks: 400);
        addTearDown(container.close);
        final space = await createSpace(container, 'сегменти');
        final ws = await workspaceFor(container, space, base: 512);

        final stream = adtsOfAtLeast((audioSegmentBytes * 1.4).round());
        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(1700000000000),
        );
        appendInChunks(sink, stream);
        expect(
          sink.finish(
            durationMs: 900000,
            codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
          ),
          isTrue,
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'сегменти');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again, base: 512);
        final records = reread.contentRecords.whereType<AudioRecord>().toList()
          ..sort((a, b) => a.created.compareTo(b.created));

        expect(
          records,
          hasLength(2),
          reason:
              'one cap crossed is one cut: the user pressed nothing and the '
              'recording continued into a second record',
        );

        final joined = BytesBuilder();
        for (final record in records) {
          final bytes = await reread.readObject(record);
          expect(bytes, isNotNull);
          expect(
            parseAdts(bytes!),
            isNotNull,
            reason:
                'every segment is a whole ADTS stream on its own — a cut on a '
                'byte count would truncate a frame and undo the framing, and this '
                'is the assertion that can see it',
          );
          joined.add(bytes);
        }
        expect(
          joined.takeBytes(),
          stream,
          reason: 'the segments concatenate to exactly what was recorded',
        );

        expect(
          records.first.durationMs + records.last.durationMs,
          900000,
          reason:
              "the encoder's total is preserved: the cut segment takes what its "
              'own frames say, and the last takes the remainder — so the sum is '
              'still the number the encoder measured',
        );
        expect(
          records.first.durationMs,
          greaterThan(0),
          reason: 'a segment with no length would be a row nobody can read',
        );
      },
    );

    test(
      timeout: timeout,
      'chunks that straddle frames are still cut on a boundary',
      () async {
        // The bridge delivers whole frames; this sink may not assume it. Fed in
        // fixed-size byte chunks, a cut taken at the cap without asking the
        // scanner lands in the middle of a frame.
        final container = await newContainer(blocks: 400);
        addTearDown(container.close);
        final space = await createSpace(container, 'рвані чанки');
        final ws = await workspaceFor(container, space, base: 512);

        final stream = adtsOfAtLeast((audioSegmentBytes * 1.3).round());
        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(1700000000000),
        );
        // 5000 is not a multiple of any frame length in the fixture, so every
        // chunk boundary falls inside a frame.
        for (var offset = 0; offset < stream.length; offset += 5000) {
          final end = offset + 5000 < stream.length
              ? offset + 5000
              : stream.length;
          expect(
            sink.append(Uint8List.sublistView(stream, offset, end)),
            isTrue,
          );
        }
        expect(
          sink.finish(
            durationMs: 800000,
            codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
          ),
          isTrue,
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'рвані чанки');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again, base: 512);
        final records = reread.contentRecords.whereType<AudioRecord>().toList()
          ..sort((a, b) => a.created.compareTo(b.created));
        expect(records, hasLength(2));
        for (final record in records) {
          expect(
            parseAdts((await reread.readObject(record))!),
            isNotNull,
            reason: 'the cut waited for the frame to finish',
          );
        }
      },
    );

    test(
      timeout: timeout,
      'the reservation takes what the space has, and takes it once '
      '',
      () async {
        // The mechanism, where a test can read it: `reserveSegment` returns how
        // many blocks are held.
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'резерв сегмента');
        addTearDown(space.dispose);
        final ws = await workspaceFor(container, space);

        final held = ws.reserveSegment(audioSegmentBlocks);
        expect(
          held,
          greaterThan(0),
          reason: 'a space with room holds some of the segment ahead of time',
        );
        expect(
          held,
          lessThanOrEqualTo(audioSegmentBlocks),
          reason: 'and never more than one segment',
        );
        expect(
          ws.reserveSegment(audioSegmentBlocks),
          held,
          reason:
              'asking twice for the same segment holds it once — a second claim '
              "would be the session summing what it took, which is the "
              'whole subject',
        );
        ws.releaseSegmentReserve();
        expect(await ws.commit(), isNotNull);
      },
    );

    test(
      timeout: timeout,
      'a mid-frame cut is refused by the same check — the negative '
      'control',
      () {
        // The half that makes the assertion above mean something. If `parseAdts`
        // accepted anything, every segment would "be a whole stream" and the test
        // would be measuring nothing.
        final stream = adtsOfAtLeast(4000);
        expect(parseAdts(stream), isNotNull, reason: 'the premise');
        expect(
          parseAdts(Uint8List.sublistView(stream, 0, stream.length - 3)),
          isNull,
          reason:
              'a stream ending mid-frame is exactly what a byte-count cut '
              'produces, and it must not parse',
        );
      },
    );

    test(
      timeout: timeout,
      "the segment's unused tail comes back to the space",
      () async {
        // A second capture that only fits if the tail came back. The recording
        // reserves a whole segment and uses two blocks of it; the photograph
        // afterwards is larger than what would be left if the rest were still
        // held.
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'хвіст резерву');
        addTearDown(space.dispose);
        final ws = await workspaceFor(container, space);

        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(1700000000000),
        );
        final short = adtsOfAtLeast(maxBodyBytes);
        appendInChunks(sink, short);
        expect(
          sink.finish(
            durationMs: 1000,
            codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
          ),
          isTrue,
        );

        expect(
          ws.addPhoto(
            id: ws.newRecordId(),
            width: 64,
            height: 64,
            jpeg: Uint8List(maxBodyBytes * 3),
            now: DateTime.fromMillisecondsSinceEpoch(1700000001000),
          ),
          isTrue,
          reason:
              'the blocks the recording reserved and did not use are the '
              "space's again — held, they would be owned, empty and unusable "
              'for the rest of the sitting',
        );
        expect(await ws.commit(), isNotNull);
      },
    );

    test(
      timeout: timeout,
      'a recording that runs out of room ends at the last completed '
      'segment',
      () async {
        // The space cannot hold two segments. What must survive is everything the
        // cut already turned into a record.
        final container = await newContainer(blocks: 200);
        addTearDown(container.close);
        final space = await createSpace(container, 'кінець місця');
        final ws = await workspaceFor(container, space, base: 512);

        final stream = adtsOfAtLeast(audioSegmentBytes * 3);
        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(1700000000000),
        );
        appendInChunks(sink, stream);
        sink.finish(
          durationMs: 1800000,
          codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
        );

        final stored = ws.contentRecords.whereType<AudioRecord>().length;
        expect(
          stored,
          greaterThanOrEqualTo(1),
          reason: 'the segments completed before the wall are records already',
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        final again = await reopen(container, 'кінець місця');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again, base: 512);
        expect(
          reread.contentRecords.whereType<AudioRecord>().length,
          stored,
          reason:
              'and they survive leave → reopen, which is where the user '
              'would find out otherwise',
        );
      },
    );
  });

  group('nothing writes into a session whose commit has begun', () {
    final csd = Uint8List.fromList(<int>[0x12, 0x08]);

    test(
      timeout: timeout,
      'a finish with bytes still buffered adds nothing and seals nothing',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'пізно');
        final ws = await workspaceFor(container, space);
        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(3000),
        );
        expect(sink.append(Uint8List(maxBodyBytes + 5000)), isTrue);

        final before = ws.contentRecords.length;
        final committing = ws.commit();
        final stock = ws.freeStock;
        expect(
          sink.finish(durationMs: 4000, codecConfig: csd),
          isFalse,
          reason: 'the commit had begun; this record is one it may not contain',
        );
        expect(ws.contentRecords.length, before);
        expect(
          ws.freeStock,
          stock,
          reason:
              'releasing the segment reserve is a change to the allocation the '
              'commit is shaping',
        );
        expect(await committing, isNotNull, reason: 'the sitting still saves');
        space.dispose();

        final again = await reopen(container, 'пізно');
        addTearDown(again.dispose);
        final reread = await workspaceFor(container, again);
        expect(reread.contentRecords.whereType<AudioRecord>(), isEmpty);
      },
    );

    test(
      timeout: timeout,
      'a finish with nothing left to seal still adds no record',
      () async {
        // The case `_writeExtents`'s own guard cannot see: the last block was
        // sealed before the commit, so the finish goes straight to the list.
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'пізно');
        final ws = await workspaceFor(container, space);
        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(3000),
        );
        expect(sink.append(Uint8List(maxBodyBytes)), isTrue);

        final before = ws.contentRecords.length;
        final committing = ws.commit();
        expect(sink.finish(durationMs: 4000, codecConfig: csd), isFalse);
        expect(ws.contentRecords.length, before);
        expect(await committing, isNotNull);
        space.dispose();
      },
    );

    test(
      timeout: timeout,
      'a chunk after the commit began is refused, not sealed',
      () async {
        final container = await newContainer(blocks: 96);
        addTearDown(container.close);
        final space = await createSpace(container, 'пізно');
        final ws = await workspaceFor(container, space);
        final sink = ws.beginAudio(
          id: ws.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(3000),
        );
        expect(sink.append(Uint8List(100)), isTrue);

        final committing = ws.commit();
        final stock = ws.freeStock;
        expect(sink.append(Uint8List(maxBodyBytes)), isFalse);
        expect(ws.freeStock, stock, reason: 'no block was taken for it');
        expect(await committing, isNotNull);
        space.dispose();
      },
    );
  });

  group('a duress secret follows the space it opens', () {
    const everyday = 'щоденний секрет';

    /// The secret is chosen per fixture, not fixed. The salt is fresh, so a
    /// fixed secret's eight probe slots can all be taken.
    const duressBase = 'аварійний секрет';
    var duress = duressBase;
    setUp(() => duress = duressBase);

    DuressSecrets duressOf({Future<void> Function()? onBurn}) => DuressSecrets(
      opener: openerOf(onBurn: onBurn),
      locator: locator,
      writer: writer,
      budget: Duration.zero,
      sleep: (_) async {},
    );

    /// Returns the position the root was claimed at, or `null` if the add was
    /// refused.
    Future<int?> addDuress(
      ContainerFile container, {
      String? secret,
      String onto = everyday,
      Future<void> Function()? onBurn,
    }) async {
      final space = await reopen(container, onto);
      try {
        final ws = await workspaceFor(container, space);
        final key = secretOf(secret ?? duress);
        final added = await duressOf(
          onBurn: onBurn,
        ).add(workspace: ws, duressSecret: key);
        key.dispose();
        final at = added ? ws.claimedDuressSlots.single : null;
        expect(await ws.commit(), isNotNull);
        return at;
      } finally {
        space.dispose();
      }
    }

    /// Adds a duress secret onto [everyday] that must take, and returns its
    /// slot.
    Future<void> chooseDuress(
      ContainerFile container,
      SpaceWorkspace ws,
      OpenedSpace space,
    ) async {
      final check = RootPreflight(
        crypto: crypto,
        allocator: allocator,
        kekDeriver: kekDeriver(),
        locator: locator,
      );
      duress = await RootPreflight.choose(
        duressBase,
        (secret) async => RootPreflight.duressAddPossible(
          await check.chains(
            container: container,
            secret: secret,
            hardware: space.hardware,
          ),
          free: ws.reserveContains,
          queued: ws.claimedDuressSlots,
        ),
      );
    }

    Future<int> plantDuressRoot(ContainerFile container) async {
      final space = await reopen(container, everyday);
      try {
        final ws = await workspaceFor(container, space);
        await chooseDuress(container, ws, space);
        final key = secretOf(duress);
        final added = await duressOf().add(workspace: ws, duressSecret: key);
        key.dispose();
        expect(
          added,
          isTrue,
          reason: 'the slot was proven free, so the add must succeed here',
        );
        final at = ws.claimedDuressSlots.single;
        expect(await ws.commit(), isNotNull);
        return at;
      } finally {
        space.dispose();
      }
    }

    Future<void> removeDuress(
      ContainerFile container, {
      String? secret,
      String from = everyday,
    }) async {
      final space = await reopen(container, from);
      try {
        final ws = await workspaceFor(container, space);
        final key = secretOf(secret ?? duress);
        await duressOf().remove(workspace: ws, duressSecret: key);
        key.dispose();
        expect(await ws.commit(), isNotNull);
      } finally {
        space.dispose();
      }
    }

    Future<bool> duressOpens(
      ContainerFile container, {
      String? secret,
      Future<void> Function()? onBurn,
    }) async {
      final key = secretOf(secret ?? duress);
      final space = await openerOf(
        onBurn: onBurn,
      ).open(container: container, secret: key);
      key.dispose();
      space?.dispose();
      return space != null;
    }

    Future<void> writeNote(ContainerFile container, String text, int at) async {
      final space = await reopen(container, everyday);
      try {
        final ws = await workspaceFor(container, space);
        expect(
          ws.upsertNote(
            id: ws.newRecordId(),
            text: text,
            now: DateTime.fromMillisecondsSinceEpoch(at),
          ),
          isTrue,
        );
        expect(await ws.commit(), isNotNull);
      } finally {
        space.dispose();
      }
    }

    Future<List<String>> notesVia(
      ContainerFile container,
      String secret, {
      Future<void> Function()? onBurn,
    }) async {
      final key = secretOf(secret);
      final space = await openerOf(
        onBurn: onBurn,
      ).open(container: container, secret: key);
      key.dispose();
      expect(space, isNotNull, reason: 'the space must open through "$secret"');
      try {
        final ws = await workspaceFor(container, space!);
        return ws.contentRecords
            .whereType<NoteRecord>()
            .map((n) => n.text)
            .toList();
      } finally {
        space!.dispose();
      }
    }

    test(
      timeout: timeout,
      'after every commit that follows the adding, it still opens — and '
      'shows that commit',
      () async {
        // Asked after every commit, not once after the last.
        final container = await newContainer();
        addTearDown(container.close);
        (await createSpace(container, everyday)).dispose();
        await writeNote(container, 'до аварійного', 1000);

        await plantDuressRoot(container);
        var burns = 0;
        for (var i = 1; i <= 4; i++) {
          await writeNote(container, 'запис $i', 1000 + i);
          final seen = await notesVia(
            container,
            duress,
            onBurn: () async => burns++,
          );
          expect(
            seen,
            contains('запис $i'),
            reason:
                'commit $i after the adding: the duress secret shows the '
                'space as it is now — a snapshot taken at adding names a chain '
                'the allocator has since moved on from',
          );
        }
        expect(burns, 4);
      },
    );

    test(
      timeout: timeout,
      'the control: added and opened at once, with nothing in between',
      () async {
        // Green on the snapshot form too — which is the point of keeping it. The
        // test above has to be red where this one is green, or it is measuring
        // the adding and not the ageing.
        final container = await newContainer();
        addTearDown(container.close);
        (await createSpace(container, everyday)).dispose();
        await writeNote(container, 'одразу', 1000);
        await plantDuressRoot(container);

        expect(await notesVia(container, duress), <String>['одразу']);
      },
    );

    test(
      timeout: timeout,
      'a session opened through the duress secret commits the everyday '
      'chain',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        (await createSpace(container, everyday)).dispose();
        await plantDuressRoot(container);

        final key = secretOf(duress);
        final space = await openerOf().open(container: container, secret: key);
        key.dispose();
        expect(space, isNotNull);
        final ws = await workspaceFor(container, space!);
        ws.upsertNote(
          id: ws.newRecordId(),
          text: 'під примусом',
          now: DateTime.fromMillisecondsSinceEpoch(5000),
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        expect(await notesVia(container, everyday), <String>['під примусом']);
        expect(await notesVia(container, duress), <String>['під примусом']);
      },
    );

    test(
      timeout: timeout,
      'the duress root is never allocated, moved or noised by the space it '
      'serves — its bytes, not the allocator, are asserted',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        (await createSpace(container, everyday)).dispose();
        final position = await plantDuressRoot(container);
        final before = Uint8List.fromList(await container.readBlock(position));

        for (var i = 1; i <= 4; i++) {
          await writeNote(container, 'шум $i', 2000 + i);
        }

        expect(await container.readBlock(position), before);
      },
    );

    test(
      timeout: timeout,
      'a long press with the duress secret is an open: it burns, and '
      'creates nothing',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        final created = await createSpace(container, everyday);
        final everydayDek = Uint8List.fromList(created.dek.bytes);
        created.dispose();
        await writeNote(container, 'справжній', 1000);
        await plantDuressRoot(container);

        var burns = 0;
        final key = secretOf(duress);
        final occ = await occupancyKey();
        final space = await creatorOf(
          openerOf(onBurn: () async => burns++),
        ).create(container: container, secret: key, occupancyKey: occ);
        key.dispose();
        occ.dispose();

        expect(space, isNotNull);
        addTearDown(space!.dispose);
        expect(burns, 1);
        expect(
          space.dek.bytes,
          everydayDek,
          reason: 'the everyday space, not a new one and not the pointer',
        );
        expect(space.root.flags.duressRoot, isFalse);
        expect(await notesVia(container, everyday), <String>['справжній']);
      },
    );

    // Step 2: the product operations and their refusals

    test(
      timeout: timeout,
      'refused on a burn-class space — it would destroy itself',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        final opener = openerOf();
        final key = secretOf(everyday);
        final occ = await occupancyKey();
        final created = await creatorOf(opener).create(
          container: container,
          secret: key,
          occupancyKey: occ,
          classVariant: ClassVariant.burn,
        );
        key.dispose();
        occ.dispose();
        expect(created, isNotNull);
        expect(created!.root.flags.burnClass, isTrue);
        created.dispose();

        expect(await addDuress(container), isNull);
        expect(await duressOpens(container), isFalse);
      },
    );

    test(
      timeout: timeout,
      'refused for the everyday secret itself, and for another space\'s '
      'secret',
      () async {
        // Two spaces in 64 blocks leave the duress secret's eight probe slots all
        // taken about one run in four.
        final container = await newContainer(blocks: 256);
        addTearDown(container.close);
        (await createSpace(container, everyday)).dispose();
        (await createSpace(container, 'інший простір')).dispose();

        expect(await addDuress(container, secret: everyday), isNull);
        expect(await addDuress(container, secret: 'інший простір'), isNull);
      },
    );

    test(
      timeout: timeout,
      'refused for a secret that is already a duress secret — and asking '
      'burns nothing',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        (await createSpace(container, everyday)).dispose();
        await plantDuressRoot(container);

        var burns = 0;
        expect(await addDuress(container, onBurn: () async => burns++), isNull);
        expect(
          burns,
          0,
          reason:
              'typing an existing duress secret into the add field must '
              'not be an open through it',
        );
      },
    );

    test(
      timeout: timeout,
      'a second add of the same secret in one sitting is refused — or a '
      'removal would leave a second root still burning',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        (await createSpace(container, everyday)).dispose();

        final space = await reopen(container, everyday);
        final ws = await workspaceFor(container, space);
        await chooseDuress(container, ws, space);
        final ops = duressOf();
        final k1 = secretOf(duress);
        expect(await ops.add(workspace: ws, duressSecret: k1), isTrue);
        k1.dispose();
        final k2 = secretOf(duress);
        expect(await ops.add(workspace: ws, duressSecret: k2), isFalse);
        k2.dispose();
        expect(ws.claimedDuressSlots, hasLength(1));
        expect(await ws.commit(), isNotNull);
        space.dispose();

        await removeDuress(container);
        expect(await duressOpens(container), isFalse);
      },
    );

    test(
      timeout: timeout,
      'an add that is never committed leaves nothing on the disk',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        (await createSpace(container, everyday)).dispose();

        final space = await reopen(container, everyday);
        final ws = await workspaceFor(container, space);
        await chooseDuress(container, ws, space);
        final key = secretOf(duress);
        expect(await duressOf().add(workspace: ws, duressSecret: key), isTrue);
        key.dispose();
        space.dispose(); // The sitting dies here, with no commit

        expect(await duressOpens(container), isFalse);
      },
    );

    test(
      timeout: timeout,
      'the root is out of the ledger on disk, and in no OWNED_RUN',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        (await createSpace(container, everyday)).dispose();
        final at = await plantDuressRoot(container);

        final occKey = await occupancyKey();
        final occ = await store.load(
          container: container,
          occupancyKey: occKey,
        );
        occKey.dispose();
        expect(
          occ!.ledger.contains(at),
          isFalse,
          reason: 'a claim the session\'s own save undid would sit here',
        );

        final space = await reopen(container, everyday);
        addTearDown(space.dispose);
        final walk = await IndexChainReader(codec: codec, blockKeys: blockKeys)
            .walk(
              container: container,
              dek: space.dek,
              head: space.root.indexHead,
            );
        final owned = <int>{
          for (final r in walk!.records.where(
            (r) => r.type == RecordType.ownedRun,
          ))
            if (BlockRun.parse(r.body) case final run?)
              for (var i = run.start; i < run.start + run.count; i++) i,
        };
        expect(
          owned,
          isNotEmpty,
          reason: 'the premise of this test did not hold',
        );
        expect(owned.contains(at), isFalse);
      },
    );

    Future<Set<int>> blocksTouchedBySecondSitting({required bool add}) async {
      final file = File('${tmp.path}/duress_shape_$add.bin');
      final key = await occupancyKey();
      final container = await initialisedContainer(
        file: file,
        allocator: allocator,
        codec: codec,
        store: store,
        occupancyKey: key,
        blocks: 64,
      );
      key.dispose();
      (await createSpace(container, everyday)).dispose();
      await writeNote(container, 'x' * 40, 1000);
      await container.flush();
      final before = await file.readAsBytes();

      final space = await reopen(container, everyday);
      final ws = await workspaceFor(container, space);
      if (add) {
        await chooseDuress(container, ws, space);
        final k = secretOf(duress);
        expect(await duressOf().add(workspace: ws, duressSecret: k), isTrue);
        k.dispose();
      } else {
        ws.upsertNote(
          id: ws.newRecordId(),
          text: 'y' * 40,
          now: DateTime.fromMillisecondsSinceEpoch(2000),
        );
      }
      expect(await ws.commit(), isNotNull);
      space.dispose();
      await container.close();

      final after = await file.readAsBytes();
      final changed = <int>{};
      for (var i = 0; i < before.length ~/ blockBytes; i++) {
        final o = i * blockBytes;
        for (var b = o; b < o + blockBytes; b++) {
          if (before[b] != after[b]) {
            changed.add(i);
            break;
          }
        }
      }
      return changed;
    }

    test(
      timeout: timeout,
      'a sitting that added a duress secret writes what a sitting that '
      'wrote a note writes [test kind 3]',
      () async {
        final added = await blocksTouchedBySecondSitting(add: true);
        final noted = await blocksTouchedBySecondSitting(add: false);
        expect(added.length, noted.length);
      },
    );

    test(
      timeout: timeout,
      'removed: the old secret opens nothing and burns nothing; the '
      'everyday secret is untouched; the block is not returned',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        (await createSpace(container, everyday)).dispose();
        await writeNote(container, 'лишається', 1000);
        final at = await plantDuressRoot(container);
        expect(
          await duressOpens(container),
          isTrue,
          reason: 'the premise of this test did not hold',
        );

        await removeDuress(container);

        var burns = 0;
        expect(
          await duressOpens(container, onBurn: () async => burns++),
          isFalse,
        );
        expect(burns, 0);
        expect(await notesVia(container, everyday), <String>['лишається']);

        final occKey = await occupancyKey();
        final occ = await store.load(
          container: container,
          occupancyKey: occKey,
        );
        occKey.dispose();
        expect(
          occ!.ledger.contains(at),
          isFalse,
          reason:
              'a release lands before the noise does, and a crash between '
              'them leaves a live duress root on a free block',
        );
      },
    );

    test(
      timeout: timeout,
      'a removal with the wrong secret, or from another space, changes '
      'nothing',
      () async {
        // Two spaces in 64 blocks leave the duress secret's eight probe slots all
        // taken about one run in four.
        final container = await newContainer(blocks: 256);
        addTearDown(container.close);
        (await createSpace(container, everyday)).dispose();
        (await createSpace(container, 'чужий')).dispose();
        await plantDuressRoot(container);

        await removeDuress(container, secret: 'не той');
        expect(await duressOpens(container), isTrue);

        // The right duress secret, typed inside a space it does not point at.
        await removeDuress(container, from: 'чужий');
        expect(await duressOpens(container), isTrue);
      },
    );

    test(
      timeout: timeout,
      'add, then remove, in one sitting: nothing is written, nothing '
      'burns, and the slot is back in the ledger',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        (await createSpace(container, everyday)).dispose();

        final space = await reopen(container, everyday);
        final ws = await workspaceFor(container, space);
        await chooseDuress(container, ws, space);
        final ops = duressOf();
        final a = secretOf(duress);
        expect(await ops.add(workspace: ws, duressSecret: a), isTrue);
        a.dispose();
        final at = ws.claimedDuressSlots.single;
        final r = secretOf(duress);
        await ops.remove(workspace: ws, duressSecret: r);
        r.dispose();
        expect(ws.claimedDuressSlots, isEmpty);
        expect(await ws.commit(), isNotNull);
        space.dispose();

        var burns = 0;
        expect(
          await duressOpens(container, onBurn: () async => burns++),
          isFalse,
          reason:
              'before the review the queued root was written anyway, and '
              'the secret was live after its own removal',
        );
        expect(burns, 0);

        final occKey = await occupancyKey();
        final occ = await store.load(
          container: container,
          occupancyKey: occKey,
        );
        occKey.dispose();
        expect(
          occ!.ledger.contains(at),
          isTrue,
          reason: 'a claim that never reached the disk goes back',
        );
      },
    );

    test(
      timeout: timeout,
      'add, remove, add again in one sitting: the last word stands '
      '',
      () async {
        final container = await newContainer();
        addTearDown(container.close);
        (await createSpace(container, everyday)).dispose();

        final space = await reopen(container, everyday);
        final ws = await workspaceFor(container, space);
        await chooseDuress(container, ws, space);
        final ops = duressOf();
        for (final step in <String>['add', 'remove', 'add']) {
          final k = secretOf(duress);
          if (step == 'add') {
            expect(await ops.add(workspace: ws, duressSecret: k), isTrue);
          } else {
            await ops.remove(workspace: ws, duressSecret: k);
          }
          k.dispose();
        }
        expect(await ws.commit(), isNotNull);
        space.dispose();

        expect(await duressOpens(container), isTrue);
      },
    );

    Future<Set<int>> blocksTouchedByRemoving(int times) async {
      final file = File('${tmp.path}/remove_x$times.bin');
      final key = await occupancyKey();
      final container = await initialisedContainer(
        file: file,
        allocator: allocator,
        codec: codec,
        store: store,
        occupancyKey: key,
        blocks: 64,
      );
      key.dispose();
      (await createSpace(container, everyday)).dispose();
      await plantDuressRoot(container);
      await container.flush();
      final before = await file.readAsBytes();

      final space = await reopen(container, everyday);
      final ws = await workspaceFor(container, space);
      for (var i = 0; i < times; i++) {
        final k = secretOf(duress);
        await duressOf().remove(workspace: ws, duressSecret: k);
        k.dispose();
      }
      expect(await ws.commit(), isNotNull);
      space.dispose();
      await container.close();

      final after = await file.readAsBytes();
      final changed = <int>{};
      for (var i = 0; i < before.length ~/ blockBytes; i++) {
        final o = i * blockBytes;
        for (var b = o; b < o + blockBytes; b++) {
          if (before[b] != after[b]) {
            changed.add(i);
            break;
          }
        }
      }
      return changed;
    }

    test(
      timeout: timeout,
      'removing twice before one commit writes what removing once writes '
      '',
      () async {
        final once = await blocksTouchedByRemoving(1);
        final twice = await blocksTouchedByRemoving(2);
        final thrice = await blocksTouchedByRemoving(3);
        expect(
          <int>{once.length, twice.length, thrice.length},
          hasLength(1),
          reason:
              'a second write to one position reaches the disk once, and '
              'the sitting would land a block short of its level',
        );
      },
    );

    test(timeout: timeout, 'both operations sleep out the envelope', () async {
      final container = await newContainer();
      addTearDown(container.close);
      (await createSpace(container, everyday)).dispose();

      final slept = <Duration>[];
      final ops = DuressSecrets(
        opener: openerOf(),
        locator: locator,
        writer: writer,
        budget: const Duration(hours: 1),
        sleep: (d) async => slept.add(d),
      );
      final space = await reopen(container, everyday);
      addTearDown(space.dispose);
      final ws = await workspaceFor(container, space);
      final a = secretOf(duress);
      final b = secretOf('не той');
      addTearDown(a.dispose);
      addTearDown(b.dispose);

      await ops.add(workspace: ws, duressSecret: a);
      await ops.add(workspace: ws, duressSecret: b);
      await ops.remove(workspace: ws, duressSecret: b);
      expect(slept, hasLength(3));
      for (final d in slept) {
        expect(d, greaterThan(const Duration(minutes: 59)));
      }
    });
  });
}
