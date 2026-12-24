/// `PlaybackRepositoryImpl` over a real container.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/platform/adts.dart';
import 'package:chaff/core/platform/audio_playback.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:chaff/features/playback/data/repositories/playback_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../core/platform/adts_suite.dart' show adtsFrame;
import '../../support/live_repository.dart';

/// Records what the bridge was asked to play, without a `MediaCodec`.
class _FakePlayer implements AudioPlayback {
  /// The fake now reports the end, because the real bridge does. `play()`
  /// completes when playback finishes, not when feeding does — a fake that
  /// never said so would let the repository's own contract rot while every
  /// assertion here stayed green.
  final _events = StreamController<PlaybackEvent>.broadcast();

  final List<Uint8List> fed = <Uint8List>[];
  Uint8List? startedWith;
  int starts = 0;
  int stops = 0;
  int ends = 0;
  bool startSucceeds = true;

  /// Session identity, as the real bridge hands it out: every `start` answers
  /// with a fresh id and every event carries the id of the session that posted
  /// it.
  int _live = 0;

  /// How many units one [feed] call will accept.
  int acceptPerCall = 7;

  /// Number of calls that accept nothing at all, to exercise the wait.
  int stallCalls = 0;

  @override
  Stream<PlaybackEvent> get events => _events.stream;

  @override
  Future<int> start({required Uint8List codecConfig}) async {
    starts++;
    startedWith = codecConfig;
    if (!startSucceeds) return -1;
    _live++;
    return _live;
  }

  @override
  Future<int> feed(List<Uint8List> units) async {
    if (stallCalls > 0) {
      stallCalls--;
      return 0;
    }
    final take = units.length < acceptPerCall ? units.length : acceptPerCall;
    fed.addAll(units.take(take).map(Uint8List.fromList));
    return take;
  }

  @override
  Future<void> endOfStream() async {
    ends++;
    // The real bridge plays out what is queued and then reports the end.
    _events.add(PlaybackEnded(session: _live));
  }

  @override
  Future<void> stop() async {
    stops++;
    _events.add(PlaybackEnded(session: _live));
  }
}

/// A real ADTS stream of [count] variable-length frames.
({Uint8List bytes, List<Uint8List> units}) framedStream(int count) {
  final bytes = BytesBuilder();
  final units = <Uint8List>[];
  for (var i = 0; i < count; i++) {
    final payload = Uint8List(90 + (i * 53) % 140);
    for (var j = 0; j < payload.length; j++) {
      payload[j] = (i * 17 + j) & 0xFF;
    }
    units.add(payload);
    bytes.add(
      adtsFrame(
        profile: 1,
        frequencyIndex: 4,
        channelConfiguration: 1,
        payload: payload,
      ),
    );
  }
  return (bytes: bytes.toBytes(), units: units);
}

