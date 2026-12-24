/// The subset of libsodium `core/keys` needs.
library;

import 'dart:ffi';

/// Secure allocation, zeroing and release.
abstract interface class LibsodiumMemory {
  Pointer<Uint8> malloc(int size);
  void free(Pointer<Uint8> pointer);
  void memzero(Pointer<Uint8> pointer, int length);
}
