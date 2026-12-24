/// Opaque on purpose, and it is not a block index.
library;

import 'dart:typed_data';

class RecordRef {
  RecordRef(Uint8List bytes) : _bytes = Uint8List.fromList(bytes);

  /// Copied in and copied out, so no caller shares a buffer with the record.
  final Uint8List _bytes;

  /// For `data` only. `domain` and `presentation` have no use for these bytes
  /// and no member here invites them to look.
  Uint8List get value => Uint8List.fromList(_bytes);

  @override
  bool operator ==(Object other) {
    if (other is! RecordRef || other._bytes.length != _bytes.length) {
      return false;
    }
    for (var i = 0; i < _bytes.length; i++) {
      if (other._bytes[i] != _bytes[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(_bytes);

  /// Never the bytes.
  @override
  String toString() => 'RecordRef(…)';
}
