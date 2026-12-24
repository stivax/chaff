@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/block.dart' show maxBodyBytes;
import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/block_key.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/container/copy_on_write.dart';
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
import 'package:chaff/core/platform/capture.dart';
import 'package:chaff/core/platform/file_times.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:chaff/core/session/write_budget.dart';
import 'package:chaff/core/space/create_space.dart';
import 'package:chaff/core/space/index_chain.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:chaff/core/space/open_space.dart';
import 'package:chaff/core/space/space_workspace.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/initialised_container.dart';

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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const permissions = CapturePermissions();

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
    tmp = Directory.systemTemp.createTempSync('chaff_media');
    keystore = _StubKeystore(allocator);
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
    allocator.disposeAll();
  });

  /// Waits for a grant, so the operator can supply it from the host. Census
  /// rules apply unchanged: the deadline opens a window for a human, and a
  /// missing permission FAILS the test rather than skipping it.
  Future<bool> waitForGrant(CapturePermission permission) async {
    final deadline = DateTime.now().add(const Duration(seconds: 90));
    while (DateTime.now().isBefore(deadline)) {
      if (await permissions.isGranted(permission)) return true;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    return false;
  }

  SecureKey secretOf(String text) {
    final bytes = Uint8List.fromList(utf8.encode(text));
    final key = allocator.allocate(bytes.length);
    key.bytes.setAll(0, bytes);
    return key;
  }

  Future<SecureKey> occupancyKey() => keystore.occupancyKey(crypto: crypto);

  KekDeriver kekDeriver() =>
      KekDeriver(crypto: crypto, allocator: allocator, keystore: keystore);

  SpaceOpener openerOf() => SpaceOpener(
    crypto: crypto,
    allocator: allocator,
    kekDeriver: kekDeriver(),
    locator: locator,
    codec: codec,
    burnClassKeys: () async {},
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
    // Production policy verbatim: defaults anchor GRANT_MIN / GRANT_MAX to
    // WRITE_BUDGET (512 / 1024).
    spaceAllocator: SpaceAllocator(policy: RandomisedGrantPolicy()),
    fileTimes: FileTimes(),
    budget: Duration.zero,
    sleep: (_) async {},
  );

  SpaceWorkspaceOpener workspacesOf() => SpaceWorkspaceOpener(
    reader: IndexChainReader(codec: codec, blockKeys: blockKeys),
    chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
    occupancy: store,
    writer: writer,
    locator: locator,
    codec: codec,
    blockKeys: blockKeys,
    allocator: allocator,
    spaceAllocator: SpaceAllocator(policy: RandomisedGrantPolicy()),
    fileTimes: FileTimes(),
    // Production write budget verbatim: 512 blocks. What this run measures is
    // the product's own grant cadence, not a shrunk stand-in for it.
    budget: WriteBudget(),
  );

  /// 256 blocks = 16 MiB — see the header comment for why this size and not the
  /// suite's proven-but-smaller fixtures.
  Future<ContainerFile> newContainer({int blocks = 256}) async {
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
    OpenedSpace space,
  ) async {
    final ws = await workspacesOf().open(
      container: container,
      space: space,
      occupancyKey: occupancyKey,
    );
    expect(ws, isNotNull, reason: 'the workspace must open');
    return ws!;
  }

  testWidgets('a real photograph round-trips through commit and reopen '
      '', (tester) async {
    // A camera permission that never arrives means no photograph happened, and
    // every assertion below would be measuring silence.
    expect(
      await waitForGrant(CapturePermission.camera),
      isTrue,
      reason:
          'CAMERA was never granted, so no capture happened and this test '
          'would have proved nothing. Grant it from the host while the run '
          'waits — see the recipe at the top of this file.',
    );

    final container = await newContainer(blocks: 256);
    addTearDown(container.close);
    var space = await createSpace(container, 'медіа-фото пристрою');
    final ws = await workspaceFor(container, space);

    const camera = CameraCapture();
    expect(await camera.open(), isNotNull, reason: 'the camera must bind');
    addTearDown(camera.close);
    // CameraX needs a moment after binding before the first capture.
    await Future<void>.delayed(const Duration(seconds: 2));

    final frame = await camera.capture();
    expect(frame, isNotNull, reason: 'a frame must have been captured');
    final captured = frame!;
    expect(captured.jpeg, isNotEmpty);
    expect(captured.width, greaterThan(0));
    expect(captured.height, greaterThan(0));
    debugPrint(
      '[media_roundtrip] photo: ${captured.jpeg.length} bytes, '
      '${captured.width}×${captured.height}',
    );

    // What arrived across the channel, snapshotted before anything downstream
    // could touch a byte of it.
    final expected = Uint8List.fromList(captured.jpeg);

    expect(
      () => captured.jpeg.fillRange(0, 1, 0),
      throwsUnsupportedError,
      reason:
          "The unmodifiable channel view re-checked where the media path meets it: this "
          'build must deliver channel bytes as an unmodifiable view. If this '
          "ever stops throwing, the scrubbing premise must be re-derived — do not "
          'weaken this assertion',
    );

    // The REAL channel view handed to the media path — no copy, no reshaping.
    expect(
      ws.addPhoto(
        id: ws.newRecordId(),
        width: captured.width,
        height: captured.height,
        jpeg: captured.jpeg,
        now: DateTime.now(),
      ),
      isTrue,
    );

    expect(captured.jpeg, expected);

    expect(await ws.commit(), isNotNull);
    space.dispose();

    space = await reopen(container, 'медіа-фото пристрою');
    addTearDown(space.dispose);
    final reread = await workspaceFor(container, space);
    final photos = reread.contentRecords.whereType<PhotoRecord>().toList();

    expect(photos, hasLength(1));
    final photo = photos.single;
    expect(await reread.readObject(photo), expected);
    expect(photo.byteLength, captured.jpeg.length);
    expect(photo.width, captured.width);
    expect(photo.height, captured.height);
  });

  testWidgets('a real recording round-trips through commit and reopen '
      '', (tester) async {
    expect(
      await waitForGrant(CapturePermission.microphone),
      isTrue,
      reason:
          'RECORD_AUDIO was never granted, so no recording happened and this '
          'test would have proved nothing. Grant it from the host while the '
          'run waits — see the recipe at the top of this file.',
    );

    // The fixture-size lesson recorded for the photo above stays: sizes are
    // test parameters.
    final container = await newContainer(blocks: 256);
    addTearDown(container.close);
    var space = await createSpace(container, 'медіа-аудіо пристрою');
    final ws = await workspaceFor(container, space);

    // Product wiring mirrored from
    // lib/features/audio/data/repositories/recording_repository_impl.dart —
    // subscribe BEFORE start, csd diverted out of the frame stream, chunks
    // appended as they arrive.
    final sink = ws.beginAudio(id: ws.newRecordId(), now: DateTime.now());
    Uint8List? csd;
    AudioChunk? firstDataChunk;
    Uint8List? firstDataCopy;
    var totalBytes = 0;
    var dataChunkCount = 0;
    final whole = BytesBuilder();
    // Subscribed BEFORE start, exactly like the repository: csd-0 arrives first
    // and almost at once.
    final audio = AudioCapture();
    final subscription = audio.chunks.listen((chunk) {
      if (chunk.isCodecConfig) {
        csd = chunk.bytes;
        return;
      }
      firstDataChunk ??= chunk;
      firstDataCopy ??= Uint8List.fromList(chunk.bytes);
      totalBytes += chunk.bytes.length;
      dataChunkCount++;
      whole.add(chunk.bytes);
      sink.append(chunk.bytes);
    });
    addTearDown(subscription.cancel);

    expect(await audio.start(), isTrue, reason: 'the recorder must start');
    // Ten seconds on purpose: at this hardware's AAC rate that crosses at least
    // one [maxBodyBytes] boundary, so the coalescing is exercised against real
    // channel framing rather than declared from two seconds that fit inside one
    // block.
    await Future<void>.delayed(const Duration(seconds: 10));
    final duration = await audio.stop();
    expect(
      duration.inMilliseconds,
      greaterThan(9000),
      reason: 'ten seconds of audio must report as roughly ten seconds',
    );
    // The repository's exact sequence: the encoder's tail needs one turn of the
    // event loop after `stop` returns before the stream can be cancelled.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await subscription.cancel();

    // Figures for the register row.
    debugPrint(
      '[media_roundtrip] audio: $dataChunkCount chunks, $totalBytes bytes, '
      '${duration.inMilliseconds} ms',
    );

    // The capture must have been real, not just unrefused.
    expect(
      firstDataChunk,
      isNotNull,
      reason:
          'non-csd chunks must have arrived — a start without frames '
          'recorded nothing',
    );
    expect(
      csd,
      <int>[0x12, 0x08],
      reason:
          'census-measured AudioSpecificConfig on this hardware; a '
          'different two bytes mean the encoder drifted and recordings made '
          'under it decode differently',
    );

    // Writability probe that cannot corrupt anything: write a byte's own value
    // back.
    final chunkBytes = firstDataChunk!.bytes;
    final last = chunkBytes[chunkBytes.length - 1];
    expect(() => chunkBytes[chunkBytes.length - 1] = last, returnsNormally);
    expect(firstDataChunk!.bytes, firstDataCopy!);

    expect(sink.isHealthy, isTrue);
    expect(
      sink.finish(durationMs: duration.inMilliseconds, codecConfig: csd!),
      isTrue,
    );

    expect(await ws.commit(), isNotNull);
    space.dispose();

    space = await reopen(container, 'медіа-аудіо пристрою');
    addTearDown(space.dispose);
    final reread = await workspaceFor(container, space);
    final audios = reread.contentRecords.whereType<AudioRecord>().toList();

    expect(audios, hasLength(1));
    final audioRecord = audios.single;
    final total = totalBytes;
    final expectedExtents = (total + maxBodyBytes - 1) ~/ maxBodyBytes;
    final sealedBlocks = audioRecord.extents.fold<int>(
      0,
      (sum, e) => sum + e.blocks,
    );
    debugPrint(
      '[media_roundtrip] audio extents: $expectedExtents block(s) for '
      '$total bytes ($dataChunkCount chunks)',
    );
    expect(
      sealedBlocks,
      expectedExtents,
      reason:
          'coalescing fills every extent body; a count above this says '
          'chunks are sealing early again',
    );
    expect(
      await reread.readObject(audioRecord),
      whole.takeBytes(),
      reason:
          'the reopened container must hold back every byte that came off '
          'the wire',
    );
    expect(audioRecord.codecConfig, csd);
    expect(audioRecord.durationMs, duration.inMilliseconds);
  });
}
