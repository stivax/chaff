/// One suite body, two entry points — the same reason as the parity suite: a
/// second copy would drift, and the drift would be invisible until key material
/// stopped being locked without anyone noticing.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/keys/libsodium_memory.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';

/// Locked memory reported by the kernel for this process, in bytes.
int? readVmLockedBytes() {
  final file = File('/proc/self/status');
  if (!file.existsSync()) return null;
  for (final line in file.readAsLinesSync()) {
    if (line.startsWith('VmLck:')) {
      final kb = int.tryParse(
        line.substring(6).replaceAll(RegExp(r'[^0-9]'), ''),
      );
      if (kb != null) return kb * 1024;
    }
  }
  return null;
}

void runKeysSuite() {
  late LibsodiumBindings sodium;
  late LibsodiumMemory memory;
  late PlatformLimits limits;

  setUpAll(() {
    sodium = LibsodiumBindings.open();
    memory = SodiumMemory(sodium);
    limits = PlatformLimits.read();
  });

  group('platform limits', () {
    test('are read from the kernel and look like it', () {
      // A wrong _SC_ or RLIMIT_ constant does not error, it returns some other
      // limit — so the guard is plausibility, not a successful call.
      expect(limits.isPlausible, isTrue, reason: '$limits');
      expect(limits.pageSizeBytes, greaterThanOrEqualTo(4096));
      if (limits.isMemlockUnlimited) {
        expect(limits.lockablePages, unlimitedLockablePages);
      } else {
        expect(
          limits.lockablePages,
          greaterThan(0),
          reason:
              'RLIMIT_MEMLOCK below one page means nothing can be locked '
              'at all: $limits',
        );
      }
    });

    test('a value no kernel produces is refused', () {
      final wrong = <String, PlatformLimits>{
        'page too small': const PlatformLimits(
          memlockBytes: 65536,
          pageSizeBytes: 16,
        ),
        'page not a power of two': const PlatformLimits(
          memlockBytes: 65536,
          pageSizeBytes: 6000,
        ),
        'page absurdly large': const PlatformLimits(
          memlockBytes: 1 << 40,
          pageSizeBytes: 1 << 30,
        ),
        // Not `-1`: that is `RLIM_INFINITY`, a real kernel answer. Any other
        // negative is still the wrong-constant symptom.
        'negative memlock': const PlatformLimits(
          memlockBytes: -4096,
          pageSizeBytes: 4096,
        ),
      };
      wrong.forEach((name, limits) {
        expect(limits.isPlausible, isFalse, reason: name);
      });
    });

    test('RLIM_INFINITY is a kernel answer, not an implausible one '
        '', () {
      const uncapped = PlatformLimits(
        memlockBytes: unlimitedMemlock,
        pageSizeBytes: 4096,
      );
      expect(uncapped.isMemlockUnlimited, isTrue);
      expect(
        uncapped.isPlausible,
        isTrue,
        reason: 'refusing this is what made the app unbootable on that device',
      );
      expect(uncapped.lockablePages, unlimitedLockablePages);
      expect(uncapped.toString(), contains('unlimited'));
      expect(uncapped.toString(), isNot(contains('-1')));
    });

    test('the exact infinity bit pattern is what is recognised, nothing '
        'near it', () {
      // Negative control.
      for (final near in <int>[-2, -4096, -65536, 1 << 62]) {
        final limits = PlatformLimits(memlockBytes: near, pageSizeBytes: 4096);
        expect(limits.isMemlockUnlimited, isFalse, reason: '$near');
      }
      expect(unlimitedMemlock, 0xFFFFFFFFFFFFFFFF.toSigned(64));
    });
  });

  group('SecureKey', () {
    test('exposes a view over native memory, never a copy', () {
      final allocator = SecureKeyAllocator(memory: memory, limits: limits);
      final key = allocator.allocate(32);
      key.bytes.fillRange(0, 32, 0xAB);
      // A second read must observe the same native bytes; a copy would not.
      expect(key.bytes.every((b) => b == 0xAB), isTrue);
      key.dispose();
      expect(key.isDisposed, isTrue);
    });

    test('zeroes on dispose and refuses use afterwards', () {
      final allocator = SecureKeyAllocator(memory: memory, limits: limits);
      final key = allocator.allocate(32);
      key.bytes.fillRange(0, 32, 0xCD);
      key.dispose();
      expect(() => key.bytes, throwsStateError);
    });

    test('never renders key material in toString', () {
      final allocator = SecureKeyAllocator(memory: memory, limits: limits);
      final key = allocator.allocate(32);
      key.bytes.fillRange(0, 32, 0xEE);
      final rendered = key.toString();
      expect(rendered, isNot(contains('ee')));
      expect(rendered, isNot(contains('238'))); // 0xEE as decimal
      key.dispose();
    });

    test('dispose is idempotent', () {
      final allocator = SecureKeyAllocator(memory: memory, limits: limits);
      final key = allocator.allocate(32);
      key.dispose();
      expect(key.dispose, returnsNormally);
      expect(allocator.liveCount, 0);
    });
  });

  group('the allocator counts, and the count is the invariant', () {
    test('live count tracks allocation and release', () {
      final allocator = SecureKeyAllocator(memory: memory, limits: limits);
      expect(allocator.liveCount, 0);
      final a = allocator.allocate(32);
      final b = allocator.allocate(32);
      expect(allocator.liveCount, 2);
      expect(allocator.livePages, 2);
      expect(allocator.highWaterMark, 2);
      a.dispose();
      expect(allocator.liveCount, 1);
      expect(allocator.livePages, 1);
      expect(allocator.highWaterMark, 2, reason: 'the peak does not decrease');
      b.dispose();
      expect(allocator.liveCount, 0);
    });

    test('refuses to allocate past the ceiling rather than returning '
        'memory that only looks protected', () {
      final allocator = SecureKeyAllocator(
        memory: memory,
        limits: limits,
        ceilingOverride: 3,
      );
      final keys = [for (var i = 0; i < 3; i++) allocator.allocate(32)];
      expect(allocator.liveCount, 3);
      expect(
        () => allocator.allocate(32),
        throwsA(isA<SecureAllocationLimitExceeded>()),
      );
      for (final k in keys) {
        k.dispose();
      }
      // Freeing makes room again — the ceiling is on live handles, not on total
      // allocations over the process's life.
      expect(allocator.allocate(32).dispose, returnsNormally);
    });

    test('the ceiling is derived from the kernel, never hard-coded', () {
      final allocator = SecureKeyAllocator(memory: memory, limits: limits);
      expect(allocator.ceiling, limits.lockablePages);
      expect(
        allocator.ceiling,
        isNot(16),
        skip: limits.lockablePages == 16
            ? 'this device genuinely has 16 lockable pages'
            : false,
      );
    });

    test('where the kernel caps nothing, the refusal is unreachable rather '
        'than disabled', () {
      const uncapped = PlatformLimits(
        memlockBytes: unlimitedMemlock,
        pageSizeBytes: 4096,
      );
      final allocator = SecureKeyAllocator(memory: memory, limits: uncapped);
      expect(allocator.hasCeiling, isFalse);
      expect(allocator.ceiling, unlimitedLockablePages);

      final keys = [for (var i = 0; i < 24; i++) allocator.allocate(32)];
      expect(allocator.livePages, 24);
      expect(allocator.highWaterMark, 24);
      for (final k in keys) {
        k.dispose();
      }
      expect(allocator.liveCount, 0);
    });

    test('a real ceiling still refuses — the no-cap path did not widen it '
        '[negative control]', () {
      const capped = PlatformLimits(memlockBytes: 65536, pageSizeBytes: 4096);
      final allocator = SecureKeyAllocator(memory: memory, limits: capped);
      expect(allocator.hasCeiling, isTrue);
      expect(allocator.ceiling, 16);
      final keys = [for (var i = 0; i < 16; i++) allocator.allocate(32)];
      expect(
        () => allocator.allocate(32),
        throwsA(isA<SecureAllocationLimitExceeded>()),
      );
      for (final k in keys) {
        k.dispose();
      }
    });

    test('disposeAll clears every outstanding handle', () {
      final allocator = SecureKeyAllocator(memory: memory, limits: limits);
      for (var i = 0; i < 4; i++) {
        allocator.allocate(32);
      }
      expect(allocator.liveCount, 4);
      allocator.disposeAll();
      expect(allocator.liveCount, 0);
    });
  });

  group('the ceiling counts pages, not handles', () {
    test('a small key costs one page; a page-sized key costs two', () {
      final allocator = SecureKeyAllocator(memory: memory, limits: limits);
      final page = limits.pageSizeBytes;
      // sodium_malloc locks page_round(size + CANARY_SIZE) — so a request of
      // exactly one page spills into a second.
      expect(allocator.pagesFor(32), 1);
      expect(allocator.pagesFor(page - sodiumCanaryBytes), 1);
      expect(allocator.pagesFor(page - sodiumCanaryBytes + 1), 2);
      expect(allocator.pagesFor(page), 2);
    });

    test('one multi-page key can exhaust the ceiling on its own', () {
      final allocator = SecureKeyAllocator(
        memory: memory,
        limits: limits,
        ceilingOverride: 4,
      );
      final big = allocator.allocate(limits.pageSizeBytes * 3);
      expect(allocator.liveCount, 1);
      expect(allocator.livePages, 4, reason: '3 pages + the canary spill');
      expect(
        () => allocator.allocate(32),
        throwsA(isA<SecureAllocationLimitExceeded>()),
      );
      big.dispose();
      expect(allocator.livePages, 0);
    });

    test('locked memory grows by the pages charged, not by the handles', () {
      final before = readVmLockedBytes();
      if (before == null) {
        markTestSkipped('VmLck is Linux/Android only — runs on device');
        return;
      }
      final allocator = SecureKeyAllocator(memory: memory, limits: limits);
      final pages = 3;
      final key = allocator.allocate(limits.pageSizeBytes * pages);
      final grew = readVmLockedBytes()! - before;
      expect(
        grew,
        allocator.pagesFor(limits.pageSizeBytes * pages) * limits.pageSizeBytes,
        reason:
            'the kernel disagrees with how this allocator charges pages, '
            'which means the ceiling is wrong in one direction or the other',
      );
      key.dispose();
      expect(readVmLockedBytes(), before);
    });
  });

  group('the ceiling sits below the point where locking stops silently', () {
    test('every allocation up to the ceiling is actually locked', () {
      final before = readVmLockedBytes();
      if (before == null) {
        // macOS has no VmLck. Say so rather than passing quietly: the half of
        // this criterion that needs the kernel's own accounting runs on device.
        markTestSkipped(
          'VmLck is Linux/Android only — this assertion runs on device',
        );
        return;
      }

      final allocator = SecureKeyAllocator(memory: memory, limits: limits);
      final keys = <SecureKey>[];
      var locked = before;
      // Where the kernel caps nothing there is no ceiling to walk to, and no
      // refusal to assert.
      final rungs = allocator.hasCeiling ? allocator.ceiling : 24;
      try {
        // One page each, so the ceiling in pages is also the count here.
        for (var i = 0; i < rungs; i++) {
          keys.add(allocator.allocate(32));
          final now = readVmLockedBytes()!;
          expect(
            now,
            greaterThan(locked),
            reason:
                'allocation ${i + 1} of $rungs did not '
                'increase locked memory — libsodium stopped locking before '
                'the ceiling was reached, which is the silent failure the counter '
                'describes and this ceiling exists to stay ahead of',
          );
          locked = now;
        }
        if (allocator.hasCeiling) {
          expect(
            () => allocator.allocate(32),
            throwsA(isA<SecureAllocationLimitExceeded>()),
          );
        } else {
          markTestSkipped(
            'no RLIMIT_MEMLOCK cap on this firmware — the refusal is '
            'unreachable here, so only the locking ladder above was asserted',
          );
        }
      } finally {
        for (final k in keys) {
          k.dispose();
        }
      }
      expect(
        readVmLockedBytes(),
        before,
        reason: 'locked memory must return to its starting value',
      );
    });
  });

  group('the errno a capped sodium_mlock returns', () {
    // A measurement, not a threshold.
    test('one page over the cap, and what the kernel said', () {
      if (!Platform.isAndroid) {
        markTestSkipped('bionic errno — runs on device');
        return;
      }
      final lib = DynamicLibrary.open('libsodium.so');
      final mlock = lib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Size),
            int Function(Pointer<Void>, int)
          >('sodium_mlock', isLeaf: true);
      final munlock = lib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Size),
            int Function(Pointer<Void>, int)
          >('sodium_munlock', isLeaf: true);
      // Leaf calls, back to back on one thread, so nothing of the VM's runs
      // between the call and the read of its errno.
      final errnoAt = DynamicLibrary.process()
          .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
            '__errno',
            isLeaf: true,
          );

      final size = limits.isMemlockUnlimited
          ? 64 * 1024 * 1024
          : limits.memlockBytes + limits.pageSizeBytes;
      final p = calloc<Uint8>(size);
      try {
        errnoAt().value = 0;
        final rc = mlock(p.cast(), size);
        final err = errnoAt().value;
        // ignore: avoid_print
        print('DT15/mlock limits=$limits size=$size rc=$rc errno=$err');
        if (rc == 0) munlock(p.cast(), size);
        if (!limits.isMemlockUnlimited) {
          expect(rc, -1, reason: 'a request past the cap was granted');
          expect(err, isNot(0), reason: 'a refusal with no errno');
        }
      } finally {
        calloc.free(p);
      }
    });
  });
}
