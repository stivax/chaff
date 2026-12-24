/// The real `RecordingRepositoryImpl`, over the real session and the real
/// platform channels.
@Timeout(Duration(minutes: 3))
@TestOn('vm')
library;

import 'dart:async';

import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/platform/adts.dart';
import 'package:chaff/core/platform/capture.dart';
import 'package:chaff/features/audio/data/repositories/recording_repository_impl.dart';
import 'package:chaff/features/audio/domain/repositories/recording_repository.dart';
import 'package:chaff/features/space/data/repositories/record_repository_impl.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../core/platform/adts_suite.dart' show adtsStreamOf;
import '../../support/live_repository.dart';

/// `csd-0` for AAC-LC 44.1 kHz mono.
final Uint8List _csd = Uint8List.fromList(<int>[0x12, 0x08]);

/// The encoder, as far as the repository can tell: the two production channels
/// with a test on the other end of them.
class _Microphone {
  _Microphone() {
    _messenger.setMockMethodCallHandler(_methods, (call) async {
      switch (call.method) {
        case 'start':
          startCalls++;
          // The real encoder emits `csd-0` first and almost at once — here,
          // from inside the call, which is the earliest a platform can.
          onStart?.call();
          running = startAnswer;
          return startAnswer;
        case 'stop':
          stopCalls++;
          stopOrder.add('stop');
          await stopGate?.future;
          // What the bridge does after it answers `AudioBridge.kt`: `stop()`
          // joins the worker, the encoder's flush posts the tail to the main
          // looper, and `endOfStream` is posted behind it — so all three reach
          // Dart after this reply.
          final events = sink;
          final wasRunning = running;
          running = false;
          final late = List<Uint8List>.of(tail);
          tail.clear();
          if (events != null && wasRunning) {
            Timer(tailDelay, () {
              // On the wire as well, so they cannot fall behind the end below:
              // the mock sink delivers through a controller of its own, a
              // microtask later than a message sent directly.
              for (final frame in late) {
                _messenger.handlePlatformMessage(
                  _frames.name,
                  const StandardMethodCodec().encodeSuccessEnvelope(
                    <String, Object?>{'bytes': frame, 'kind': 'frame'},
                  ),
                  (_) {},
                );
              }
              if (endsStream) {
                // The wire form of `endOfStream`, not the mock's method.
                // `setMockStreamHandler` keeps one controller per channel, and
                // its `endOfStream()` closes that controller for good, so the
                // next recording's frames would have nowhere to go.
                _messenger.handlePlatformMessage(_frames.name, null, (_) {});
              }
            });
          }
          return durationMs;
        default:
          return null;
      }
    });
    _messenger.setMockStreamHandler(
      _frames,
      MockStreamHandler.inline(
        onListen: (_, events) {
          sink = events;
          listens++;
        },
        onCancel: (_) {
          sink = null;
          cancels++;
          stopOrder.add('cancel');
        },
      ),
    );
    _messenger.setMockMethodCallHandler(_permissions, (call) async {
      permissionCalls.add(
        '${call.method}:'
        '${(call.arguments as Map<Object?, Object?>)['name']}',
      );
      return permissionAnswer;
    });
  }

  static const MethodChannel _methods = MethodChannel(
    'ua.chaff.notebook/audio',
  );
  static const EventChannel _frames = EventChannel(
    'ua.chaff.notebook/audio/frames',
  );
  static const MethodChannel _permissions = MethodChannel(
    'ua.chaff.notebook/permissions',
  );

  static TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  bool startAnswer = true;

  /// Whether the bridge holds a session — `session != null` in
  /// `AudioBridge.kt`.
  bool running = false;

  /// Emitted from inside the `start` call, for the one test whose subject is
  /// when the repository subscribed.
  void Function()? onStart;
  bool permissionAnswer = true;
  int durationMs = 0;

  /// When set, the `stop` reply waits on it — the bridge's worker join, which
  /// can take up to two seconds.
  Completer<void>? stopGate;

  /// Frames the encoder still holds when `stop` arrives.
  final List<Uint8List> tail = <Uint8List>[];

  /// How long after the reply the tail and the end arrive.
  Duration tailDelay = Duration.zero;

