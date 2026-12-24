/// A round-trip test asserts that a container holds what you put in it, never
/// that what you put in it was well-formed.
library;

import 'dart:typed_data';

import 'package:chaff/core/platform/adts.dart';
import 'package:flutter_test/flutter_test.dart';

/// The reference ADTS writer — a test fixture, and it is deliberately not the
/// product's.
Uint8List adtsFrame({
  required int profile,
  required int frequencyIndex,
  required int channelConfiguration,
  required Uint8List payload,
}) {
  final frameLength = adtsHeaderBytes + payload.length;
  final out = Uint8List(frameLength);
  out[0] = 0xFF;
  out[1] = 0xF1;
  out[2] = (profile << 6) | (frequencyIndex << 2) | (channelConfiguration >> 2);
  out[3] = ((channelConfiguration & 0x03) << 6) | ((frameLength >> 11) & 0x03);
  out[4] = (frameLength >> 3) & 0xFF;
  out[5] = ((frameLength & 0x07) << 5) | 0x1F;
  out[6] = 0xFC;
  out.setRange(adtsHeaderBytes, frameLength, payload);
  return out;
}

Uint8List adtsStreamOf(
  int count, {
  int profile = 1,
  int frequencyIndex = 4,
  int channelConfiguration = 1,
}) {
  final out = BytesBuilder();
  for (var i = 0; i < count; i++) {
    out.add(
      adtsFrame(
        profile: profile,
        frequencyIndex: frequencyIndex,
        channelConfiguration: channelConfiguration,
        payload: Uint8List(120 + (i * 37) % 90)..fillRange(0, 1, i & 0xFF),
      ),
    );
  }
  return out.toBytes();
}

