/// Why a permanent test.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every TextField in the application refuses autocorrect and '
      'suggestions', () {
    final lib = Directory('lib');
    expect(lib.existsSync(), isTrue, reason: 'run from the repository root');

    final offenders = <String>[];
    final counted = <String>[];
    for (final entity in lib.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.readAsStringSync();
      // `EditableText` needs no separate rule — no page builds it directly, and
      // `TextField` constructs it with its own flags.
      if (!RegExp(r'\b(TextField|TextFormField)\s*\(').hasMatch(source)) {
        continue;
      }
      counted.add(entity.path);
      if (!source.contains('autocorrect: false') ||
          !source.contains('enableSuggestions: false')) {
        offenders.add(entity.path);
      }
    }

    expect(
      counted,
      isNotEmpty,
      reason:
          'the scan found no field at all — if the tree ever stops using '
          '`TextField`, this test is measuring nothing and must be rewritten '
          'for whatever replaced it',
    );
    expect(
      offenders,
      isEmpty,
      reason:
          'a text field without both flags hands its contents to the '
          'keyboard application. The hardening rule '
          'allows no exceptions; the widget tests assert each screen\'s own '
          'field precisely',
    );
  });
}