  /// Whether the bridge posts `endOfStream` after the tail. A worker that died
  /// does not; the repository must not wait for it for ever.
  bool endsStream = true;

  final List<String> stopOrder = <String>[];

  int startCalls = 0;
  int stopCalls = 0;
  int listens = 0;
  int cancels = 0;
  final List<String> permissionCalls = <String>[];

  /// The live event sink, or `null` while nothing is subscribed.
  MockStreamHandlerEventSink? sink;

  /// One turn of the event loop, which is what a platform event costs to
  /// deliver through the test messenger.
  static Future<void> pump() => Future<void>.delayed(Duration.zero);

  /// Waits for the repository's own `listen` to arrive.
  Future<MockStreamHandlerEventSink> awaitSink() async {
    for (var i = 0; i < 64 && sink == null; i++) {
      await pump();
    }
    final events = sink;
    if (events == null) {
      throw StateError(
        'no subscription arrived on ${_frames.name} — the repository must '
        'subscribe before start(), and a test that guessed at the timing '
        'would be asserting the clock',
      );
    }
    return events;
  }

  Future<void> feed(Uint8List bytes, {bool codecConfig = false}) async {
    (await awaitSink()).success(<String, Object?>{
      'bytes': bytes,
      'kind': codecConfig ? 'csd' : 'frame',
    });
    await pump();
  }

  void dispose() {
    _messenger.setMockMethodCallHandler(_methods, null);
    _messenger.setMockStreamHandler(_frames, null);
    _messenger.setMockMethodCallHandler(_permissions, null);
  }
}

/// An encoder whose stream's cancel never completes — a single- subscription
/// stream, whose `cancel()` returns `onCancel`'s own future.
class _HangingCapture extends AudioCapture {
  final StreamController<AudioChunk> frames = StreamController<AudioChunk>(
    onCancel: () => Completer<void>().future,
  );

  @override
  Stream<AudioChunk> get chunks => frames.stream;

  @override
  Future<bool> start() async => true;

