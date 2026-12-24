/// The permission-request window.
@TestOn('vm')
library;

import 'dart:async';

import 'package:chaff/core/platform/capture.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('ua.chaff.notebook/permissions');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final permissions = const CapturePermissions();

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    // A test must resolve every request it starts; this assertion is what keeps
    // the static window from leaking into the next test silently.
    expect(
      CapturePermissions.requestInFlight,
      isFalse,
      reason:
          'a request left in flight by a test would suppress '
          '`inactive` handling for every later test in this file',
    );
  });

  test('the window opens with the call and closes on the answer', () async {
    final gate = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (call) {
      expect(call.method, 'request');
      return gate.future;
    });

    expect(CapturePermissions.requestInFlight, isFalse);
    final request = permissions.request(CapturePermission.camera);
    expect(
      CapturePermissions.requestInFlight,
      isTrue,
      reason:
          'the shell checks the flag synchronously when `inactive` '
          'arrives ≈37 ms after the call; a flag set only after an '
          'await would always be too late',
    );

    gate.complete(true);
    expect(await request, isTrue);
    expect(CapturePermissions.requestInFlight, isFalse);
  });

  test('the window closes on a refusal too', () async {
    final gate = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (_) => gate.future);
    final request = permissions.request(CapturePermission.microphone);
    expect(CapturePermissions.requestInFlight, isTrue);

    gate.complete(false);
    expect(await request, isFalse);
    expect(CapturePermissions.requestInFlight, isFalse);
  });

  test('the window closes when the platform throws', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'test');
    });
    expect(await permissions.request(CapturePermission.camera), isFalse);
    expect(CapturePermissions.requestInFlight, isFalse);
  });

  test('the window closes when there is no host at all', () async {
    // No handler set: the binding answers MissingPluginException, which `_call`
    // folds into `false`.
    expect(await permissions.request(CapturePermission.camera), isFalse);
    expect(CapturePermissions.requestInFlight, isFalse);
  });
}
