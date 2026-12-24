/// The libsodium symbols the product reaches, asserted over `lib/` rather than
/// remembered.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Every quoted libsodium export name in a Dart source.
final _symbol = RegExp(
  r"""['"]((?:crypto|sodium|randombytes)_[a-z0-9_]+)['"]""",
);

Set<String> _symbolsIn(String source) =>
    _symbol.allMatches(source).map((m) => m.group(1)!).toSet();

void main() {
  test('lib/ binds exactly the ten symbols the deferral was priced on', () {
    final found = <String>{};
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is File && file.path.endsWith('.dart')) {
        found.addAll(_symbolsIn(file.readAsStringSync()));
      }
    }
    expect(
      found,
      <String>{
        'sodium_init',
        'sodium_version_string',
        'crypto_pwhash',
        'crypto_kdf_hkdf_sha512_extract',
        'crypto_kdf_hkdf_sha512_expand',
        'crypto_aead_xchacha20poly1305_ietf_encrypt',
        'crypto_aead_xchacha20poly1305_ietf_decrypt',
        'sodium_malloc',
        'sodium_free',
        'sodium_memzero',
      },
      reason:
          'a new libsodium symbol needs a CVE check: check it against the '
          'advisories for the pinned version before changing this set',
    );
  });

  test('the control: the matcher sees the advisory\'s function', () {
    expect(
      _symbolsIn(
        "lib.lookupFunction<A, B>('crypto_core_ed25519_is_valid_point')",
      ),
      <String>{'crypto_core_ed25519_is_valid_point'},
    );
  });
}
