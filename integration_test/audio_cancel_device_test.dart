@Timeout(Duration(minutes: 10))
library;

import 'dart:async';

import 'package:chaff/core/platform/capture.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const String _frames = 'ua.chaff.notebook/audio/frames';

const int _reps = 20;

/// The platform's side of the frame channel, passed through with a clock.
class _Forwarder {
  _Forwarder(this.clock) {
    _messenger.setMockMessageHandler(_frames, (message) async {
      final method = message == null
          ? null
          : const StandardMethodCodec().decodeMethodCall(message).method;
      final reply = await _messenger.delegate.send(_frames, message);
      if (method == 'cancel') {
        final at = acked;
        if (at != null && !at.isCompleted) {
          at.complete(clock.elapsedMicroseconds);
        }
      }
      return reply;
    });
  }

  final Stopwatch clock;

  /// Completed with the clock's reading when the platform answers `cancel`.
  Completer<int>? acked;

  static TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void dispose() => _messenger.setMockMessageHandler(_frames, null);
}

/// The negative control.
Stream<Object?> _waitingStream() {
  const methods = MethodChannel(_frames);
  late StreamController<Object?> controller;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  controller = StreamController<Object?>(
    onListen: () async {
      messenger.setMessageHandler(_frames, (reply) async {
        if (reply == null) {
          await controller.close();
        } else {
          controller.add(reply);
        }
        return null;
      });
      await methods.invokeMethod<void>('listen');
    },
    onCancel: () async {
      messenger.setMessageHandler(_frames, null);
      await methods.invokeMethod<void>('cancel');
    },
  );
  return controller.stream;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  /// One repetition: listen, start, two seconds of audio, cancel, stop. Returns
  /// microseconds after the cancel call: the cancel future's completion and the
  /// platform's acknowledgement, and the chunks that arrived before and after
  /// the cancel.
  Future<({int cancelled, int acked, int before, int after})> once(
    Stream<Object?> Function() source,
  ) async {
    final clock = Stopwatch();
    final forwarder = _Forwarder(clock);
    final capture = AudioCapture();
    var before = 0;
    var after = 0;
    var cancelledYet = false;
    try {
      final sub = source().listen((_) {
        if (cancelledYet) {
          after++;
        } else {
          before++;
        }
      });
      expect(
        await capture.start(),
        isTrue,
        reason:
            'the microphone must be granted — a refused start would be a '
            'green that measured a stream with nothing on it',
      );
      await Future<void>.delayed(const Duration(seconds: 2));

      forwarder.acked = Completer<int>();
      clock.start();
      cancelledYet = true;
      final cancelled = await sub.cancel().then(
        (_) => clock.elapsedMicroseconds,
      );
      final acked = await forwarder.acked!.future.timeout(
        const Duration(seconds: 5),
      );
      await capture.stop();
      // Anything the platform still had posted lands now, if it can.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return (cancelled: cancelled, acked: acked, before: before, after: after);
    } finally {
      await capture.stop();
      forwarder.dispose();
    }
  }

  void report(
    String tag,
    List<({int cancelled, int acked, int before, int after})> runs,
  ) {
    for (var i = 0; i < runs.length; i++) {
      final r = runs[i];
      // ignore: avoid_print
      print(
        'DT09/$tag i=$i cancelled=${r.cancelled}us acked=${r.acked}us '
        'before=${r.before} after=${r.after}',
      );
    }
    final cancelled = runs.map((r) => r.cancelled).toList()..sort();
    final acked = runs.map((r) => r.acked).toList()..sort();
    // ignore: avoid_print
    print(
      'DT09/$tag summary n=${runs.length} '
      'cancel max=${cancelled.last}us median=${cancelled[runs.length ~/ 2]}us '
      'ack min=${acked.first}us median=${acked[runs.length ~/ 2]}us '
      'max=${acked.last}us',
    );
  }

  testWidgets('the product stream: cancel() does not wait for the platform '
      '', (tester) async {
    final runs = [
      for (var i = 0; i < _reps; i++) await once(() => AudioCapture().chunks),
    ];
    report('broadcast', runs);
    for (final r in runs) {
      expect(
        r.before,
        greaterThan(0),
        reason:
            'no audio arrived — the '
            'cancel was measured over a stream that never carried anything',
      );
      expect(
        r.cancelled,
        lessThan(r.acked),
        reason:
            'cancel() finished at ${r.cancelled} us, after the platform '
            'acknowledged at ${r.acked} us — it waited',
      );
    }
  });

  testWidgets('THE NEGATIVE CONTROL: a single-subscription stream does wait', (
    tester,
  ) async {
    final runs = [for (var i = 0; i < _reps; i++) await once(_waitingStream)];
    report('waiting', runs);
    for (final r in runs) {
      expect(r.before, greaterThan(0));
      expect(
        r.cancelled,
        greaterThanOrEqualTo(r.acked),
        reason:
            'a stream whose cancel returns the platform future finished '
            'before the platform answered — the instrument cannot see a wait',
      );
    }
  });
}
