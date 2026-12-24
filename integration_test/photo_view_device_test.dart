/// `CameraBridge` encodes the captured frame on the platform side, so the raw
/// 23.9 MiB frame never crosses into the Dart heap.
@Timeout(Duration(minutes: 10))
library;

import 'dart:ui' as ui;

import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/platform/capture.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/features/photo_view/data/repositories/photo_view_repository_impl.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/jpeg_segments.dart';
import '../test/support/live_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const permissions = CapturePermissions();

  /// Waits for a grant so the operator can supply it from the host. A missing
  /// permission fails the run rather than skipping it: a skipped measurement
  /// reads as a green one in a summary line.
  Future<bool> waitForGrant(CapturePermission permission) async {
    final deadline = DateTime.now().add(const Duration(seconds: 90));
    while (DateTime.now().isBefore(deadline)) {
      if (await permissions.isGranted(permission)) return true;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    return false;
  }

  testWidgets('the walker finds an APP1 on this device — negative control', (
    tester,
  ) async {
    // First, so that a red here is unambiguous. If the run stops on this test,
    // nothing below it is evidence about anything: every "no APP1" assertion in
    // this file would be the instrument failing to look.
    final segments = jpegSegments(exifJpeg);
    expect(segments, isNotNull, reason: 'the walker must parse a JPEG at all');
    expect(
      segments,
      contains(jpegApp1),
      reason:
          'the control is what makes the measurements below falsifiable — '
          'a walker that reported nothing would pass every one of them',
    );
  });

  testWidgets('the encoder writes nothing of its own', (tester) async {
    expect(
      await waitForGrant(CapturePermission.camera),
      isTrue,
      reason:
          'CAMERA was never granted, so no capture happened and this test '
          'would have proved nothing. Grant it from the host while the run '
          'waits — see the recipe at the top of this file.',
    );

    const camera = CameraCapture();
    expect(await camera.open(), isNotNull, reason: 'the camera must bind');
    addTearDown(camera.close);
    // CameraX needs a moment after binding before the first capture.
    await Future<void>.delayed(const Duration(seconds: 2));

    final frame = await camera.capture();
    expect(frame, isNotNull, reason: 'a frame must have been captured');
    final captured = frame!;
    final asEncoded = Uint8List.fromList(captured.jpeg);

    // ── The measurement, at the source
    final atSource = jpegSegments(asEncoded);
    expect(
      atSource,
      isNotNull,
      reason: 'what the bridge returned is not a parseable JPEG at all',
    );
    debugPrint(
      '[photo_view] ${captured.width}×${captured.height}, '
      '${asEncoded.length} bytes, segments '
      '${atSource!.map((m) => '0x${m.toRadixString(16)}').join(' ')}',
    );

    // `APP0` is expected and is not a finding. JFIF carries a version and
    // density units and no identity.
    expect(atSource, contains(jpegApp0));
    expect(
      atSource,
      isNot(contains(jpegApp1)),
      reason:
          'APP1 is EXIF and XMP — make, model, orientation, timestamps, and '
          'on many stacks GPS. If this is ever red the finding is a '
          'risk-register row and a DE-, not a quiet strip: a stripping '
          'routine is correct only if complete, and only until the next '
          'firmware update (CameraBridge.kt)',
    );
    expect(
      atSource,
      isNot(contains(jpegApp2)),
      reason: 'APP2 carries ICC profiles and is where a maker note can hide',
    );
    expect(
      atSource,
      isNot(contains(jpegComment)),
      reason: 'COM is free text and nothing in this product writes any',
    );

    // ── And the same claim about what the container actually holds
    final fixture = await LiveRepositoryFixture.create(blocks: 512);
    addTearDown(fixture.dispose);

    const secret = 'фото з пристрою';
    final repository = fixture.repository();
    expect((await repository.create(secret.codeUnits)).isRight(), isTrue);
    final workspace = repository.workspace!;
    expect(
      workspace.addPhoto(
        id: workspace.newRecordId(),
        width: captured.width,
        height: captured.height,
        // The channel's own unmodifiable view, exactly as `CameraRepository`
        // hands it over — no copy, no reshaping.
        jpeg: captured.jpeg,
        now: DateTime.now(),
      ),
      isTrue,
      reason: 'a 512-block container must have room for one photograph',
    );
    await repository.closeSpace();

    final reopened = fixture.repository();
    expect((await reopened.open(secret.codeUnits)).isRight(), isTrue);
    addTearDown(() => reopened.closeSpace());
    final record = reopened.workspace!.contentRecords
        .whereType<PhotoRecord>()
        .single;

    final viewer = PhotoViewRepositoryImpl(session: reopened);
    final read = await viewer.open(RecordRef(record.id));
    expect(
      read.isRight(),
      isTrue,
      reason: 'the viewer must open its own photo',
    );
    final stored = read.getOrElse((_) => Uint8List(0));

    expect(stored, asEncoded, reason: 'byte for byte, or this measures a copy');
    final atRest = jpegSegments(stored);
    expect(atRest, isNotNull);
    expect(atRest, isNot(contains(jpegApp1)));
    expect(atRest, isNot(contains(jpegApp2)));
    expect(atRest, isNot(contains(jpegComment)));

    // ── Run the decoder
    final codec = await ui.instantiateImageCodec(stored);
    final decoded = (await codec.getNextFrame()).image;
    addTearDown(decoded.dispose);
    expect(
      decoded.width,
      record.width,
      reason:
          'the PHOTO record and the decoded picture are two measurements of '
          'one capture; a byte round-trip is only one',
    );
    expect(decoded.height, record.height);
    debugPrint('[photo_view] decoded ${decoded.width}×${decoded.height}');
  });
}
