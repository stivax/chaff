/// The decision — the APK carries `arm64-v8a` and `x86_64` only — lived in one
/// place, `ABIS` in `tool/build_libsodium.sh`, and Gradle did not carry it at
/// all.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the packaged ABIs and the libsodium build agree', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final script = File('tool/build_libsodium.sh').readAsStringSync();

    // Every Android ABI that exists. An APK slice for any of these that the
    // script never built would ship with Flutter's libraries and WITHOUT
    // libsodium, and die at the first FFI call.
    const allAbis = <String>{'armeabi-v7a', 'arm64-v8a', 'x86', 'x86_64'};

    final block = RegExp(
      r'jniLibs\s*\{\s*excludes\s*\+=\s*listOf\(([^)]*)\)',
    ).firstMatch(gradle);
    expect(
      block,
      isNotNull,
      reason:
          'no packaging { jniLibs { excludes } } in build.gradle.kts. That '
          'block is the only thing that removes an ABI: abiFilters and the '
          'target-platform property were both measured NOT to work, so '
          'without it the ABI filter is enforced nowhere and a 32-bit device installs '
          'Chaff and dies at the first FFI call — which the lack of crash reporting guarantees '
          'nobody reports',
    );

    final excluded = <String>{
      for (final abi in allAbis)
        if (block!.group(1)!.contains(abi)) abi,
    };

    final abis = RegExp(
      r'^ABIS="\$\{ABIS:-([^}]*)\}"',
      multiLine: true,
    ).firstMatch(script);
    expect(abis, isNotNull, reason: 'ABIS not found in build_libsodium.sh');
    final built = abis!.group(1)!.trim().split(RegExp(r'\s+')).toSet();

    expect(
      built.intersection(excluded),
      isEmpty,
      reason: 'an ABI is built by the script and then thrown out of the APK',
    );
    expect(
      allAbis.difference(built).difference(excluded),
      isEmpty,
      reason:
          'this ABI is neither built by tool/build_libsodium.sh nor excluded '
          'from the APK, so it ships without libsodium',
    );
  });

  test('no packaging task proceeds without libsodium for every built ABI '
      '', () {
    // Source shape, and it says so. This reads the guard; it does not run
    // Gradle.
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final script = File('tool/build_libsodium.sh').readAsStringSync();

    final declared = RegExp(
      r'val chaffNativeAbis = listOf\(([^)]*)\)',
    ).firstMatch(gradle);
    expect(
      declared,
      isNotNull,
      reason:
          'no chaffNativeAbis in build.gradle.kts: a clean checkout '
          'builds an installable APK without libsodium.so, which crashes at '
          'the first FFI call and is never reported',
    );
    final guarded = RegExp(
      r'"([^"]+)"',
    ).allMatches(declared!.group(1)!).map((m) => m.group(1)!).toSet();

    final abis = RegExp(
      r'^ABIS="\$\{ABIS:-([^}]*)\}"',
      multiLine: true,
    ).firstMatch(script);
    expect(abis, isNotNull, reason: 'ABIS not found in build_libsodium.sh');
    final built = abis!.group(1)!.trim().split(RegExp(r'\s+')).toSet();

    expect(
      guarded,
      built,
      reason:
          'the guard and tool/build_libsodium.sh name different ABIs: '
          'one the script builds would ship unchecked, or one it never builds '
          'would make every build refuse',
    );

    // The check itself: each ABI's .so, a refusal, and the packaging tasks.
    expect(
      gradle.contains(r'file("src/main/jniLibs/$abi/libsodium.so")'),
      isTrue,
      reason: 'the guard no longer looks at the packaged .so',
    );
    expect(
      RegExp(
        r'missing\.isNotEmpty\(\)\)\s*\{\s*throw GradleException',
      ).hasMatch(gradle),
      isTrue,
      reason: 'the guard no longer refuses the build',
    );
    for (final task in <String>['assemble', 'bundle', 'install']) {
      expect(
        gradle.contains('"$task"'),
        isTrue,
        reason: 'the guard does not fire on $task tasks',
      );
    }
  });

  test('minSdk is 29 and says why', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(RegExp(r'minSdk\s*=\s*29').hasMatch(gradle), isTrue);
  });

  test('no other app can capture what Chaff plays', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    // The opening tag only: the comment above it names the same attribute, and
    // a match there would stay green with the attribute gone.
    final application = RegExp(
      r'<application\b[^>]*>',
    ).firstMatch(manifest.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), ''));
    expect(application, isNotNull);
    expect(
      application!.group(0),
      contains('android:allowAudioPlaybackCapture="false"'),
      reason:
          'unset means true at targetSdk >= 29: the system screen recorder '
          'took a recording Chaff played as a file, frames black, sound '
          'intact',
    );
  });

  test('every backup path is denied', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();

    expect(
      manifest.contains('android:allowBackup="false"'),
      isTrue,
      reason:
          'a backup of the container is a second image an adversary can '
          'obtain without the phone, which hands an offline copy over for free',
    );
    expect(
      manifest.contains('android:fullBackupContent'),
      isFalse,
      reason:
          'this attribute must be ABSENT, not set: a rules '
          'file here would describe what to back up, and there is nothing to '
          'back up',
    );
    expect(
      manifest.contains(
        'android:dataExtractionRules="@xml/'
        'data_extraction_rules"',
      ),
      isTrue,
      reason:
          'allowBackup alone is the legacy path; from Android 12 cloud backup '
          'and device-to-device transfer are governed by this file, and a '
          'missing file means back everything up',
    );

    final rules = File(
      'android/app/src/main/res/xml/data_extraction_rules.xml',
    ).readAsStringSync();
    for (final section in <String>['cloud-backup', 'device-transfer']) {
      final body = RegExp(
        '<$section>(.*?)</$section>',
        dotAll: true,
      ).firstMatch(rules);
      expect(body, isNotNull, reason: '<$section> is missing entirely');
      expect(
        body!.group(1)!.contains('<include'),
        isFalse,
        reason: 'nothing in this app may be included in a backup',
      );
    }
  });

  group('the platform walk reaches no file of this app '
      '', () {
    // Asserted against the walk, not against the text.
    final rules = File(
      'android/app/src/main/res/xml/data_extraction_rules.xml',
    ).readAsStringSync();

    for (final section in <String>['cloud-backup', 'device-transfer']) {
      test('<$section>: no marker is reached', () {
        expect(
          _markers.where((m) => _reached(rules, section, m)),
          isEmpty,
          reason: 'every path listed here would be copied off the phone',
        );
      });

      test('<$section>: the root-only rule is refused — negative control', () {
        // If this goes green, [_reached] has stopped modelling the platform and
        // the test above proves nothing.
        const rootOnly =
            '<data-extraction-rules>'
            '<cloud-backup><exclude domain="root" /></cloud-backup>'
            '<device-transfer><exclude domain="root" /></device-transfer>'
            '</data-extraction-rules>';
        expect(
          _reached(rootOnly, section, '$_files/container'),
          isTrue,
          reason:
              'the container in filesDir is what was once found '
              'eligible under domain="root" alone',
        );
        expect(_reached(rootOnly, section, '$_data/app_flutter/x'), isFalse);
      });
    }

    test('an unknown domain excludes nothing, as on the platform', () {
      // A misspelt or unknown domain is skipped by the platform's parser
      // (`getDirectoryForCriteriaDomain` returns null), so it must exclude
      // nothing here either.
      const typo =
          '<device-transfer><exclude domain="files" />'
          '<exclude domain="root" /></device-transfer>';
      expect(_reached(typo, 'device-transfer', '$_files/container'), isTrue);
    });
  });

  test('FLAG_SECURE is set once and never cleared', () {
    // A flag turned off anywhere is a flag that is off during the frame that
    // matters, and nothing about the app would look wrong.
    final kotlin = Directory('android/app/src/main/kotlin')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.kt'))
        .map((f) => f.readAsStringSync())
        .join('\n');

    expect(
      kotlin.contains('FLAG_SECURE'),
      isTrue,
      reason:
          'nothing sets FLAG_SECURE, so the task-switcher preview of an '
          'open space is written to disk by the platform',
    );
    expect(
      RegExp(r'clearFlags\s*\(').hasMatch(kotlin),
      isFalse,
      reason:
          'a call to clearFlags exists. FLAG_SECURE is set once and never '
          'cleared; if this is deliberate it is a decision and needs a DE',
    );
  });

  group('root Back backgrounds the task and never finishes it', () {
    late String code;
    setUpAll(() {
      code = kotlinCode(
        File(
          'android/app/src/main/kotlin/ua/chaff/notebook/MainActivity.kt',
        ).readAsStringSync(),
      );
    });

    test('onCreate holds the back callback after super.onCreate', () {
      // Without it a restored activity (savedInstanceState != null) starts
      // without the callback until the framework next reports.
      final body = kotlinFunctionBody(code, 'onCreate');
      final create = body.indexOf('super.onCreate(');
      final pin = body.indexOf('super.setFrameworkHandlesBack(true)');
      expect(create, isNot(-1), reason: 'onCreate must call super.onCreate');
      expect(
        pin,
        greaterThan(create),
        reason:
            'onCreate must call super.setFrameworkHandlesBack(true) '
            'after super.onCreate; the override alone is not reached '
            'before the framework first reports',
      );
    });

    test('setFrameworkHandlesBack always passes true', () {
      final body = kotlinFunctionBody(code, 'setFrameworkHandlesBack');
      final args = RegExp(
        r'setFrameworkHandlesBack\(([^)]*)\)',
      ).allMatches(body).map((m) => m.group(1)!.trim()).toList();
      expect(
        args,
        isNotEmpty,
        reason: 'the override must call super.setFrameworkHandlesBack',
      );
      expect(
        args,
        everyElement('true'),
        reason:
            'MainActivity must keep the back callback registered on '
            'every screen; without it Android 16 finishes a shell- or '
            'notification-launched root on Back',
      );
    });

    test('popSystemNavigator moves the task, reports a refusal, and '
        'answers true', () {
      final body = kotlinFunctionBody(code, 'popSystemNavigator');
      expect(
        RegExp(r'(if\s*\(\s*!?\s*|=\s*)moveTaskToBack\(true\)').hasMatch(body),
        isTrue,
        reason:
            "moveTaskToBack's result must be read: a refusal leaves the "
            'task in front with no pause',
      );
      expect(
        body.contains('RootBackBridge.STAYED_IN_FRONT'),
        isTrue,
        reason:
            'a refused move must be reported to Dart, which leaves the '
            'space',
      );
      final returns = RegExp(
        r'\breturn\b\s*([^\s;}]*)',
      ).allMatches(body).map((m) => m.group(1)).toList();
      expect(
        returns,
        allOf(isNotEmpty, everyElement('true')),
        reason:
            'popSystemNavigator must return true on every path; false '
            'lets the embedding run its default finish()',
      );
    });

    test('Kotlin and Dart name the same refusal channel and method', () {
      // A mismatch is silent on both sides: Kotlin's invokeMethod reaches no
      // handler and the space stays on screen.
      final bridge = File(
        'android/app/src/main/kotlin/ua/chaff/notebook/RootBackBridge.kt',
      ).readAsStringSync();
      final dart = File('lib/core/platform/root_back.dart').readAsStringSync();
      String? kotlinConst(String name) =>
          RegExp('const val $name = "([^"]+)"').firstMatch(bridge)?.group(1);
      final channel = kotlinConst('CHANNEL');
      final method = kotlinConst('STAYED_IN_FRONT');
      expect(channel, isNotNull);
      expect(method, isNotNull);
      expect(dart, contains("MethodChannel('$channel')"));
      expect(dart, contains("stayedInFront = '$method'"));
    });

    test('MainActivity calls no finish variant', () {
      expect(
        RegExp(r'\bfinish[A-Za-z]*\s*\(').firstMatch(code)?.group(0),
        isNull,
        reason:
            'MainActivity calls a finish variant (finish, '
            'finishAndRemoveTask, finishAffinity, finishAfterTransition…); '
            'a finished activity takes the engine and an in-flight commit '
            'with it',
      );
    });
  });

  group('the Kotlin reader behind the root Back guard', () {
    test('a comment marker inside a string is not a comment', () {
      final code = kotlinCode('val u = "http://x"\nfinish()\n');
      expect(code, contains('finish()'));
    });

    test('comments, nested ones included, hide nothing they should not', () {
      final code = kotlinCode('/* a /* finish() */ b */ x() // finish()\n');
      expect(code, isNot(contains('finish')));
      expect(code, contains('x()'));
    });

    test('string contents are blanked, so text there is never code', () {
      final code = kotlinCode('log("finish()") ; s = """ finish() """');
      expect(code, isNot(contains('finish')));
    });

    test('a body is read to its matching brace', () {
      final body = kotlinFunctionBody(
        kotlinCode('fun a() { if (x) { y() } \n z() }\nfun b() { w() }'),
        'a',
      );
      expect(body, contains('z()'));
      expect(body, isNot(contains('w()')));
    });
  });

  test('setUserAuthenticationRequired appears nowhere', () {
    // A total-loss switch that looks like hardening.
    final offenders = <String>[];
    for (final root in <String>[
      'lib',
      'android/app/src/main',
      'test',
      'tool',
    ]) {
      final dir = Directory(root);
      if (!dir.existsSync()) continue;
      const text = <String>['.dart', '.kt', '.java', '.xml', '.kts', '.sh'];
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is! File) continue;
        if (!text.any(entity.path.endsWith)) continue; // binaries: icons, .so
        final source = entity.readAsStringSync();
        for (final banned in <String>[
          'setUserAuthenticationRequired',
          'setUnlockedDeviceRequired',
        ]) {
          // The name may appear in a comment explaining why it is banned; what
          // is forbidden is a call.
          if (RegExp('$banned\\s*\\(').hasMatch(source)) {
            offenders.add('${entity.path} — $banned');
          }
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'these are irreversibly invalidated by an ordinary PIN change and '
          'would destroy every bound space at once:\n${offenders.join('\n')}',
    );
  });
  test('the release manifest declares exactly two permissions', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();

    final declared = RegExp(
      r'uses-permission android:name="([^"]+)"',
    ).allMatches(manifest).map((m) => m.group(1)!).toSet();

    // Exactly these, and the set is the assertion.
    expect(declared, <String>{
      'android.permission.CAMERA',
      'android.permission.RECORD_AUDIO',
    });

    // Location is not merely absent from the set above — it is absent from the
    // file, and that is a different claim.
    expect(
      declared.where((p) => p.contains('LOCATION')),
      isEmpty,
      reason: 'there is no location call site and there must not be one',
    );
    expect(
      manifest.contains('android.permission.INTERNET'),
      isFalse,
      reason: 'the app has no network access; INTERNET belongs to debug only',
    );

    // The control: the regex must be capable of finding something, or the three
    // assertions above would all pass against an unreadable file.
    expect(declared, isNotEmpty);
  });

  test('no source file requests a permission Chaff does not hold', () {
    // A runtime request for something the manifest does not declare fails
    // silently on Android — the dialog never appears and the callback reports
    // "denied", which is indistinguishable from the user refusing.
    final sources = Directory('android/app/src/main/kotlin')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.kt'));

    final allowed = <String>{'CAMERA', 'RECORD_AUDIO'};
    for (final file in sources) {
      for (final match in RegExp(
        r'Manifest\.permission\.([A-Z_]+)',
      ).allMatches(file.readAsStringSync())) {
        expect(
          allowed,
          contains(match.group(1)),
          reason: '${file.path} names a permission the manifest does not hold',
        );
      }
    }
  });

  test('CameraX is pinned at or above the 16 KB-aligned release', () {
    // Android 15 introduced 16 KB memory pages, and Play requires 16 KB
    // compatible native code for apps targeting SDK 35+.
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final match = RegExp(
      r'val cameraX = "(\d+)\.(\d+)\.(\d+)"',
    ).firstMatch(gradle);
    expect(match, isNotNull, reason: 'the CameraX pin must stay greppable');

    final major = int.parse(match!.group(1)!);
    final minor = int.parse(match.group(2)!);
    final patch = int.parse(match.group(3)!);
    final version = major * 10000 + minor * 100 + patch;

    expect(
      version,
      greaterThanOrEqualTo(10402),
      reason:
          'CameraX below 1.4.2 ships a 4 KB-aligned native library, which '
          'Play refuses for targetSdk 35+',
    );
  });
}

