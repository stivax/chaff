/// The typed secret as bytes — the earliest place a `String` can become one.
library;

import 'dart:convert';
import 'dart:typed_data';

/// The bytes of a typed secret, for the field to hand over.
Uint8List bytesOf(String typed) => Uint8List.fromList(utf8.encode(typed));

/// Whether [secret] reaches the key derivation as the same bytes an empty field
/// does.
bool derivesLikeEmpty(List<int> secret) =>
    secret.isEmpty || (secret.length == 1 && secret[0] == 0);