void runAdtsSuite() {
  group('an ADTS stream splits back into the frames it was built from', () {
    test('frame count, offsets and payload lengths all survive', () {
      const count = 43;
      final stream = parseAdts(adtsStreamOf(count));

      expect(stream, isNotNull);
      expect(stream!.frames.length, count);

      // Offsets are contiguous and cover the whole stream exactly — the
      // property a concatenation with no delimiter cannot have.
      var expected = 0;
      for (final frame in stream.frames) {
        expect(frame.offset, expected);
        expect(frame.payloadLength, frame.length - adtsHeaderBytes);
        expected += frame.length;
      }
      expect(expected, adtsStreamOf(count).length);
    });

    test('the payload lengths are not all equal — the fixture is real', () {
      // Without this the test above would pass against a splitter that divided
      // the stream into equal pieces, which is exactly the mistake that
      // variable-length AAC frames punish.
      final lengths = parseAdts(
        adtsStreamOf(20),
      )!.frames.map((f) => f.payloadLength).toSet();
      expect(lengths.length, greaterThan(1));
    });

    test('the duration comes from the frame count and the sample rate', () {
      // 43 frames × 1024 samples ÷ 44 100 Hz ≈ 998 ms. This is the number the
      // device test compares against the encoder's own `duration_ms` — two
      // independent measurements of one recording, which is what a byte
      // round-trip could never produce.
      final stream = parseAdts(adtsStreamOf(43))!;
      expect(stream.parameters.sampleRate, 44100);
      expect(stream.duration.inMilliseconds, closeTo(998, 2));
    });

    test('the header describes the same codec as the csd it came from', () {
      // `AudioBridge` derives the header from `csd-0`, so this equality is the
      // seam between the two.
      final stream = parseAdts(adtsStreamOf(3))!;
      expect(stream.parameters.codecConfig, Uint8List.fromList([0x12, 0x08]));
      expect(stream.parameters.channelConfiguration, 1);
    });
  });

  // The incremental scanner, and the bound that was unassertable

  group('the scanner never holds more than one frame', () {
    // The refusal was always green.

    test('pendingBytes stays under one frame across a chunked stream', () {
      final whole = adtsStreamOf(200);
      final scanner = AdtsScanner();
      var worst = 0;

      // Deliberately ugly chunking: 1 000-byte pieces cut frames anywhere,
      // which is what a 64 KiB block boundary does to a 190-byte frame.
      for (var at = 0; at < whole.length; at += 1000) {
        final end = at + 1000 < whole.length ? at + 1000 : whole.length;
        final found = scanner.add(Uint8List.sublistView(whole, at, end));
        expect(found, isNotNull);
        if (scanner.pendingBytes > worst) worst = scanner.pendingBytes;
      }

      expect(scanner.isComplete, isTrue);
      expect(
        worst,
        lessThan(0x1FFF),
        reason: 'the carry may never exceed one frame',
      );
      expect(
        worst,
        greaterThan(0),
        reason:
            'the premise: this chunking must actually split a frame, or '
            'the bound above is asserted against nothing',
      );
    });

    test('a stream that is never ADTS is refused on the first chunk', () {
      // Four blocks of bytes with no syncword anywhere: the scanner must refuse
      // the first one rather than carry it and wait.
      final noise = Uint8List(4 * 65488);
      for (var i = 0; i < noise.length; i++) {
        noise[i] = i & 0x7F;
      }
      final scanner = AdtsScanner();
      expect(scanner.add(Uint8List.sublistView(noise, 0, 65488)), isNull);
      expect(
        scanner.pendingBytes,
        0,
        reason: 'refusing must not leave the rejected block held',
      );
    });

    test('an incomplete header is carried, not refused', () {
      // Conflating the two is what made the whole window carry.
      final scanner = AdtsScanner();
      final whole = adtsStreamOf(2);
      expect(scanner.add(Uint8List.sublistView(whole, 0, 3)), isEmpty);
      expect(scanner.pendingBytes, 3);
      expect(scanner.add(Uint8List.sublistView(whole, 3)), isNotNull);
      expect(scanner.isComplete, isTrue);
    });

    test('a frame disagreeing with the first is refused mid-stream', () {
      final scanner = AdtsScanner();
      expect(scanner.add(adtsStreamOf(3)), isNotNull);
      expect(scanner.add(adtsStreamOf(3, frequencyIndex: 3)), isNull);
    });
  });

  // The negative controls. Every one of these is a stream that MUST fail.

  group('a stream that is not ADTS-framed is refused', () {
    test('the concatenation the product used to write is refused', () {
      // Raw access units, concatenated with no delimiter — exactly what every
      // recording written before `format_version` 2 contains.
      final unframed = BytesBuilder();
      for (var i = 0; i < 20; i++) {
        unframed.add(Uint8List(120 + i * 3)..fillRange(0, 1, 0x21));
      }
      expect(parseAdts(unframed.toBytes()), isNull);
    });

    test('an empty stream is refused rather than read as zero frames', () {
      expect(parseAdts(Uint8List(0)), isNull);
    });

    test('a truncated tail refuses the whole stream, not just the tail', () {
      // A partially written recording looks exactly like this. Returning the
      // good prefix would let a damaged recording play as though it were whole.
      final whole = adtsStreamOf(10);
      expect(parseAdts(whole), isNotNull, reason: 'premise');
      expect(parseAdts(whole.sublist(0, whole.length - 5)), isNull);
    });

    test('one corrupted syncword mid-stream refuses the whole stream', () {
      final bytes = Uint8List.fromList(adtsStreamOf(10));
      final third = parseAdts(bytes)!.frames[3].offset;
      bytes[third] = 0xFE;
      expect(parseAdts(bytes), isNull);
    });

    test('a frame length shorter than its own header is refused', () {
      // Refused before it is used as a stride: a zero or negative stride is how
      // a corrupt length becomes an infinite loop rather than an error.
      final bytes = Uint8List.fromList(adtsStreamOf(4));
      final view = bytes;
      const shorter = 3;
      view[3] = (view[3] & 0xFC) | ((shorter >> 11) & 0x03);
      view[4] = (shorter >> 3) & 0xFF;
      view[5] = ((shorter & 0x07) << 5) | 0x1F;
      expect(parseAdts(bytes), isNull);
    });

    test('a frame claiming to run past the end is refused', () {
      final bytes = Uint8List.fromList(adtsStreamOf(4));
      const huge = 0x1FF0;
      bytes[3] = (bytes[3] & 0xFC) | ((huge >> 11) & 0x03);
      bytes[4] = (huge >> 3) & 0xFF;
      bytes[5] = ((huge & 0x07) << 5) | 0x1F;
      expect(parseAdts(bytes), isNull);
    });

    test('a frame disagreeing with the first about the codec is refused', () {
      // One encoder, one session — a frame that disagrees is not a stream this
      // build wrote, and the likeliest cause is a decrypt that landed on the
      // wrong block. Same refusal as `readObject`'s length check.
      final out = BytesBuilder()
        ..add(adtsStreamOf(3))
        ..add(adtsStreamOf(3, frequencyIndex: 3));
      expect(parseAdts(out.toBytes()), isNull);
    });

    test('a reserved sampling-frequency index is refused', () {
      // 13 and 14 are reserved; 15 means an explicit rate follows, for which an
      // ADTS header has no room. Guessing one would produce a duration that is
      // silently wrong.
      for (final index in <int>[13, 14, 15]) {
        expect(
          parseAdts(adtsStreamOf(2, frequencyIndex: index)),
          isNull,
          reason: 'frequency index $index must be refused',
        );
      }
    });

    test('a non-zero layer is refused', () {
      // Layer must be 00. A non-zero layer is MPEG-1/2 audio, and accepting it
      // would parse a stream this decoder cannot play.
      final bytes = Uint8List.fromList(adtsStreamOf(3));
      bytes[1] = bytes[1] | 0x02;
      expect(parseAdts(bytes), isNull);
    });
  });

  group('what the bridge is handed, and what it can therefore be made to '
      'refuse', () {
    // Written without a device, to make the device session one run.

    test('the object type handed to the decoder is always 1..4', () {
      // The reachability fact the device stand turns on. ADTS carries the
      // profile in two bits (`parseAdts`: `(bytes[2] & 0xC0) >> 6`), so a `csd`
      // built from a stream can only ever say object type 1, 2, 3 or 4.
      for (var profile = 0; profile < 4; profile++) {
        final stream = parseAdts(adtsStreamOf(2, profile: profile))!;
        expect(
          stream.parameters.codecConfig[0] >> 3,
          profile + 1,
          reason:
              'profile $profile must reach the decoder as object type '
              '${profile + 1}',
        );
      }
    });

    test('96 kHz is expressible, and it is the one crafted rate a stored '
        'recording can carry', () {
      // Frequency index 0. It survives `parseAdts` (only 13–15 are refused,
      // asserted above), so a recording can be built that makes the bridge
      // configure a codec and then ask `AudioTrack` for a 96 kHz track.
      final stream = parseAdts(adtsStreamOf(2, frequencyIndex: 0))!;
      expect(stream.parameters.sampleRate, 96000);
      expect(
        stream.parameters.codecConfig,
        Uint8List.fromList([0x10, 0x08]),
        reason: 'the csd the device fixture must store with the recording',
      );
    });

    test('channel configurations 3..7 parse here and are refused there', () {
      // The one bridge `require` a stored recording can reach.
      for (final channels in <int>[3, 4, 5, 6, 7]) {
        final stream = parseAdts(
          adtsStreamOf(2, channelConfiguration: channels),
        );
        expect(
          stream,
          isNotNull,
          reason:
              'channel configuration $channels must survive the walk, '
              'or the bridge never sees it',
        );
        expect(stream!.parameters.codecConfig[1] >> 3 & 0x0F, channels);
      }
    });
  });
}