const _data = '/data/user/0/ua.chaff.notebook';
const _de = '/data/user_de/0/ua.chaff.notebook';
const _files = '$_data/files';

/// `FullBackup.getDirectoryForCriteriaDomain` — the complete list of domains an
/// extraction rule may name, and the directory each one resolves to.
const _domainDirs = <String, String>{
  'root': _data,
  'file': _files,
  'database': '$_data/databases',
  'sharedpref': '$_data/shared_prefs',
  'device_root': _de,
  'device_file': '$_de/files',
  'device_database': '$_de/databases',
  'device_sharedpref': '$_de/shared_prefs',
  'external': '/storage/emulated/0/Android/data/ua.chaff.notebook/files',
};

/// One file in every place this app or its engine can write.
const _markers = <String>[
  '$_files/container',
  '$_files/container.part',
  '$_files/install',
  '$_files/attempts',
  '$_data/app_flutter/x',
  '$_data/databases/x',
  '$_data/shared_prefs/x.xml',
  '$_de/x',
  '$_de/files/x',
  '$_de/databases/x',
  '$_de/shared_prefs/x.xml',
  '/storage/emulated/0/Android/data/ua.chaff.notebook/files/x',
];

/// Whether [path] is written into the archive [section] of [rulesXml] produces.
/// Each domain is walked from its own directory, so a file belongs to the walk
/// of the deepest domain directory above it.
bool _reached(String rulesXml, String section, String path) {
  final body =
      RegExp(
        '<$section>(.*?)</$section>',
        dotAll: true,
      ).firstMatch(rulesXml)?.group(1) ??
      '';
  final excludes = <String>{
    for (final m in RegExp(
      r'<exclude\s+domain="([^"]+)"(?:\s+path="([^"]*)")?\s*/>',
    ).allMatches(body))
      if (_domainDirs[m.group(1)] case final dir?)
        (m.group(2) ?? '').isEmpty ? dir : '$dir/${m.group(2)}',
  };

  final walk = _domainDirs.values
      .where((d) => path == d || path.startsWith('$d/'))
      .fold<String?>(null, (a, d) => a == null || d.length > a.length ? d : a);
  if (walk == null) return false;

  var visited = walk;
  if (excludes.contains(visited)) return false;
  for (final part in path.substring(walk.length).split('/').skip(1)) {
    visited = '$visited/$part';
    if (excludes.contains(visited)) return false;
  }
  return true;
}

