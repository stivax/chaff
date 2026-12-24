/// Resetting the container's `mtime`, and what that does not buy.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// `AT_FDCWD` — resolve the path relative to the working directory.
const int _atFdcwd = -100;

/// `struct timespec`.
final class _Timespec extends Struct {
  @Int64()
  external int tvSec;

  @Int64()
  external int tvNsec;
}

typedef _UtimensatNative =
    Int32 Function(Int32, Pointer<Utf8>, Pointer<_Timespec>, Int32);
typedef _UtimensatDart =
    int Function(int, Pointer<Utf8>, Pointer<_Timespec>, int);

/// Sets a file's access and modification times.
class FileTimes {
  FileTimes({DynamicLibrary? libc})
    : _utimensat = (libc ?? _openLibc())
          .lookupFunction<_UtimensatNative, _UtimensatDart>('utimensat');

  final _UtimensatDart _utimensat;

  // Android's bionic `libc.so` is a real ELF and `dlopen`s directly. On desktop
  // glibc it is a text linker script from `libc6-dev` — not loadable — so the
  // host process's own symbols are used instead.
  static DynamicLibrary _openLibc() => Platform.isAndroid
      ? DynamicLibrary.open('libc.so')
      : DynamicLibrary.process();

  /// Sets `atime` and `mtime` on [path] to [to].
  bool reset(String path, {DateTime? to}) {
    final at = (to ?? epoch).toUtc();
    final times = calloc<_Timespec>(2);
    final pathPtr = path.toNativeUtf8();
    try {
      for (var i = 0; i < 2; i++) {
        times[i]
          ..tvSec = at.millisecondsSinceEpoch ~/ 1000
          ..tvNsec = (at.millisecondsSinceEpoch % 1000) * 1000000;
      }
      return _utimensat(_atFdcwd, pathPtr, times, 0) == 0;
    } finally {
      calloc
        ..free(times)
        ..free(pathPtr);
    }
  }

  /// The one instant every Chaff container claims to have been written at.
  static final DateTime epoch = DateTime.utc(2020);
}
