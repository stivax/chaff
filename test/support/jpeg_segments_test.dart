/// The JPEG segment walker, with its negative control.
@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'dart:typed_data';

import 'jpeg_segments.dart';

void main() {
  group('the walker reads real segment lists', () {
    test('a clean JPEG: APP0, quantisation, frame, Huffman, scan', () {
      final segments = jpegSegments(cleanJpeg);
      expect(segments, isNotNull);
      expect(segments!.first, jpegApp0);
      expect(segments.last, 0xDA, reason: 'the walk stops at SOS');
    });

    test('and it finds nothing this project would object to', () {
      final segments = jpegSegments(cleanJpeg)!;
      expect(segments, isNot(contains(jpegApp1)));
      expect(segments, isNot(contains(jpegApp2)));
      expect(segments, isNot(contains(jpegComment)));
    });
  });

  group('the negative control — the assertion above must be falsifiable', () {
    test('an EXIF-bearing JPEG is reported as carrying APP1', () {
      final segments = jpegSegments(exifJpeg);
      expect(segments, isNotNull);
      expect(
        segments,
        contains(jpegApp1),
        reason:
            'if this passes silently the clean-file assertion means nothing: '
            'a walker that returns [] for everything satisfies both',
      );
    });

    test('the APP1 sits where a camera writes it — right after JFIF', () {
      final segments = jpegSegments(exifJpeg)!;
      expect(segments.indexOf(jpegApp1), 1);
    });
  });

  group('a refusal is not an empty list', () {
    test('bytes that are not a JPEG are refused, not reported clean', () {
      // `null` cannot be handed to `isNot(contains(...))` and pass, which is
      // what an empty list would do for every file the walker failed to parse.
      expect(jpegSegments(Uint8List.fromList(<int>[1, 2, 3, 4])), isNull);
      expect(jpegSegments(Uint8List(0)), isNull);
    });

    test('a truncated segment length is refused', () {
      // SOI, then an APP1 claiming 4 000 bytes in a 6-byte file.
      final bytes = Uint8List.fromList(<int>[
        0xFF,
        0xD8,
        0xFF,
        0xE1,
        0x0F,
        0xA0,
      ]);
      expect(jpegSegments(bytes), isNull);
    });

    test('a length below its own two bytes is refused, not looped on', () {
      // `length` counts itself, so 0 and 1 are malformed — and a walker that
      // trusted them would advance by less than it read and never terminate.
      for (final length in <int>[0, 1]) {
        final bytes = Uint8List.fromList(<int>[
          0xFF,
          0xD8,
          0xFF,
          0xE1,
          0x00,
          length,
          0x00,
        ]);
        expect(jpegSegments(bytes), isNull, reason: 'length $length');
      }
    });
  });
}
