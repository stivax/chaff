/// The gate's constants and its mapping, pinned where no fixture can drift.
@TestOn('vm')
library;

import 'package:chaff/core/container/block.dart' show maxBodyBytes;
import 'package:chaff/core/space/space_workspace.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test("the photograph ceiling is the spike's figure with its margin", () {
    expect(photoWorstCaseBlocks, 32);
    expect(
      photoWorstCaseBlocks,
      greaterThanOrEqualTo(2 * ((927163 + maxBodyBytes - 1) ~/ maxBodyBytes)),
      reason: 'the margin covers scenes denser than the one measured',
    );
  });

  test('the audio segment is ten minutes, exactly', () {
    expect(audioSegmentBlocks, 76);
    expect(audioSegmentBytes, audioSegmentBlocks * maxBodyBytes);
  });

  test('the two kinds ask different questions, and that is', () {
    // A photograph is all-or-nothing: it asks for its whole worst case.
    expect(captureGateBlocksFor(CaptureKind.photo), photoWorstCaseBlocks);

    expect(captureGateBlocksFor(CaptureKind.audio), audioGateBlocks);
    expect(audioGateBlocks, 1);
    expect(
      captureGateBlocksFor(CaptureKind.audio),
      lessThan(audioSegmentBlocks),
      reason:
          'a gate that asked for the whole segment would refuse the four '
          'minutes that fit, which is what the design decided against',
    );
  });

  test('every kind is priced — a new one cannot be forgotten', () {
    for (final kind in CaptureKind.values) {
      expect(captureGateBlocksFor(kind), greaterThan(0));
    }
  });
}
