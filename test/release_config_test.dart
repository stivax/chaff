/// [...] The answer is that there is no field diagnostics." and "Open a socket.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Group 1 — no analytics / crash-reporting / telemetry dependency.

/// Artifact names that identify a telemetry, analytics or crash-reporting
/// dependency.
const _bannedArtifacts = <String>[
  'firebase',
  'crashlytics',
  'sentry',
  'com.google.android.gms',
  'play-services',
  'google-services',
  'analytics',
  'datadog',
  'appcenter',
  'bugsnag',
  'amplitude',
  'mixpanel',
  'segment',
  'instabug',
  'embrace',
  'newrelic',
];

/// Every banned artifact name that appears in [content], case-insensitively.
List<String> bannedDependencyMatches(String content) {
  final lower = content.toLowerCase();
  return <String>[
    for (final artifact in _bannedArtifacts)
      if (lower.contains(artifact)) artifact,
  ];
}

/// Extracts the `dependencies { ... }` block from a Kotlin Gradle script.
String? extractGradleDependencyBlock(String gradle) {
  final match = RegExp(
    r'\ndependencies\s*\{([\s\S]*)\}\s*$',
  ).firstMatch(gradle);
  return match?.group(1);
}

// Group 2 — no network API in the product source.

/// API surfaces that open or drive a network connection, in Dart and in Kotlin.
const _bannedNetworkTokens = <String>[
  'HttpClient',
  'HttpRequest',
  'WebSocket',
  'InternetAddress',
  'ServerSocket',
  'Socket(',
  'dart:html',
  'package:http',
  'java.net.',
  'okhttp',
  'HttpURLConnection',
  'Uri.parse',
];

/// Every banned network token that appears in [content], case-sensitively.
List<String> bannedNetworkMatches(String content) {
  return <String>[
    for (final token in _bannedNetworkTokens)
      if (content.contains(token)) token,
  ];
}

// Group 3 — the release manifest declares no INTERNET permission.

/// Whether [manifest] declares `android.permission.INTERNET`.
bool manifestDeclaresInternet(String manifest) {
  return RegExp(
    r'<uses-permission\s+android:name="android\.permission\.INTERNET"\s*/>',
  ).hasMatch(manifest);
}

void main() {
  group('no analytics / crash-reporting / telemetry dependency', () {
    test('pubspec.lock carries none of the banned artifacts', () {
      final lockfile = File('pubspec.lock').readAsStringSync();
      final matches = bannedDependencyMatches(lockfile);
      expect(
        matches,
        isEmpty,
        reason:
            'pubspec.lock names a telemetry/analytics/crash-reporting '
            'artifact: ${matches.join(', ')}. The project bans '
            'this outright — "there is no field diagnostics" is the answer, '
            'not a missing feature.',
      );
    });

    test(
      'the Gradle dependency block carries none of the banned artifacts',
      () {
        final gradle = File('android/app/build.gradle.kts').readAsStringSync();
        final block = extractGradleDependencyBlock(gradle);
        expect(
          block,
          isNotNull,
          reason:
              'no dependencies { } block found in build.gradle.kts — the '
              'extraction regex needs updating before this test can assert '
              'anything at all',
        );

        final matches = bannedDependencyMatches(block!);
        expect(
          matches,
          isEmpty,
          reason:
              'android/app/build.gradle.kts declares a telemetry/analytics/'
              'crash-reporting artifact: ${matches.join(', ')}',
        );
      },
    );
  });

  group('no network API in the product source', () {
    test('no .dart file under lib/ references a network API', () {
      final offenders = <String>[];
      for (final entity in Directory(
        'lib',
      ).listSync(recursive: true).whereType<File>()) {
        if (!entity.path.endsWith('.dart')) continue;
        final matches = bannedNetworkMatches(entity.readAsStringSync());
        for (final match in matches) {
          offenders.add('${entity.path} — $match');
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'a network API reference was found in product Dart source, which '
            'gives the app network access:\n${offenders.join('\n')}',
      );
    });

    test('no .kt file under the Kotlin bridge references a network API', () {
      final dir = Directory('android/app/src/main/kotlin');
      expect(
        dir.existsSync(),
        isTrue,
        reason: 'the Kotlin bridge directory moved; update this test\'s path',
      );

      final offenders = <String>[];
      for (final entity in dir.listSync(recursive: true).whereType<File>()) {
        if (!entity.path.endsWith('.kt')) continue;
        final matches = bannedNetworkMatches(entity.readAsStringSync());
        for (final match in matches) {
          offenders.add('${entity.path} — $match');
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'a network API reference was found in the Kotlin bridge, which '
            'gives the app network access:\n${offenders.join('\n')}',
      );
    });
  });

  group('the release manifest declares no INTERNET permission', () {
    test('main manifest does not declare INTERNET', () {
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      expect(
        manifestDeclaresInternet(manifest),
        isFalse,
        reason:
            'the shipped manifest declares INTERNET — every user of '
            'users are told this app has no network code, and this '
            'permission is what would make that false',
      );
    });

    test('exactly debug and profile declare INTERNET, and only as separate '
        'files', () {
      // Hot reload needs a socket to the host; that need is real and is
      // `build_config_test.dart`'s territory to leave alone.
      final manifestFiles = Directory('android/app/src')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('AndroidManifest.xml'))
          .toList();

      final declaring = <String>{
        for (final f in manifestFiles)
          if (manifestDeclaresInternet(f.readAsStringSync()))
            f.path.replaceAll('android/app/src/', '').split('/').first,
      };

      expect(
        declaring,
        <String>{'debug', 'profile'},
        reason:
            'the set of source sets declaring INTERNET drifted from exactly '
            '{debug, profile} — if it grew, something now has network access '
            'the release build ships with; if it shrank, hot reload for that '
            'variant silently broke',
      );

      final debugPath = File('android/app/src/debug/AndroidManifest.xml');
      final profilePath = File('android/app/src/profile/AndroidManifest.xml');
      expect(debugPath.existsSync(), isTrue);
      expect(profilePath.existsSync(), isTrue);
      expect(debugPath.absolute.path, isNot(profilePath.absolute.path));
    });
  });

  // Group 4 — the negative control.
  group('negative control — each matcher rejects a known violation', () {
    test(
      'bannedDependencyMatches flags a synthetic Crashlytics dependency',
      () {
        const syntheticLockfile = '''
packages:
  firebase_crashlytics:
    dependency: "direct main"
    description:
      name: firebase_crashlytics
      url: "https://pub.dev"
    source: hosted
    version: "3.4.9"
''';
        expect(bannedDependencyMatches(syntheticLockfile), isNotEmpty);
      },
    );

    test('bannedNetworkMatches flags a synthetic HttpClient call', () {
      const syntheticSource = '''
import 'dart:io';

Future<void> phoneHome() async {
  final client = HttpClient();
  await client.getUrl(Uri.parse('https://example.com'));
}
''';
      expect(bannedNetworkMatches(syntheticSource), isNotEmpty);
    });

    test('manifestDeclaresInternet flags a synthetic manifest', () {
      const syntheticManifest = '''
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.INTERNET" />
</manifest>
''';
      expect(manifestDeclaresInternet(syntheticManifest), isTrue);
    });
  });
}