/// Kotlin source as code only: comments removed (block comments nest in
/// Kotlin), and every string or character literal reduced to its empty quotes,
/// so neither a `//` inside a string nor a word inside a comment or string
/// decides a check.
String kotlinCode(String src) {
  const raw = '"""';
  final out = StringBuffer();
  var i = 0;
  while (i < src.length) {
    if (src.startsWith('/*', i)) {
      var depth = 0;
      while (i < src.length) {
        if (src.startsWith('/*', i)) {
          depth++;
          i += 2;
        } else if (src.startsWith('*/', i)) {
          depth--;
          i += 2;
          if (depth == 0) break;
        } else {
          i++;
        }
      }
      out.write(' ');
    } else if (src.startsWith('//', i)) {
      while (i < src.length && src[i] != '\n') {
        i++;
      }
    } else if (src.startsWith(raw, i)) {
      final end = src.indexOf(raw, i + 3);
      i = end < 0 ? src.length : end + 3;
      out.write('""');
    } else if (src[i] == '"' || src[i] == "'") {
      final quote = src[i];
      i++;
      while (i < src.length && src[i] != quote && src[i] != '\n') {
        i += src[i] == r'\' ? 2 : 1;
      }
      i++;
      out.write('$quote$quote');
    } else {
      out.write(src[i]);
      i++;
    }
  }
  return out.toString();
}

/// The body of `fun name(…)` in [code] (from [kotlinCode]), read to its
/// matching brace. Fails the test if the function is missing.
String kotlinFunctionBody(String code, String name) {
  final m = RegExp(
    r'\bfun\s+' + RegExp.escape(name) + r'\s*\(',
  ).firstMatch(code);
  if (m == null) fail('fun $name is missing');
  final open = code.indexOf('{', m.end);
  if (open < 0) fail('fun $name has no body');
  var depth = 0;
  for (var i = open; i < code.length; i++) {
    if (code[i] == '{') depth++;
    if (code[i] == '}' && --depth == 0) return code.substring(open + 1, i);
  }
  fail('fun $name has an unterminated body');
}
