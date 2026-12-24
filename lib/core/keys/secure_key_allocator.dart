/// Allocates key material, and counts it.
library;

import 'dart:ffi';

import 'libsodium_memory.dart';
import 'platform_limits.dart';
import 'secure_key.dart';

/// libsodium's canary, prepended inside the locked region.
const int sodiumCanaryBytes = 16;

/// Raised when the design's key budget would be exceeded.
class SecureAllocationLimitExceeded implements Exception {
  const SecureAllocationLimitExceeded(
    this.livePages,
    this.requested,
    this.ceiling,
  );

  /// Pages already locked by this allocator.
  final int livePages;

  /// Pages the refused allocation would have needed.
  final int requested;

  /// Pages the kernel will lock for this process.
  final int ceiling;

  @override
  String toString() =>
      'SecureAllocationLimitExceeded: $livePages of $ceiling lockable pages '
      'in use, $requested more requested. Past the ceiling libsodium stops '
      'locking silently, so allocating anyway would hand back key '
      'material that only looks protected.';
}

class SecureKeyAllocator {
  SecureKeyAllocator({
    required LibsodiumMemory memory,
    required PlatformLimits limits,
    int? ceilingOverride,
  }) : _memory = memory,
       _limits = limits,
       ceiling = ceilingOverride ?? limits.lockablePages;

  final LibsodiumMemory _memory;
  final PlatformLimits _limits;

  /// The maximum number of live allocations that can still be locked.
  final int ceiling;

  /// Whether there is a ceiling to stay under at all.
  bool get hasCeiling => ceiling != unlimitedLockablePages;

  final Map<SecureKey, int> _live = <SecureKey, int>{};
  int _livePages = 0;
  int _highWaterMark = 0;

  /// Handles currently outstanding.
  int get liveCount => _live.length;

  /// Locked pages currently outstanding.
  int get livePages => _livePages;

  /// The largest [livePages] reached in this process.
  int get highWaterMark => _highWaterMark;

  /// Pages `sodium_malloc` will lock for a request of [length] bytes.
  int pagesFor(int length) {
    final page = _limits.pageSizeBytes;
    return (length + sodiumCanaryBytes + page - 1) ~/ page;
  }

  PlatformLimits get limits => _limits;

  /// Allocates [length] bytes of key material.
  SecureKey allocate(int length) {
    if (length <= 0) {
      throw ArgumentError.value(length, 'length', 'must be positive');
    }
    final pages = pagesFor(length);
    if (hasCeiling && _livePages + pages > ceiling) {
      throw SecureAllocationLimitExceeded(_livePages, pages, ceiling);
    }

    final pointer = _memory.malloc(length);
    if (pointer == nullptr) {
      throw StateError('sodium_malloc returned null');
    }

    final key = makeSecureKey(pointer, length, _memory, _release);
    _live[key] = pages;
    _livePages += pages;
    if (_livePages > _highWaterMark) {
      _highWaterMark = _livePages;
    }
    return key;
  }

  void _release(SecureKey key) {
    final pages = _live.remove(key);
    if (pages != null) _livePages -= pages;
  }

  /// Disposes every outstanding handle.
  void disposeAll() {
    for (final key in _live.keys.toList()) {
      key.dispose();
    }
  }
}
