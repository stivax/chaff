/// [LibsodiumMemory] backed by the real library.
library;

import 'dart:ffi';

import '../crypto/libsodium_bindings.dart';
import 'libsodium_memory.dart';

class SodiumMemory implements LibsodiumMemory {
  SodiumMemory(this._bindings);

  final LibsodiumBindings _bindings;

  @override
  Pointer<Uint8> malloc(int size) => _bindings.secureMalloc(size);

  @override
  void free(Pointer<Uint8> pointer) => _bindings.secureFree(pointer);

  @override
  void memzero(Pointer<Uint8> pointer, int length) =>
      _bindings.memzero(pointer, length);
}
