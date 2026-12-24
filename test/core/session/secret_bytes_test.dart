/// What `secret_bytes.dart` claims about which typed strings are one secret —
/// each claim with an `expect` beside it.
library;

import 'package:chaff/core/session/secret_bytes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only the empty string and U+0000 derive like the empty field', () {
    expect(derivesLikeEmpty(bytesOf('')), isTrue);
    expect(derivesLikeEmpty(bytesOf('\u0000')), isTrue);
    for (final other in <String>['\u0000\u0000', ' ', '0', '\uD800', '﻿']) {
      expect(
        derivesLikeEmpty(bytesOf(other)),
        isFalse,
        reason: other.codeUnits.toString(),
      );
    }
  });

  test('lone surrogates and U+FFFD collapse to one secret', () {
    final replacement = bytesOf('�');
    for (final lone in <String>['\uD800', '\uDBFF', '\uDC00']) {
      expect(bytesOf(lone), replacement, reason: lone.codeUnits.toString());
    }
  });

  test('a BOM is kept, and NFC and NFD are different secrets', () {
    expect(bytesOf('﻿x'), isNot(bytesOf('x')));
    expect(bytesOf('é'), isNot(bytesOf('é')));
  });
}