  @override
  Future<Duration> stop() async {
    // The encoder's tail is flushed and the stream ends — as the bridge does.
    scheduleMicrotask(() => frames.close());
    return const Duration(milliseconds: 700);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LiveRepositoryFixture fixture;
  late SpaceRepositoryImpl session;
  late _Microphone microphone;
  late RecordingRepository recordings;

  setUp(() async {
    fixture = await LiveRepositoryFixture.create();
    microphone = _Microphone();
    session = fixture.repository();
    expect((await session.create('запис'.codeUnits)).isRight(), isTrue);
    // Wired exactly as `registerAudio()` wires it.
    recordings = RecordingRepositoryImpl(
      session: session,
      capture: AudioCapture(),
      permissions: const CapturePermissions(),
    );
  });

  tearDown(() async {
    await recordings.discard();
    await session.closeSpace();
    microphone.dispose();
    fixture.dispose();
  });

  Future<List<SpaceRecord>> rows() async =>
      (await RecordRepositoryImpl(session: session).records()).getOrElse(
        (_) => throw StateError('the space is open, so this cannot fail'),
      );

  List<AudioRecord> storedAudio() =>
      session.workspace!.contentRecords.whereType<AudioRecord>().toList();

  test('a recording reaches the space, and comes back off the disk as the '
      'frames it went in as', () async {
    final stream = adtsStreamOf(37);
    microphone.durationMs = 4916;

    expect((await recordings.start()).isRight(), isTrue);
    expect(microphone.startCalls, 1);
    await microphone.feed(_csd, codecConfig: true);
    // In two chunks, because the encoder delivers access units as it has them
    // and a fixture of one chunk would never exercise the buffer's seam.
    await microphone.feed(Uint8List.sublistView(stream, 0, 900));
    await microphone.feed(Uint8List.sublistView(stream, 900));

    expect((await recordings.stop()).isRight(), isTrue);
    expect(microphone.stopCalls, 1);
    expect(
      microphone.cancels,
      1,
      reason: 'the subscription is cancelled, or the next recording has two',
    );

    final listed = await rows();
    expect(listed.length, 1);
    expect(listed.single.kind, RecordKind.audio);
    expect(
      listed.single.duration,
      const Duration(milliseconds: 4916),
      reason: 'the encoder measured it from its sample count, not the clock',
    );

    final record = storedAudio().single;
    expect(record.codecConfig, _csd);
    await session.closeSpace();

    final reopened = fixture.repository();
    addTearDown(reopened.closeSpace);
    expect((await reopened.open('запис'.codeUnits)).isRight(), isTrue);
    final reread = reopened.workspace!.contentRecords
        .whereType<AudioRecord>()
        .single;
    final bytes = await reopened.workspace!.readObject(reread);

    expect(bytes, isNotNull);
    expect(bytes!.length, stream.length);
    // The parser, not a comparison.
    final parsed = parseAdts(bytes);
    expect(parsed, isNotNull);
    expect(parsed!.frames.length, 37);
    expect(
      parseAdts(Uint8List.sublistView(bytes, 0, bytes.length - 3)),
      isNull,
      reason:
          'the negative control: a stream cut mid-frame must be refused, or '
          'the assertion above is about a parser that accepts anything',
    );
  });

  test('without csd-0 nothing is stored, and that is the positive control\'s '
      'twin', () async {
    // The refusal first.
    expect((await recordings.start()).isRight(), isTrue);
    await microphone.feed(adtsStreamOf(12));
    expect(
      (await recordings.stop()).isLeft(),
      isTrue,
      reason: 'a record that fails at playback is worse than none',
    );
    expect(storedAudio(), isEmpty);
    expect(await rows(), isEmpty);

    expect((await recordings.start()).isRight(), isTrue);
    await microphone.feed(_csd, codecConfig: true);
    await microphone.feed(adtsStreamOf(12));
    expect((await recordings.stop()).isRight(), isTrue);
    expect(storedAudio().length, 1);
  });

  /// Commits the session and reads what the next open finds — the one question
  /// every interruption test is about.
  Future<List<AudioRecord>> committedAudio() async {
    await session.closeSpace();
    final reopened = fixture.repository();
    addTearDown(reopened.closeSpace);
    expect((await reopened.open('запис'.codeUnits)).isRight(), isTrue);
    return reopened.workspace!.contentRecords.whereType<AudioRecord>().toList();
  }

  test('keep() and the close in the same turn: the commit waits for the '
      'record', () async {
    microphone.durationMs = 39000;
    expect((await recordings.start()).isRight(), isTrue);
    await microphone.feed(_csd, codecConfig: true);
    await microphone.feed(adtsStreamOf(20));

    // `_leaveSpace()`'s shape exactly: no `await` between the two.
    final gate = microphone.stopGate = Completer<void>();
    final kept = recordings.keep();
    var closedBeforeStop = false;
    final closed = session.closeSpace().then((_) {
      closedBeforeStop = !gate.isCompleted;
    });
    Timer(const Duration(milliseconds: 600), gate.complete);
    await closed;

    expect(
      closedBeforeStop,
      isFalse,
      reason: 'the commit ran while the recording was still finishing',
    );
    expect(await kept, isTrue);
    final records = await committedAudio();
    expect(records.length, 1, reason: 'what was kept survives the commit');
    expect(
      records.single.durationMs,
      39000,
      reason: "the encoder's count, not the screen's clock",
    );
  });

  test('keep() waits for the encoder\'s tail before the record is made '
      '', () async {
    microphone.durationMs = 1300;
    final stream = adtsStreamOf(30);
    expect((await recordings.start()).isRight(), isTrue);
    await microphone.feed(_csd, codecConfig: true);
    await microphone.feed(Uint8List.sublistView(stream, 0, 700));
    // The rest is still in the codec when the pause arrives.
    microphone.tail.add(Uint8List.sublistView(stream, 700));
    microphone.tailDelay = const Duration(milliseconds: 50);

    unawaited(recordings.keep());
    await session.closeSpace();

    final record = (await committedAudio()).single;
    expect(
      record.byteLength,
      stream.length,
      reason:
          'the tail arrives after the native stop answers; a keep that '
          'finished the sink before it cut the last frames off',
    );
    expect(record.durationMs, 1300);
  });

  test('a pause while the stop is in flight keeps the recording once, with '
      'its length', () async {
    microphone.durationMs = 8200;
    expect((await recordings.start()).isRight(), isTrue);
    await microphone.feed(_csd, codecConfig: true);
    await microphone.feed(adtsStreamOf(25));
    microphone.tailDelay = const Duration(milliseconds: 50);

    // The user pressed stop; the call arrives while it waits for the tail.
    final stopping = recordings.stop();
    await _Microphone.pump();
    final kept = recordings.keep();
    final closed = session.closeSpace();

    await closed;
    final records = await committedAudio();
    expect(records.length, 1);
    expect(
      records.single.durationMs,
      8200,
      reason:
          'the pause used to finish the sink first with the clock the stop '
          'had already cleared — a record of 0 ms',
    );
    expect((await stopping).isRight(), isTrue);
    expect(await kept, isTrue, reason: 'joined, not a second finish');
  });

  test('the microphone is told to stop before the stream is cancelled, in '
      'the same turn', () async {
    expect((await recordings.start()).isRight(), isTrue);
    await microphone.feed(_csd, codecConfig: true);
    await microphone.feed(adtsStreamOf(5));

    unawaited(recordings.keep());
    expect(
      microphone.stopCalls,
      1,
      reason:
          'no await between the lifecycle callback and the native stop — a '
          'cancel that hangs must not hold the microphone open',
    );
    await session.closeSpace();
    expect(microphone.stopOrder.first, 'stop');
  });

  test('discard() stops the microphone before it cancels the stream, in the '
      'same turn', () async {
    expect((await recordings.start()).isRight(), isTrue);
    await microphone.feed(adtsStreamOf(5));

    final discarding = recordings.discard();
    expect(microphone.stopCalls, 1);
    await discarding;
    expect(microphone.stopOrder.first, 'stop');
  });

  test('a stream that never ends costs the tail, never the commit '
      '', () async {
    microphone.durationMs = 60000;
    microphone.endsStream = false;
    expect((await recordings.start()).isRight(), isTrue);
    await microphone.feed(_csd, codecConfig: true);
    await microphone.feed(adtsStreamOf(43)); // ≈ 1 s at 44.1 kHz

    final clock = Stopwatch()..start();
    unawaited(recordings.keep());
    await session.closeSpace();
    expect(
      clock.elapsed,
      lessThan(
        RecordingRepositoryImpl.finishLimit + const Duration(seconds: 1),
      ),
    );

    final record = (await committedAudio()).single;
    expect(
      record.durationMs,
      lessThan(2000),
      reason:
          'with no end seen, the encoder has counted samples that are not in '
          'the record; the length is what the record holds',
    );
  });

  test('keep() with nothing recorded stores nothing, and says so', () async {
    expect(await recordings.keep(), isFalse);
    expect(storedAudio(), isEmpty);

    expect((await recordings.start()).isRight(), isTrue);
    await microphone.feed(adtsStreamOf(8)); // frames, no csd-0
    expect(
      await recordings.keep(),
      isFalse,
      reason: 'the codec check refuses here exactly as it refuses in stop()',
    );
    expect(storedAudio(), isEmpty);
  });

  test('discard() stores nothing and releases the microphone', () async {
    expect((await recordings.start()).isRight(), isTrue);
    await microphone.feed(_csd, codecConfig: true);
    await microphone.feed(adtsStreamOf(15));

    await recordings.discard();

    expect(storedAudio(), isEmpty);
    expect(await rows(), isEmpty);
    expect(microphone.stopCalls, 1);
    expect(microphone.cancels, 1);
  });

  test('the control pressed twice records twice', () async {
    // A second recording starts from state the first one left behind — the
    // sink, the subscription and the `csd-0` field. A suite that records once
    // passes on a repository that can only ever record once.
    for (final length in <int>[11, 23]) {
      expect((await recordings.start()).isRight(), isTrue);
      await microphone.feed(_csd, codecConfig: true);
      await microphone.feed(adtsStreamOf(length));
      expect((await recordings.stop()).isRight(), isTrue);
    }

    expect(storedAudio().length, 2);
    expect(microphone.startCalls, 2);
    expect(microphone.stopCalls, 2);
    expect(
      microphone.listens,
      2,
      reason:
          'each recording subscribes for itself, and the first `csd-0` must '
          'not be the second recording\'s',
    );

    final ids = storedAudio().map((record) => record.id.toList()).toList();
    expect(ids[0], isNot(ids[1]), reason: 'two records, not one overwritten');
  });

  test('a second start while one is running is refused, and costs the first '
      'nothing', () async {
    expect((await recordings.start()).isRight(), isTrue);
    await microphone.feed(_csd, codecConfig: true);
    await microphone.feed(adtsStreamOf(14));

    expect(
      (await recordings.start()).isLeft(),
      isTrue,
      reason: 'one sink, one microphone holder',
    );
    expect(
      microphone.startCalls,
      1,
      reason: 'the platform was not asked twice',
    );

    // The recording in progress is untouched: it still stops and still stores.
    microphone.durationMs = 1234;
    expect((await recordings.stop()).isRight(), isTrue);
    expect(storedAudio().length, 1);
    expect(storedAudio().single.durationMs, 1234);
  });

  test(
    'a platform that will not start leaves nothing holding the microphone',
    () async {
      microphone.startAnswer = false;

      expect((await recordings.start()).isLeft(), isTrue);
      expect(microphone.startCalls, 1);
      expect(
        microphone.stopCalls,
        1,
        reason: 'start() discards on refusal, and discard() releases',
      );
      expect(microphone.cancels, 1);
      expect(storedAudio(), isEmpty);

      microphone.startAnswer = true;
      microphone.durationMs = 900;
      expect((await recordings.start()).isRight(), isTrue);
      await microphone.feed(_csd, codecConfig: true);
      await microphone.feed(adtsStreamOf(9));
      expect((await recordings.stop()).isRight(), isTrue);
      expect(storedAudio().length, 1);
    },
  );

  test('the subscription is in place before start, so an immediate csd-0 is '
      'not lost', () async {
    // The encoder emits `csd-0` first and almost at once; two bytes lost here
    // are a recording that cannot be decoded at all, with the failure appearing
    // only at playback.
    final stream = adtsStreamOf(19);
    microphone.onStart = () {
      microphone.sink?.success(<String, Object?>{'bytes': _csd, 'kind': 'csd'});
    };
    microphone.durationMs = 2100;

    expect((await recordings.start()).isRight(), isTrue);
    await microphone.feed(stream);
    expect(
      (await recordings.stop()).isRight(),
      isTrue,
      reason:
          'the csd-0 arrived while start() was still running, which is the '
          'only moment the real encoder offers it',
    );
    expect(storedAudio().length, 1);
    expect(storedAudio().single.codecConfig, _csd);
  });

  test('requestMicrophone asks for the microphone and nothing else', () async {
    expect(await recordings.requestMicrophone(), isTrue);
    expect(microphone.permissionCalls, <String>['request:microphone']);

    microphone.permissionAnswer = false;
    expect(
      await recordings.requestMicrophone(),
      isFalse,
      reason:
          'the user\'s own answer, which is fine to show — they '
          'were looking at the dialog',
    );
    expect(microphone.permissionCalls.length, 2);
    expect(
      CapturePermissions.requestInFlight,
      isFalse,
      reason: 'a window left open suppresses the shell\'s teardown',
    );
  });

  test('the record never waits on a cancel that does not complete '
      '', () async {
    final capture = _HangingCapture();
    final hanging = RecordingRepositoryImpl(
      session: session,
      capture: capture,
      permissions: const CapturePermissions(),
    );
    expect((await hanging.start()).isRight(), isTrue);
    capture.frames
      ..add(AudioChunk(bytes: _csd, isCodecConfig: true))
      ..add(AudioChunk(bytes: adtsStreamOf(20), isCodecConfig: false));
    await _Microphone.pump();

    final kept = await hanging.keep().timeout(
      RecordingRepositoryImpl.finishLimit + const Duration(seconds: 1),
      onTimeout: () => fail(
        'the finish waited on the cancel: a finish that outruns the '
        "session's wait reaches a workspace mid-commit",
      ),
    );
    expect(kept, isTrue);
    expect(storedAudio(), hasLength(1));
  });
}
