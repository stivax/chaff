/// The control is the load-bearing half.
@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:chaff/core/platform/capture.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// Everything under the application's own tree, with size and modification
/// time, so that a changed file is caught as well as a created one.
Map<String, String> census(Directory root) {
  final out = <String, String>{};
  if (!root.existsSync()) return out;
  for (final entity in root.listSync(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    try {
      final stat = entity.statSync();
      out[entity.path] = '${stat.size}@${stat.modified.microsecondsSinceEpoch}';
    } on FileSystemException {
      // A file that cannot be stat'ed is still a file, and its presence is what
      // the census is about.
      out[entity.path] = 'unstattable';
    }
  }
  return out;
}

/// Paths the engine touches on its own, which say nothing about capture.
bool isEngineNoise(String path) =>
    path.contains('flutter.impeller.vkcache') ||
    path.contains('/code_cache/') ||
    path.endsWith('.jnilib') ||
    path.contains('/cache/WebView/');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const permissions = CapturePermissions();
  late Directory sandbox;

  setUpAll(() async {
    // The application's own tree. Derived from the process rather than
    // hard-coded, so a device that lays `/data/user/N` out differently is still
    // censused correctly.
    final cache = Directory.systemTemp; // /data/user/0/<pkg>/cache
    sandbox = cache.parent;
    expect(
      sandbox.existsSync(),
      isTrue,
      reason: 'the census must have a tree to walk: ${sandbox.path}',
    );

    // The control below is not enough on its own, and this is the gap it
    // leaves: it plants a file inside whatever tree `sandbox` names, so it
    // would pass just as happily against the wrong tree.
    expect(
      sandbox.path,
      contains('ua.chaff.notebook'),
      reason:
          'the census must walk the application sandbox; ${sandbox.path} is '
          'somewhere else, and every "no file created" below would be a '
          'statement about a tree the capture never writes to',
    );
    expect(
      Directory('${sandbox.path}/cache').existsSync(),
      isTrue,
      reason:
          'the sandbox must contain the cache — where earlier probes '
          'both caught their controls writing',
    );
  });

  /// Waits for a grant, so the operator can supply it from the host.
  Future<bool> waitForGrant(CapturePermission permission) async {
    final deadline = DateTime.now().add(const Duration(seconds: 90));
    while (DateTime.now().isBefore(deadline)) {
      if (await permissions.isGranted(permission)) return true;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    return false;
  }

  testWidgets('the census can see a file — the control', (tester) async {
    final before = census(sandbox);
    final planted = File('${sandbox.path}/cache/census_control.bin')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(1024, 0x41), flush: true);
    final after = census(sandbox);
    planted.deleteSync();

    final appeared = after.keys.toSet().difference(before.keys.toSet());
    expect(
      appeared,
      contains(planted.path),
      reason:
          'if this fails, every "no file created" result in this file is '
          'meaningless — the census is looking somewhere the app does not '
          'write',
    );
  });

  testWidgets('recording creates no file', (tester) async {
    expect(
      await waitForGrant(CapturePermission.microphone),
      isTrue,
      reason:
          'RECORD_AUDIO was never granted, so no recording happened and this '
          'test would have proved nothing. Grant it from the host while the '
          'run waits — see the comment at the top of this file.',
    );

    final audio = AudioCapture();
    final chunks = <AudioChunk>[];
    // Subscribed before `start`: `csd-0` is emitted first and almost at once.
    final subscription = audio.chunks.listen(chunks.add);
    addTearDown(subscription.cancel);

    final before = census(sandbox);
    expect(await audio.start(), isTrue, reason: 'the recorder must start');
    await Future<void>.delayed(const Duration(seconds: 2));
    final duration = await audio.stop();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final after = census(sandbox);

    // The capture has to have actually produced something, or "no files" is a
    // statement about a recording that never ran.
    expect(
      duration.inMilliseconds,
      greaterThan(1000),
      reason: 'two seconds of audio must report as roughly two seconds',
    );
    expect(chunks, isNotEmpty, reason: 'frames must have arrived');
    expect(
      chunks.where((c) => c.isCodecConfig),
      isNotEmpty,
      reason: 'csd-0 must arrive, or the recording is undecodable',
    );

    expect(
      chunks.firstWhere((c) => c.isCodecConfig).bytes,
      <int>[0x12, 0x08],
      reason:
          'csd-0 is expected to be the two bytes 12 08 on this hardware; a '
          'different AudioSpecificConfig means the encoder configuration '
          'drifted, and every recording made under it decodes differently',
    );
    final changed = _difference(before, after);
    expect(
      changed,
      isEmpty,
      reason: 'AudioRecord + MediaCodec must touch no file: $changed',
    );
  });

  testWidgets('a photograph creates no file', (tester) async {
    expect(
      await waitForGrant(CapturePermission.camera),
      isTrue,
      reason:
          'CAMERA was never granted, so no capture happened and this test '
          'would have proved nothing. Grant it from the host while the run '
          'waits — see the comment at the top of this file.',
    );

    const camera = CameraCapture();
    expect(await camera.open(), isNotNull, reason: 'the camera must bind');
    addTearDown(camera.close);
    // CameraX needs a moment after binding before the first capture.
    await Future<void>.delayed(const Duration(seconds: 2));

    final before = census(sandbox);
    final frame = await camera.capture();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final after = census(sandbox);

    expect(frame, isNotNull, reason: 'a frame must have been captured');
    expect(frame!.jpeg, isNotEmpty);
    expect(frame.width, greaterThan(0));
    expect(frame.height, greaterThan(0));

    // The frame is asked for as raw pixels so there is no metadata to strip;
    // what replaced that burden is "our encoder writes nothing of its own".
    // `APP1` is where EXIF lives, and it must not be there.
    expect(frame.jpeg.sublist(0, 2), <int>[
      0xFF,
      0xD8,
    ], reason: 'the encoder must have produced a JPEG');

    final application = _markers(
      frame.jpeg,
    ).where((m) => m >= 0xE0 && m <= 0xEF && m != 0xE0).toList();
    expect(
      application,
      isEmpty,
      reason:
          'The design moved the burden from "our EXIF strip is complete" to "our '
          'encoder writes nothing of its own". An APPn beyond JFIF is that '
          'obligation failing: ${application.map((m) => '0x\${m.toRadixString(16)}')}',
    );
    expect(
      _markers(frame.jpeg),
      contains(0xE0),
      reason:
          'the control: JFIF APP0 is present, so the parser does find '
          'segments and the assertion above can fail',
    );
    expect(
      _markers(frame.jpeg),
      isNot(contains(0xFE)),
      reason: 'a COM segment is free-text the encoder chose to write',
    );
    final changed = _difference(before, after);
    expect(
      changed,
      isEmpty,
      reason: 'ImageCapture into memory must touch no file: $changed',
    );
  });
}

/// Files created, deleted or changed, with engine noise removed.
List<String> _difference(
  Map<String, String> before,
  Map<String, String> after,
) {
  final out = <String>[];
  for (final path in {...before.keys, ...after.keys}) {
    if (isEngineNoise(path)) continue;
    if (before[path] != after[path]) {
      out.add('${before.containsKey(path) ? 'changed' : 'created'}: $path');
    }
  }
  return out..sort();
}

/// Every segment marker in a JPEG's header, up to the start of scan.
List<int> _markers(List<int> jpeg) {
  final out = <int>[];
  var i = 2; // past SOI
  while (i + 3 < jpeg.length) {
    if (jpeg[i] != 0xFF) break;
    final code = jpeg[i + 1];
    out.add(code);
    if (code == 0xDA) break;
    final length = (jpeg[i + 2] << 8) | jpeg[i + 3];
    if (length < 2) break;
    i += 2 + length;
  }
  return out;
}