void main() {
  late LiveRepositoryFixture fixture;

  setUp(() async {
    fixture = await LiveRepositoryFixture.create();
  });

  tearDown(() => fixture.dispose());

  /// Creates a space, seals [stream] into it as a recording, and returns the
  /// live repository plus the reference to that recording.
  Future<({SpaceRepositoryImpl repository, RecordRef ref})> spaceWithRecording(
    Uint8List stream, {
    int durationMs = 1000,
    String name = '',
    String secret = 'секрет відтворення',
  }) async {
    final repository = fixture.repository();
    final created = await repository.create(secret.codeUnits);
    expect(created.isRight(), isTrue, reason: 'the space must be creatable');

    final workspace = repository.workspace!;
    final id = workspace.newRecordId();
    final sink = workspace.beginAudio(id: id, now: DateTime(2026, 8, 31));
    expect(sink.append(Uint8List.fromList(stream)), isTrue);
    expect(
      sink.finish(
        durationMs: durationMs,
        codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
      ),
      isTrue,
    );
    if (name.isNotEmpty) {
      expect(workspace.renameRecord(id: id, name: name), isTrue);
    }
    return (repository: repository, ref: RecordRef(id));
  }

  group('the repository is constructed in a test at all', () {
    test('and it reads a recording the session actually holds', () async {
      final stream = framedStream(12);
      final space = await spaceWithRecording(
        stream.bytes,
        durationMs: 279,
        name: 'розмова по рації',
      );
      final player = _FakePlayer();
      final playback = PlaybackRepositoryImpl(
        session: space.repository,
        player: player,
      );

      final opened = await playback.open(space.ref);
      expect(opened.isRight(), isTrue);
      opened.match((_) => fail('must open'), (subject) {
        expect(subject.total, const Duration(milliseconds: 279));
        expect(subject.name, 'розмова по рації');
      });

      await space.repository.closeSpace();
    });

    test(
      'a reference to a recording that is not there is the one failure',
      () async {
        final space = await spaceWithRecording(framedStream(4).bytes);
        final playback = PlaybackRepositoryImpl(
          session: space.repository,
          player: _FakePlayer(),
        );

        // Reachable without a bug: the space can be closed by `onPause` between
        // the list being drawn and the row being tapped.
        final absent = RecordRef(Uint8List(16));
        expect((await playback.open(absent)).isLeft(), isTrue);
        expect((await playback.play(absent)).isLeft(), isTrue);

        await space.repository.closeSpace();
      },
    );
  });

  group('the access units reach the decoder whole and in order', () {
    test(
      'every frame is delivered, header stripped, payload byte-exact',
      () async {
        // Framing is what makes that possible and its absence is what made every
        // earlier recording undecodable.
        final stream = framedStream(40);
        final space = await spaceWithRecording(stream.bytes);
        final player = _FakePlayer();
        final playback = PlaybackRepositoryImpl(
          session: space.repository,
          player: player,
        );

        final played = await playback.play(space.ref);
        expect(played.isRight(), isTrue);

        expect(player.starts, 1);
        expect(
          player.startedWith,
          Uint8List.fromList(<int>[0x12, 0x08]),
          reason: 'the decoder is configured from the record own csd',
        );
        expect(player.fed.length, stream.units.length);
        for (var i = 0; i < stream.units.length; i++) {
          expect(
            player.fed[i],
            stream.units[i],
            reason: 'access unit $i must arrive whole and unshifted',
          );
        }
        expect(player.ends, 1, reason: 'the decoder must be told the end came');

        await space.repository.closeSpace();
      },
    );

    test(
      'a stream that spans several extent blocks still splits correctly',
      () async {
        // The case a single-block fixture cannot reach: frames that straddle a 64
        // KiB boundary. The carry in `_walk` and `_feed` exists for exactly this,
        // and without a multi-block fixture nothing would exercise it.
        final stream = framedStream(1200);
        expect(
          stream.bytes.length,
          greaterThan(65536),
          reason: 'the fixture must actually cross a block boundary',
        );
        final space = await spaceWithRecording(stream.bytes);
        final player = _FakePlayer();
        final playback = PlaybackRepositoryImpl(
          session: space.repository,
          player: player,
        );

        expect((await playback.play(space.ref)).isRight(), isTrue);
        expect(player.fed.length, stream.units.length);
        expect(player.fed.first, stream.units.first);
        expect(player.fed.last, stream.units.last);

        await space.repository.closeSpace();
      },
    );

    test('seeking starts on a frame boundary, never mid-unit', () async {
      // An access unit fed from its middle decodes to noise, and a decoder
      // given noise does not report it.
      final stream = framedStream(100);
      final space = await spaceWithRecording(stream.bytes);
      final player = _FakePlayer();
      final playback = PlaybackRepositoryImpl(
        session: space.repository,
        player: player,
      );

      // Frame 43 begins at 43 × 1024 ÷ 44 100 s ≈ 998.5 ms.
      const from = Duration(milliseconds: 1000);
      expect((await playback.play(space.ref, from: from)).isRight(), isTrue);

      final expectedFirst =
          from.inMicroseconds * 44100 ~/ (aacSamplesPerFrame * 1000000);
      expect(player.fed.length, stream.units.length - expectedFirst);
      expect(
        player.fed.first,
        stream.units[expectedFirst],
        reason: 'playback must resume on a whole access unit',
      );

      await space.repository.closeSpace();
    });

    test(
      'a short accept re-offers the remainder — no unit is dropped',
      () async {
        // The bridge returned its remaining capacity and silently discarded
        // everything it could not fit; this repository read that as success and
        // called `endOfStream`.
        final stream = framedStream(300);
        final space = await spaceWithRecording(stream.bytes);
        final player = _FakePlayer()
          ..acceptPerCall = 5
          ..stallCalls = 3;
        final playback = PlaybackRepositoryImpl(
          session: space.repository,
          player: player,
        );

        expect((await playback.play(space.ref)).isRight(), isTrue);
        expect(
          player.fed.length,
          stream.units.length,
          reason:
              'every access unit must reach the decoder, however many calls '
              'it takes — a short accept is backpressure, not permission to '
              'move on',
        );
        for (var i = 0; i < stream.units.length; i++) {
          expect(
            player.fed[i],
            stream.units[i],
            reason: 'unit $i arrived out of order or altered',
          );
        }
        expect(player.ends, 1);

        await space.repository.closeSpace();
      },
    );

    test('a bridge that reports no session stops the feed', () async {
      final space = await spaceWithRecording(framedStream(200).bytes);
      final player = _FakePlayer()..acceptPerCall = 3;
      final playback = PlaybackRepositoryImpl(
        session: space.repository,
        player: player,
      );

      final playing = playback.play(space.ref);
      await playback.stop();
      await playing;

      expect(player.fed.length, lessThan(200));
      await space.repository.closeSpace();
    });

    test('dragging the slider to the very end plays, it does not fail '
        '', () async {
      // The end of the recording and the end of the frame table are two
      // measurements and need not meet. `durationMs` counts the PCM the encoder
      // consumed; the table counts the frames it emitted.
      final stream = framedStream(40);
      final space = await spaceWithRecording(stream.bytes, durationMs: 1000);
      final player = _FakePlayer();
      final playback = PlaybackRepositoryImpl(
        session: space.repository,
        player: player,
      );

      final played = await playback.play(
        space.ref,
        from: const Duration(seconds: 1),
      );
      expect(
        played.isRight(),
        isTrue,
        reason: 'a seek to the recording own duration must play, not fail',
      );
      expect(
        player.fed,
        isNotEmpty,
        reason: 'it must land on the last frame rather than on nothing',
      );
      expect(player.fed.last, stream.units.last);

      await space.repository.closeSpace();
    });

    test('a seek past the end is the one failure, not silence', () async {
      final space = await spaceWithRecording(framedStream(10).bytes);
      final playback = PlaybackRepositoryImpl(
        session: space.repository,
        player: _FakePlayer(),
      );
      expect(
        (await playback.play(
          space.ref,
          from: const Duration(hours: 1),
        )).isLeft(),
        isTrue,
      );
      await space.repository.closeSpace();
    });
  });

  group('a stream that is not framed refuses to play', () {
    test('the concatenation the product used to write is refused', () async {
      // Raw access units with no delimiter — exactly what every recording
      // written before `format_version` 2 contains. The decoder must never be
      // started on it.
      final unframed = BytesBuilder();
      for (final unit in framedStream(20).units) {
        unframed.add(unit);
      }
      final space = await spaceWithRecording(unframed.toBytes());
      final player = _FakePlayer();
      final playback = PlaybackRepositoryImpl(
        session: space.repository,
        player: player,
      );

      expect((await playback.play(space.ref)).isLeft(), isTrue);
      expect(
        player.starts,
        0,
        reason: 'an unframed stream must not reach the decoder at all',
      );
      expect(player.fed, isEmpty);

      await space.repository.closeSpace();
    });

    test('a truncated final frame refuses the whole recording', () async {
      final stream = framedStream(30);
      final space = await spaceWithRecording(
        Uint8List.sublistView(stream.bytes, 0, stream.bytes.length - 9),
      );
      final player = _FakePlayer();
      final playback = PlaybackRepositoryImpl(
        session: space.repository,
        player: player,
      );

      expect((await playback.play(space.ref)).isLeft(), isTrue);
      expect(player.starts, 0);

      await space.repository.closeSpace();
    });

    test(
      'a stream whose codec disagrees with the stored csd is refused',
      () async {
        // The record says 44 100 mono; the stream says 32 000.
        final bytes = BytesBuilder();
        for (var i = 0; i < 6; i++) {
          bytes.add(
            adtsFrame(
              profile: 1,
              frequencyIndex: 5,
              channelConfiguration: 1,
              payload: Uint8List(100),
            ),
          );
        }
        final space = await spaceWithRecording(bytes.toBytes());
        final player = _FakePlayer();
        final playback = PlaybackRepositoryImpl(
          session: space.repository,
          player: player,
        );

        expect((await playback.play(space.ref)).isLeft(), isTrue);
        expect(player.starts, 0);

        await space.repository.closeSpace();
      },
    );

    test('a decoder that will not start is the one failure too', () async {
      final space = await spaceWithRecording(framedStream(8).bytes);
      final player = _FakePlayer()..startSucceeds = false;
      final playback = PlaybackRepositoryImpl(
        session: space.repository,
        player: player,
      );

      expect((await playback.play(space.ref)).isLeft(), isTrue);
      expect(player.fed, isEmpty);

      await space.repository.closeSpace();
    });
  });

  group('playing writes nothing [test kind 3]', () {
    test('the container is byte-identical before and after playback', () async {
      // Write-shape invariant. Playback opens, decrypts and reads — and must
      // not queue a single block.
      final space = await spaceWithRecording(framedStream(50).bytes);
      // Commits and zeroes: the recording has to be on disk before the
      // byte-for-byte comparison below can mean anything.
      await space.repository.closeSpace();

      final reopened = fixture.repository();
      final opened = await reopened.open('секрет відтворення'.codeUnits);
      expect(opened.isRight(), isTrue);

      final before = fixture.containerFile.readAsBytesSync();
      final ref = RecordRef(
        (reopened.workspace!.contentRecords.whereType<AudioRecord>().single).id,
      );
      final playback = PlaybackRepositoryImpl(
        session: reopened,
        player: _FakePlayer(),
      );
      expect((await playback.play(ref)).isRight(), isTrue);
      await playback.stop();

      final after = fixture.containerFile.readAsBytesSync();
      expect(
        after,
        before,
        reason: 'playing a recording must not write one byte',
      );

      await reopened.closeSpace();
    });
  });

  group('stopping', () {
    test('a stop mid-stream ends the feed rather than finishing it', () async {
      // The generation guard: a feed loop that is mid-extent when the user
      // leaves must stop reading, not run to completion against a decoder that
      // is already gone.
      final stream = framedStream(600);
      final space = await spaceWithRecording(stream.bytes);
      final player = _FakePlayer();
      final playback = PlaybackRepositoryImpl(
        session: space.repository,
        player: player,
      );

      final playing = playback.play(space.ref);
      await playback.stop();
      await playing;

      expect(
        player.fed.length,
        lessThan(stream.units.length),
        reason: 'the feed must abandon, not run to the end',
      );
      expect(player.stops, greaterThan(0));

      await space.repository.closeSpace();
    });
  });

  group('every failure before the first sound reads the same container '
      '', () {
    // The fix drains the stream to the end even after it has been refused, so a
    // recording that goes bad in its last block does not fail later than one
    // that goes bad in its first.

    /// Seals one recording per entry of [streams] into a single space, commits,
    /// reopens, and returns a reference and an object size for each.
    Future<
      ({SpaceRepositoryImpl repository, List<RecordRef> refs, List<int> blocks})
    >
    committed(List<Uint8List> streams) async {
      const secret = 'секрет рівномірності';
      final repository = fixture.repository();
      expect(
        (await repository.create(secret.codeUnits)).isRight(),
        isTrue,
        reason: 'the space must be creatable',
      );

      final workspace = repository.workspace!;
      final ids = <Uint8List>[];
      for (final stream in streams) {
        final id = workspace.newRecordId();
        final sink = workspace.beginAudio(id: id, now: DateTime(2026, 9, 2));
        expect(
          sink.append(Uint8List.fromList(stream)),
          isTrue,
          reason: 'the fixture container must hold the recording',
        );
        expect(
          sink.finish(
            durationMs: 1000,
            codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
          ),
          isTrue,
        );
        ids.add(id);
      }
      await repository.closeSpace();

      final reopened = fixture.repository();
      expect(
        (await reopened.open(secret.codeUnits)).isRight(),
        isTrue,
        reason: 'the space must reopen for the reads to be file reads',
      );
      final records = reopened.workspace!.contentRecords
          .whereType<AudioRecord>()
          .toList();

      final refs = <RecordRef>[];
      final blocks = <int>[];
      for (final id in ids) {
        final record = records.singleWhere(
          (r) => RecordRef(r.id) == RecordRef(id),
        );
        refs.add(RecordRef(record.id));
        blocks.add(record.extents.fold<int>(0, (total, e) => total + e.blocks));
      }
      return (repository: reopened, refs: refs, blocks: blocks);
    }

    /// Block reads issued while [action] runs, on the handle the session holds.
    Future<int> readsDuring(Future<void> Function() action) async {
      final handle = fixture.source.last!;
      final before = handle.blocksRead;
      await action();
      return handle.blocksRead - before;
    }

    /// Reads that one refused playback of [ref] costs.
    Future<int> refusedReads(SpaceRepositoryImpl session, RecordRef ref) =>
        readsDuring(() async {
          final played = await PlaybackRepositoryImpl(
            session: session,
            player: _FakePlayer(),
          ).play(ref);
          expect(
            played.isLeft(),
            isTrue,
            reason: 'this fixture must refuse, or it measures a success',
          );
        });

    /// Where frame [index] starts in the stream `framedStream` built.
    int offsetOfFrame(List<Uint8List> units, int index) {
      var offset = 0;
      for (var i = 0; i < index; i++) {
        offset += adtsHeaderBytes + units[i].length;
      }
      return offset;
    }

    Uint8List brokenAtFrame(
      ({Uint8List bytes, List<Uint8List> units}) stream,
      int index,
    ) {
      final copy = Uint8List.fromList(stream.bytes);
      copy[offsetOfFrame(stream.units, index)] = 0x00;
      return copy;
    }

    test(
      'a refusal in the first block costs the same as one in the last',
      () async {
        final stream = framedStream(700);
        final space = await committed(<Uint8List>[
          brokenAtFrame(stream, 0),
          brokenAtFrame(stream, 690),
        ]);

        // The premise, asserted rather than assumed.
        expect(
          space.blocks.first,
          greaterThan(1),
          reason: 'the fixture must span several blocks or it proves nothing',
        );

        final early = await refusedReads(space.repository, space.refs[0]);
        final late = await refusedReads(space.repository, space.refs[1]);

        expect(
          early,
          late,
          reason:
              'a recording that goes bad in its first block and one that '
              'goes bad in its last must cost the same read',
        );
        expect(
          early,
          space.blocks[0],
          reason: 'and that cost is exactly one pass over the object',
        );

        await space.repository.closeSpace();
      },
    );

    test(
      'the counter can tell two amounts of work apart [negative control]',
      () async {
        // Without this the test above is consistent with a broken counter. A
        // number that never moves is equal to itself on every path.
        final space = await committed(<Uint8List>[
          brokenAtFrame(framedStream(60), 0),
          brokenAtFrame(framedStream(700), 0),
        ]);
        expect(
          await refusedReads(space.repository, space.refs[0]),
          lessThan(await refusedReads(space.repository, space.refs[1])),
          reason:
              'a longer recording must cost more reads, or the instrument '
              'is measuring nothing',
        );
        await space.repository.closeSpace();
      },
    );

    test('every pre-sound cause costs exactly one pass', () async {
      final good = framedStream(700);
      final raw = BytesBuilder();
      for (final unit in good.units) {
        raw.add(unit);
      }

      final causes = <String>[
        'not framed at all',
        'refused mid-stream',
        'a truncated final frame',
      ];
      final space = await committed(<Uint8List>[
        raw.toBytes(),
        brokenAtFrame(good, 350),
        Uint8List.sublistView(good.bytes, 0, good.bytes.length - 9),
      ]);

      for (var i = 0; i < causes.length; i++) {
        expect(
          await refusedReads(space.repository, space.refs[i]),
          space.blocks[i],
          reason:
              '${causes[i]} must cost one pass over the object, no more '
              'and no less',
        );
      }
      await space.repository.closeSpace();
    });

    test('a decoder that will not start costs one pass too', () async {
      // The cause that gets past the walk: everything was well-formed and the
      // platform refused. It must not be cheaper or dearer than a stream that
      // was refused, or the difference names it.
      final space = await committed(<Uint8List>[framedStream(700).bytes]);
      final reads = await readsDuring(() async {
        expect(
          (await PlaybackRepositoryImpl(
            session: space.repository,
            player: _FakePlayer()..startSucceeds = false,
          ).play(space.refs.single)).isLeft(),
          isTrue,
        );
      });
      expect(reads, space.blocks.single);
      await space.repository.closeSpace();
    });

    test('a block that will not decrypt costs one pass, like every other '
        'cause', () async {
      const secret = 'секрет пошкодженого блока';
      final repository = fixture.repository();
      expect((await repository.create(secret.codeUnits)).isRight(), isTrue);
      final workspace = repository.workspace!;
      final id = workspace.newRecordId();
      final sink = workspace.beginAudio(id: id, now: DateTime(2026, 9, 2));
      expect(sink.append(framedStream(700).bytes), isTrue);
      expect(
        sink.finish(
          durationMs: 1000,
          codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
        ),
        isTrue,
      );
      await repository.closeSpace();

      final reopened = fixture.repository();
      expect((await reopened.open(secret.codeUnits)).isRight(), isTrue);
      final record = reopened.workspace!.contentRecords
          .whereType<AudioRecord>()
          .single;
      final positions = record.extents.expand((e) => e.positions).toList();
      final blocks = positions.length;
      await reopened.closeSpace(commit: false);

      // The object's first block, so a failure that stops there is visibly
      // cheaper than a full pass.
      final bytes = fixture.containerFile.readAsBytesSync();
      bytes[positions.first * 65536 + 40] ^= 0xFF;
      fixture.containerFile.writeAsBytesSync(bytes);

      final damaged = fixture.repository();
      expect((await damaged.open(secret.codeUnits)).isRight(), isTrue);
      final again = damaged.workspace!.contentRecords
          .whereType<AudioRecord>()
          .single;
      expect(
        again.extents.expand((e) => e.positions).toList(),
        positions,
        reason: 'the damaged block must still be one of the object own',
      );

      final reads = await refusedReads(damaged, RecordRef(again.id));
      expect(
        reads,
        blocks,
        reason:
            'a block that will not decrypt must cost the same pass as '
            'every other pre-sound failure — anything less names the '
            'position of the damage',
      );
      // The premise that makes the line above an assertion rather than a
      // coincidence: the damage is in the first block, so stopping at it would
      // read one block where a full pass reads several.
      expect(
        blocks,
        greaterThan(1),
        reason: 'a single-block object cannot tell the two apart',
      );
      await damaged.closeSpace(commit: false);
    });
  });
}
