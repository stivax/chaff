/// The kernel limits that decide how much memory can actually be locked.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// What [PlatformLimits.memlockBytes] reads as when the kernel caps nothing.
const int unlimitedMemlock = -1;

/// [PlatformLimits.lockablePages] when there is no cap to divide.
const int unlimitedLockablePages = -1;

final class Rlimit extends Struct {
  @Uint64()
  external int current;
  @Uint64()
  external int max;
}

typedef _GetrlimitNative = Int32 Function(Int32 resource, Pointer<Rlimit> out);
typedef GetrlimitDart = int Function(int resource, Pointer<Rlimit> out);
typedef _SysconfNative = Int64 Function(Int32 name);
typedef SysconfDart = int Function(int name);

/// Resolved limits for the current process.
class PlatformLimits {
  const PlatformLimits({
    required this.memlockBytes,
    required this.pageSizeBytes,
  });

  /// `RLIMIT_MEMLOCK`'s soft limit, in bytes.
  final int memlockBytes;

  /// The page size locking is accounted in.
  final int pageSizeBytes;

  /// Whether the kernel declines to cap locked memory for this process.
  bool get isMemlockUnlimited => memlockBytes == unlimitedMemlock;

  /// How many single-page secure allocations can be locked at once.
  int get lockablePages {
    if (isMemlockUnlimited) return unlimitedLockablePages;
    return pageSizeBytes <= 0 ? 0 : memlockBytes ~/ pageSizeBytes;
  }

  /// Reads the limits from the kernel, refusing values no kernel produces.
  factory PlatformLimits.read() {
    // Android's bionic `libc.so` is a real ELF and `dlopen`s directly. On
    // desktop glibc it is a text linker script from `libc6-dev` — not loadable
    // — so the host process's own symbols are used instead.
    final libc = Platform.isAndroid
        ? DynamicLibrary.open('libc.so')
        : DynamicLibrary.process();

    final getrlimit = libc.lookupFunction<_GetrlimitNative, GetrlimitDart>(
      'getrlimit',
    );
    final sysconf = libc.lookupFunction<_SysconfNative, SysconfDart>('sysconf');

    // sys/resource.h: 6 on macOS. 8 on both desktop glibc and bionic — this one
    // is a kernel-ABI constant, not a libc header convention, so it is stable
    // across every Linux libc.
    final rlimitMemlock = Platform.isMacOS ? 6 : 8;
    final int scPageSize;
    if (Platform.isMacOS) {
      scPageSize = 29;
    } else if (Platform.isAndroid) {
      scPageSize = 0x27;
    } else {
      scPageSize = 30;
    }

    final out = calloc<Rlimit>();
    try {
      final rc = getrlimit(rlimitMemlock, out);
      if (rc != 0) {
        throw StateError('getrlimit(RLIMIT_MEMLOCK) failed');
      }
      return PlatformLimits(
        memlockBytes: out.ref.current,
        pageSizeBytes: sysconf(scPageSize),
      ).._requirePlausible();
    } finally {
      calloc.free(out);
    }
  }

  /// Throws unless [isPlausible]. Kept off the constructor on purpose: tests
  /// build implausible instances to assert against [isPlausible] directly.
  void _requirePlausible() {
    if (!isPlausible) {
      throw StateError(
        'implausible platform limits — $this. A wrong _SC_/RLIMIT_ constant '
        'yields a silently wrong lock ceiling; refusing to run.',
      );
    }
  }

  /// Whether the values look like a kernel produced them.
  bool get isPlausible {
    if (pageSizeBytes < 512 || pageSizeBytes > 1 << 20) return false;
    if (pageSizeBytes & (pageSizeBytes - 1) != 0) return false; // power of two
    // `RLIM_INFINITY` is the one negative the kernel really produces; any other
    // is the wrong-constant symptom this guard was written for.
    if (memlockBytes < 0 && !isMemlockUnlimited) return false;
    return true;
  }

  @override
  String toString() {
    final memlock = isMemlockUnlimited ? 'unlimited' : '$memlockBytes B';
    final pages = isMemlockUnlimited ? 'uncapped' : '$lockablePages';
    return 'PlatformLimits(memlock: $memlock, page: $pageSizeBytes B, '
        'lockable pages: $pages)';
  }
}
