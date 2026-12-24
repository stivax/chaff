/// The bundled fonts are modified copies of IBM Plex and must not carry its
/// name.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/theme/tokens.dart';
import 'package:flutter_test/flutter_test.dart';

/// The `name` table's records, by name ID.
Map<int, Set<String>> _names(File font) {
  final bytes = font.readAsBytesSync();
  final data = ByteData.sublistView(bytes);
  final names = <int, Set<String>>{};
  for (var i = 0; i < data.getUint16(4); i++) {
    final entry = 12 + 16 * i;
    if (ascii.decode(bytes.sublist(entry, entry + 4)) != 'name') continue;
    final table = data.getUint32(entry + 8);
    final strings = table + data.getUint16(table + 4);
    for (var r = 0; r < data.getUint16(table + 2); r++) {
      final record = table + 6 + 12 * r;
      final start = strings + data.getUint16(record + 10);
      final raw = bytes.sublist(start, start + data.getUint16(record + 8));
      final wide = data.getUint16(record) != 1; // 1 is Macintosh, one byte.
      (names[data.getUint16(record + 6)] ??= <String>{}).add(
        wide
            ? String.fromCharCodes(<int>[
                for (var c = 0; c + 1 < raw.length; c += 2)
                  raw[c] << 8 | raw[c + 1],
              ])
            : latin1.decode(raw),
      );
    }
  }
  return names;
}

void main() {
  final fonts = Directory(
    'assets/fonts',
  ).listSync().whereType<File>().where((f) => f.path.endsWith('.ttf')).toList();

  test('no bundled font is named Plex, and each keeps its copyright', () {
    expect(fonts, hasLength(5));
    for (final font in fonts) {
      expect(font.path, isNot(contains('Plex')));
      final names = _names(font);
      expect(names[1], isNotNull, reason: 'the reader found the family name');
      for (final MapEntry(key: id, value: values) in names.entries) {
        // 7 is IBM's trademark notice, which has to stay.
        if (id == 7) continue;
        expect(
          values.where((v) => v.contains('Plex')),
          isEmpty,
          reason: '${font.path}, name $id',
        );
      }
      expect(names[0]!.single, contains('IBM Corp.'));
      expect(names[13]!.single, contains('SIL Open Font License'));
    }
  });

  test('the theme asks only for families the app bundles', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final families = RegExp(
      r'- family: (.+)',
    ).allMatches(pubspec).map((m) => m.group(1)).toSet();
    expect(families, <String>{ChaffType.sans, ChaffType.mono});
    for (final m in RegExp(r'asset: (\S+\.ttf)').allMatches(pubspec)) {
      expect(File(m.group(1)!).existsSync(), isTrue, reason: m.group(1));
    }
  });
}
