/// Boundaries asserted over the package structure rather than remembered.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Every relative `import` inside [path], resolved against it, as a normalised
/// POSIX path. Package imports are returned as written.
List<(String source, String target)> _importsOf(String path) {
  final out = <(String, String)>[];
  final dir = File(path).parent.path;
  final pattern = RegExp(r'''^\s*import\s+['"]([^'"]+)['"]''');
  for (final line in File(path).readAsLinesSync()) {
    final m = pattern.firstMatch(line);
    if (m == null) continue;
    var target = m.group(1)!;
    if (target.startsWith('package:chaff/')) {
      target = 'lib/${target.substring('package:chaff/'.length)}';
    } else if (!target.startsWith('package:') &&
        !target.startsWith('dart:') &&
        target.endsWith('.dart')) {
      final parts = <String>[...dir.split('/'), ...target.split('/')];
      final resolved = <String>[];
      for (final part in parts) {
        if (part == '.' || part.isEmpty) continue;
        if (part == '..') {
          resolved.removeLast();
        } else {
          resolved.add(part);
        }
      }
      target = resolved.join('/');
    } else {
      continue;
    }
    out.add((path, target));
  }
  return out;
}

/// Anything that can reach a path.
final _fileApis = <RegExp>[
  RegExp(r'\bFile\s*\('),
  RegExp(r'\bFile\.'),
  RegExp(r'\bDirectory\s*\('),
  RegExp(r'\bRandomAccessFile\b'),
  RegExp(r'\bIOSink\b'),
  RegExp(r'\bLink\s*\('),
  RegExp(r'\.openRead\s*\('),
  RegExp(r'\.openWrite\s*\('),
  RegExp(r'\.readAsBytes'),
  RegExp(r'\.writeAsBytes'),
];

/// Strips comments before scanning.
String _withoutComments(String source) => source
    .replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '')
    .split('\n')
    .map((line) {
      final marker = line.indexOf('//');
      return marker < 0 ? line : line.substring(0, marker);
    })
    .join('\n');

void main() {
  test('only core/container reaches the filesystem', () {
    final offenders = <String>[];

    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll(r'\', '/');
      if (path.startsWith('lib/core/container/')) continue;

      final source = _withoutComments(entity.readAsStringSync());
      for (final api in _fileApis) {
        if (api.hasMatch(source)) {
          offenders.add('$path — ${api.pattern}');
          break;
        }
      }
    }

    expect(
      offenders,
      isEmpty,
      reason:
          'every byte that reaches the container must pass through '
          'core/container, and these files bypass it:\n'
          '${offenders.join('\n')}',
    );
  });

  test('no feature imports another feature', () {
    final offenders = <String>[];

    for (final entity in Directory('lib/features').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.path.replaceAll(r'\', '/');
      final from = _featureOf(source);
      for (final (_, target) in _importsOf(source)) {
        final to = _featureOf(target);
        if (to != null && to != from) offenders.add('$source → $target');
      }
    }

    expect(
      offenders,
      isEmpty,
      reason:
          'features share the session contract in core/session '
          '(no feature depends on another feature); '
          'these imports reach into another feature instead:\n'
          '${offenders.join('\n')}',
    );
  });

  test('no presentation reaches its own data layer', () {
    final offenders = <String>[];

    for (final entity in Directory('lib/features').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.path.replaceAll(r'\', '/');
      final parts = source.split('/');
      // features/<name>/presentation/...
      if (parts.length < 4 || parts[2] != 'presentation') continue;
      final from = parts.sublist(0, 3).join('/');
      for (final (_, target) in _importsOf(source)) {
        if (target.startsWith('$from/data/')) {
          offenders.add('$source → $target');
        }
      }
    }

    expect(
      offenders,
      isEmpty,
      reason:
          'failure causes stop at the data boundary ('
          'boundary 3); an import from presentation into data is a path '
          'around the interface that enforces it:\n'
          '${offenders.join('\n')}',
    );
  });
}

/// The feature directory a path lives under — `features/<name>/…` — or `null`
/// when the path is not inside a single feature.
String? _featureOf(String posixPath) {
  final parts = posixPath.split('/');
  final i = parts.indexOf('features');
  if (i < 0 || i + 1 >= parts.length) return null;
  return parts[i + 1];
}
