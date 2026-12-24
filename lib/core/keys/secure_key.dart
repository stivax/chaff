/// A handle to key material living outside the Dart heap.
library;

import 'dart:ffi';
import 'dart:typed_data';

import 'libsodium_memory.dart';

/// Key material in native memory, owned by `core/keys` and by nothing else.
class SecureKey implements Finalizable {
  SecureKey._(this._pointer, this.length, this._memory, this._onDispose);

  final Pointer<Uint8> _pointer;
  final LibsodiumMemory _memory;
  final void Function(SecureKey) _onDispose;

  /// Length in bytes of the key material, not of the allocation.
  final int length;

  bool _disposed = false;

  /// Whether [dispose] has already run.
  bool get isDisposed => _disposed;

  /// The native address, for calls that take a pointer.
  Pointer<Uint8> get pointer {
    _assertLive();
    return _pointer;
  }

  /// A view over the native bytes.
  Uint8List get bytes {
    _assertLive();
    return _pointer.asTypedList(length);
  }

  /// Zeroes the material and releases the allocation.
  void dispose() {
    if (_disposed) return;
    _memory.memzero(_pointer, length);
    _memory.free(_pointer);
    _disposed = true;
    _onDispose(this);
  }

  void _assertLive() {
    if (_disposed) {
      throw StateError('SecureKey used after dispose');
    }
  }

  /// Never renders the material.
  @override
  String toString() => 'SecureKey(length: $length, disposed: $_disposed)';
}

/// Construction is restricted to the allocator, which is what makes the live
/// count in `SecureKeyAllocator` an invariant rather than a convention.
SecureKey makeSecureKey(
  Pointer<Uint8> pointer,
  int length,
  LibsodiumMemory memory,
  void Function(SecureKey) onDispose,
) => SecureKey._(pointer, length, memory, onDispose);
