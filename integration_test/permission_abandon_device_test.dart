/// The abandon route for a permission request, locked on the device it happens
/// on.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';

import 'package:chaff/core/platform/capture.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // The real production channel to the real Kotlin bridge. No mocks — the whole
  // point of this file is the behaviour on the far side of it.
  const permissions = CapturePermissions();

  testWidgets(
    'an abandoned dialog resolves not granted within seconds, and a second '
    'request completes fail-closed, never hanging',
    (tester) async {
      // ── Precondition: fail loudly, never skip
      expect(
        await permissions.isGranted(CapturePermission.camera),
        isFalse,
        reason:
            'this test needs the dialog to be real; a granted permission '
            'means it was not run on a fresh install — run it before '
            'any grant',
      );

      // ── Phase A — the abandon route
      final abandonedWatch = Stopwatch()..start();
      final abandoned = permissions.request(CapturePermission.camera);

      // One second in, the dialog is up and nobody has answered it.
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(
        CapturePermissions.requestInFlight,
        isTrue,
        reason:
            'the dialog must be up and unresolved one second after the '
            'request; a window closed this early means nothing reached the '
            'system and the rest of this test measures nothing',
      );

      bool resolved;
      try {
        resolved = await abandoned.timeout(const Duration(seconds: 30));
      } on TimeoutException {
        fail(
          'the abandoned request stayed unresolved past 30 s. Only the 120 s '
          'PENDING_TIMEOUT_MS deadline in Permissions.kt resolves later than '
          'this bound, so the onStop forwarding route '
          '(MainActivity.onStop → Permissions.onHostStopped()) did not fire. '
          'Check the host choreography at the top of this file: HOME had to '
          'be pressed while dialog #1 was showing.',
        );
      }
      abandonedWatch.stop();
      final abandonMs = abandonedWatch.elapsedMilliseconds;
      debugPrint(
        '[permission_abandon] phase A: abandon route resolved in '
        '$abandonMs ms (result = $resolved)',
      );
      expect(
        resolved,
        isFalse,
        reason:
            'fail-closed: whatever ended the request, a '
            'permission the user never granted must not arrive as granted',
      );
      expect(
        abandonMs,
        lessThan(30000),
        reason:
            'if only the 120 s PENDING_TIMEOUT_MS deadline had resolved '
            'it, this would read ≥ 120000 ms — the onStop route '
            'did not fire',
      );

      // ── Back to the foreground
      await Future<void>.delayed(const Duration(seconds: 30));
      debugPrint(
        '[permission_abandon] grace window done '
        '(lifecycleState=${WidgetsBinding.instance.lifecycleState?.name ?? "NULL"}'
        ' — a frozen `paused` is expected here, see comment above)',
      );

      // ── Phase B — the second request cannot hang and cannot grant
      final retryWatch = Stopwatch()..start();
      final retried = permissions.request(CapturePermission.camera);

      bool retriedResolved;
      try {
        retriedResolved = await retried.timeout(const Duration(seconds: 130));
      } on TimeoutException {
        fail(
          'the second request stayed unresolved past 130 s — beyond the 120 s '
          'PENDING_TIMEOUT_MS deadline itself. Neither the platform nor the '
          'deadline resolved it, which is neither behaviour nor the '
          'fix\'s design: the answering path is wedged. Check that the '
          'process survived the foreground return (the choreography\'s '
          '`am start` must land on the same task) and that Permissions.kt '
          'still keeps both halves of — onStop forwarding and the '
          '120 s deadline.',
        );
      }
      retryWatch.stop();
      debugPrint(
        '[permission_abandon] phase B: second request completed in '
        '${retryWatch.elapsedMilliseconds} ms (result = $retriedResolved)',
      );
      expect(
        retriedResolved,
        isFalse,
        reason:
            'fail-closed: a '
            'permission the user never granted must not arrive as granted, '
            'by whichever route the answer came',
      );
    },
  );
}
