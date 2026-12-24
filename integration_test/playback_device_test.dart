/// Green on the re-measurement at `4969 ms` against `4916 ms`.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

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
import 'package:chaff/core/platform/adts.dart';
import 'package:chaff/core/platform/audio_playback.dart';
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

  late LibsodiumBindings sodium;
  late CryptoPrimitives crypto;
  late SecureKeyAllocator allocator;
  late BlockCodec codec;
  late RootLocator locator;
  late OccupancyStore store;
  late CopyOnWriteWriter writer;
  late BlockKeyDeriver blockKeys;
  late _StubKeystore keystore;
  late Directory tmp;
  late ContainerFile container;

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
    keystore = _StubKeystore(allocator);
  });

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('chaff_playback');
    final occ = await keystore.occupancyKey(crypto: crypto);
    try {
      container = await initialisedContainer(
        file: File('${tmp.path}/container'),
        allocator: allocator,
        codec: codec,
        store: store,
        occupancyKey: occ,
        blocks: 256,
      );
    } finally {
      occ.dispose();
    }
  });

  tearDown(() async {
    await container.close();
    tmp.deleteSync(recursive: true);
    allocator.disposeAll();
  });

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
    budget: const WriteBudget(),
  );

  Future<OpenedSpace> makeSpace(String secret) async {
    final key = allocator.allocate(secret.codeUnits.length);
    key.bytes.setAll(0, secret.codeUnits);
    final occ = await keystore.occupancyKey(crypto: crypto);
    try {
      final creator = SpaceCreator(
        opener: openerOf(),
        crypto: crypto,
        allocator: allocator,
        kekDeriver: kekDeriver(),
        locator: locator,
        writer: writer,
        codec: codec,
        chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
        occupancy: store,
        spaceAllocator: SpaceAllocator(
          policy: RandomisedGrantPolicy(minimumBlocks: 8, maximumBlocks: 16),
        ),
        fileTimes: FileTimes(),
        budget: Duration.zero,
        sleep: (_) async {},
      );
      final space = await creator.create(
        container: container,
        secret: key,
        occupancyKey: occ,
      );
      expect(space, isNotNull, reason: 'the space must be creatable');
      return space!;
    } finally {
      key.dispose();
      occ.dispose();
    }
  }

  Future<OpenedSpace> reopen(String secret) async {
    final key = allocator.allocate(secret.codeUnits.length);
    key.bytes.setAll(0, secret.codeUnits);
    try {
      final space = await openerOf().open(container: container, secret: key);
      expect(space, isNotNull, reason: 'the space must reopen');
      return space!;
    } finally {
      key.dispose();
    }
  }

  Future<SpaceWorkspace> workspaceFor(OpenedSpace space) async {
    final ws = await workspacesOf().open(
      container: container,
      space: space,
      occupancyKey: () => keystore.occupancyKey(crypto: crypto),
    );
    expect(ws, isNotNull);
    return ws!;
  }

  /// Records for [seconds] through the real bridge and returns the frames and
  /// the encoder's own duration.
  Future<({List<Uint8List> frames, Uint8List csd, Duration reported})>
  recordFor(int seconds) async {
    final capture = AudioCapture();
    final frames = <Uint8List>[];
    Uint8List? csd;

    // Subscribe before `start`. The encoder emits `csd-0` first and almost
    // immediately.
    final sub = capture.chunks.listen((chunk) {
      if (chunk.isCodecConfig) {
        csd = chunk.bytes;
      } else {
        frames.add(Uint8List.fromList(chunk.bytes));
      }
    });

    expect(
      await capture.start(),
      isTrue,
      reason:
          'the microphone must be granted — a skipped run would be a '
          'green that recorded nothing. See the operator recipe above.',
    );
    await Future<void>.delayed(Duration(seconds: seconds));
    final reported = await capture.stop();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await sub.cancel();

    expect(csd, isNotNull, reason: 'csd-0 never arrived');
    expect(frames, isNotEmpty, reason: 'the encoder produced no frames');
    return (frames: frames, csd: csd!, reported: reported);
  }

  group('a real recording decodes to PCM', () {
    testWidgets('every frame the encoder produced carries an ADTS header', (
      tester,
    ) async {
      // Asserted on the bridge's own output, before any container is involved,
      // so a red here is attributable to `AudioBridge` and to nothing else.
      final recorded = await recordFor(3);

      for (var i = 0; i < recorded.frames.length; i++) {
        final header = readAdtsHeader(recorded.frames[i], 0);
        expect(header, isNotNull, reason: 'frame $i carries no ADTS header');
        expect(
          readAdtsFrameLength(recorded.frames[i], 0),
          recorded.frames[i].length,
          reason: 'frame $i declares a length that is not its own',
        );
      }

      // The header and the stored `csd` must describe one recording — which is
      // guaranteed by construction, because the header is derived from the csd.
      // This asserts the construction rather than assuming it.
      expect(
        readAdtsHeader(recorded.frames.first, 0)!.codecConfig,
        recorded.csd,
        reason: 'the ADTS header and csd-0 disagree about the codec',
      );

      debugPrint(
        'PLAYBACK/frames=${recorded.frames.length} '
        'csd=${recorded.csd} reported=${recorded.reported.inMilliseconds}ms',
      );
    });

    testWidgets(
      'record → store → reopen → stream → decode → sample count matches '
      'the recorded duration',
      (tester) async {
        final recorded = await recordFor(5);

        // ── store, through the production media path
        final space = await makeSpace('пристроєве відтворення');
        final ws = await workspaceFor(space);
        final id = ws.newRecordId();
        final sink = ws.beginAudio(id: id, now: DateTime.now());
        for (final frame in recorded.frames) {
          expect(sink.append(frame), isTrue);
        }
        expect(
          sink.finish(
            durationMs: recorded.reported.inMilliseconds,
            codecConfig: recorded.csd,
          ),
          isTrue,
        );
        expect(await ws.commit(), isNotNull);
        space.dispose();

        // ── reopen and stream back, one block at a time
        final again = await reopen('пристроєве відтворення');
        addTearDown(again.dispose);
        final reread = await workspaceFor(again);
        final record = reread.contentRecords.whereType<AudioRecord>().single;
        expect(record.codecConfig, recorded.csd);

        final bytes = BytesBuilder();
        var largestChunk = 0;
        await for (final chunk in reread.readObjectStream(record)) {
          bytes.add(chunk);
          if (chunk.length > largestChunk) largestChunk = chunk.length;
        }
        final stream = parseAdts(bytes.toBytes());
        expect(stream, isNotNull, reason: 'the stored stream is not ADTS');
        expect(
          stream!.frames.length,
          recorded.frames.length,
          reason: 'a frame was lost or invented between the encoder and here',
        );

        // ── decode, on the real codec
        final player = AudioPlayback();
        final ended = Completer<void>();
        final positions = <Duration>[];
        final sub = player.events.listen((event) {
          switch (event) {
            case PlaybackPosition(:final elapsed):
              positions.add(elapsed);
            case PlaybackEnded():
              if (!ended.isCompleted) ended.complete();
          }
        });
        addTearDown(sub.cancel);

        expect(
          await player.start(codecConfig: record.codecConfig),
          greaterThan(0),
          reason: 'the decoder refused a config the encoder produced',
        );
        final all = bytes.toBytes();
        for (final frame in stream.frames) {
          await player.feed(<Uint8List>[
            Uint8List.sublistView(
              all,
              frame.payloadOffset,
              frame.offset + frame.length,
            ),
          ]);
        }
        await player.endOfStream();
        await ended.future.timeout(const Duration(seconds: 30));

        // ── the assertion the byte round-trip could never make
        expect(positions, isNotEmpty, reason: 'the decoder produced no PCM');
        final decoded = positions.last;
        expect(
          decoded.inMilliseconds,
          closeTo(recorded.reported.inMilliseconds, 120),
          reason:
              'decoded PCM is ${decoded.inMilliseconds} ms against a '
              'recorded ${recorded.reported.inMilliseconds} ms — the stream '
              'stored is not the recording made',
        );

        expect(largestChunk, lessThanOrEqualTo(65488));

        debugPrint(
          'PLAYBACK/decoded=${decoded.inMilliseconds}ms '
          'recorded=${recorded.reported.inMilliseconds}ms '
          'frames=${stream.frames.length} largestChunk=$largestChunk',
        );

        await player.stop();
      },
    );

    testWidgets('two segments of one recording decode into one unbroken '
        'stream', (tester) async {
      // The host suite proves the segments are byte-identical to what was
      // recorded and that each parses as a whole ADTS stream.
      final recorded = await recordFor(3);
      final one = BytesBuilder();
      for (final frame in recorded.frames) {
        one.add(frame);
      }
      final unit = one.takeBytes();
      final repeats = (audioSegmentBytes * 1.3 / unit.length).ceil();
      final whole = BytesBuilder();
      for (var i = 0; i < repeats; i++) {
        whole.add(unit);
      }
      final stream = whole.takeBytes();

      final space = await makeSpace('сегментоване відтворення');
      final ws = await workspaceFor(space);
      final sink = ws.beginAudio(id: ws.newRecordId(), now: DateTime.now());
      for (var offset = 0; offset < stream.length; offset += unit.length) {
        final end = offset + unit.length < stream.length
            ? offset + unit.length
            : stream.length;
        expect(sink.append(Uint8List.sublistView(stream, offset, end)), isTrue);
      }
      expect(
        sink.finish(
          durationMs: recorded.reported.inMilliseconds * repeats,
          codecConfig: recorded.csd,
        ),
        isTrue,
      );
      expect(await ws.commit(), isNotNull);
      space.dispose();

      final again = await reopen('сегментоване відтворення');
      addTearDown(again.dispose);
      final reread = await workspaceFor(again);
      final records = reread.contentRecords.whereType<AudioRecord>().toList()
        ..sort((a, b) => a.created.compareTo(b.created));
      expect(
        records.length,
        greaterThanOrEqualTo(2),
        reason: 'the cap was crossed, so there is more than one record',
      );

      // Decode every segment in order through one decoder session, exactly as
      // playing them in order would.
      final player = AudioPlayback();
      final ended = Completer<void>();
      final positions = <Duration>[];
      final sub = player.events.listen((event) {
        switch (event) {
          case PlaybackPosition(:final elapsed):
            positions.add(elapsed);
          case PlaybackEnded():
            if (!ended.isCompleted) ended.complete();
        }
      });
      addTearDown(sub.cancel);

      expect(
        await player.start(codecConfig: records.first.codecConfig),
        greaterThan(0),
      );
      var frames = 0;
      var sampleRate = 0;
      for (final record in records) {
        final bytes = (await reread.readObject(record))!;
        final parsed = parseAdts(bytes);
        expect(
          parsed,
          isNotNull,
          reason: 'a segment that does not parse was cut mid-frame',
        );
        // `parseAdts` refuses a stream whose frames disagree on rate, so one
        // read covers every segment.
        sampleRate = parsed!.parameters.sampleRate;
        frames += parsed.frames.length;
        for (final frame in parsed.frames) {
          // The production loop (`playback_repository_impl.dart`) re-offers
          // every remainder with a yield on an empty accept.
          final unit = <Uint8List>[
            Uint8List.sublistView(
              bytes,
              frame.payloadOffset,
              frame.offset + frame.length,
            ),
          ];
          var offered = 0;
          while (offered < unit.length) {
            final accepted = await player.feed(unit.sublist(offered));
            expect(accepted, isNot(-1), reason: 'the session ended mid-stream');
            offered += accepted;
            if (accepted == 0) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
          }
        }
      }
      await player.endOfStream();
      // Realtime is what is being proved: the whole stream plays out before
      // `ended`, so the guard scales with the stream rather than assuming it.
      await ended.future.timeout(
        recorded.reported * repeats + const Duration(minutes: 2),
      );

      expect(
        frames,
        recorded.frames.length * repeats,
        reason: 'a frame was lost at a segment boundary',
      );
      expect(positions, isNotEmpty, reason: 'the decoder produced no PCM');
      // The expected length is the frames' own, not the encoder's.
      final expectedMs = frames * aacSamplesPerFrame * 1000 ~/ sampleRate;
      expect(
        positions.last.inMilliseconds,
        closeTo(expectedMs, 250),
        reason:
            'the segments decode to the length their own frames describe — '
            'a gap at a cut would show here and nowhere else',
      );

      debugPrint(
        'SEGMENTS/records=${records.length} frames=$frames '
        'decoded=${positions.last.inMilliseconds}ms',
      );
      await player.stop();
    });

    testWidgets('THE NEGATIVE CONTROL: an unframed stream must fail to decode', (
      tester,
    ) async {
      // Without this, the test above would pass against a harness that could
      // not tell a decode failure from a decode — which is precisely how the
      // original defect survived four stages.
      final recorded = await recordFor(3);

      final unframed = BytesBuilder();
      for (final frame in recorded.frames) {
        // Strip the header this build now writes — reconstructing exactly what
        // every `format_version` 1 recording contains.
        unframed.add(Uint8List.sublistView(frame, adtsHeaderBytes));
      }

      expect(
        parseAdts(unframed.toBytes()),
        isNull,
        reason:
            'an unframed AAC stream must not parse — if this ever passes, '
            'a syncword is being found in audio data by accident and the '
            'whole framing argument is void',
      );

      final space = await makeSpace('негативний контроль');
      final ws = await workspaceFor(space);
      final id = ws.newRecordId();
      final sink = ws.beginAudio(id: id, now: DateTime.now());
      expect(sink.append(unframed.toBytes()), isTrue);
      expect(
        sink.finish(
          durationMs: recorded.reported.inMilliseconds,
          codecConfig: recorded.csd,
        ),
        isTrue,
      );
      expect(await ws.commit(), isNotNull);
      space.dispose();

      final again = await reopen('негативний контроль');
      addTearDown(again.dispose);
      final reread = await workspaceFor(again);
      final record = reread.contentRecords.whereType<AudioRecord>().single;
      final back = BytesBuilder();
      await for (final chunk in reread.readObjectStream(record)) {
        back.add(chunk);
      }

      // The bytes round-trip perfectly and the recording is still undecodable.
      expect(
        back.toBytes(),
        unframed.toBytes(),
        reason:
            'the container stored it faithfully — which is exactly what '
            'the old test asserted, and exactly what was never enough',
      );
      expect(parseAdts(back.toBytes()), isNull);
    });
  });

  group('the name survives a real device round trip', () {
    testWidgets('a Ukrainian name at the byte cap comes back unchanged', (
      tester,
    ) async {
      final space = await makeSpace('назва на пристрої');
      final ws = await workspaceFor(space);
      final id = ws.newRecordId();
      expect(ws.upsertNote(id: id, text: 'текст', now: DateTime.now()), isTrue);
      const name =
          'абвгдежзийклмнопрстуфхцчшщьюя'
          'абв';
      expect(ws.renameRecord(id: id, name: name), isTrue);
      expect(await ws.commit(), isNotNull);
      space.dispose();

      final again = await reopen('назва на пристрої');
      addTearDown(again.dispose);
      final reread = await workspaceFor(again);
      expect(reread.contentRecords.whereType<NoteRecord>().single.name, name);
    });
  });
}
