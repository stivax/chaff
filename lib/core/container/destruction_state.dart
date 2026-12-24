/// The failure counter and the in-progress marker `DESTROY_CONTAINER` needs.
library;

import 'dart:io';
import 'dart:typed_data';

import 'container_location.dart';

/// Consecutive failed opens after which an armed container destroys itself.
const int destructionThreshold = 10;

/// What the counter file says.
class DestructionState {
  const DestructionState({required this.failures, required this.destroying});

  const DestructionState.clean() : failures = 0, destroying = false;

  /// Consecutive failed opens. Reset by entry into an existing space.
  final int failures;

  /// Whether a `DESTROY_CONTAINER` began and has not been seen to finish.
  final bool destroying;

  /// Whether a destruction is owed: begun and unfinished, or earned and not yet
  /// begun.
  bool get owed => destroying || failures >= destructionThreshold;

  @override
  bool operator ==(Object other) =>
      other is DestructionState &&
      other.failures == failures &&
      other.destroying == destroying;

  @override
  int get hashCode => Object.hash(failures, destroying);
}

/// Three fixed bytes: `version, destroying, failures`.
class DestructionStateStore {
  DestructionStateStore({required ContainerLocation location})
    : _file = File(location.attemptsFile),
      _next = File(location.attemptsTempPath);

  static const int _version = 1;

  /// The count saturates rather than wrapping: a byte that rolled over would
  /// walk back down through the threshold and disarm itself.
  static const int _maxFailures = 255;

  final File _file;

  /// Where a new version is written before it replaces [_file].
  final File _next;

  /// What the file said when this process last knew. Nothing else writes it, so
  /// it still says that while it cannot be read.
  DestructionState? _seen;

  /// A space was entered and the reset did not land. Until it does, the count
  /// on disk is from before that entry.
  bool _resetPending = false;

  /// Reads the state, or returns [DestructionState.clean].
  DestructionState load() => _known() ?? const DestructionState.clean();

  /// [load], except that a file which exists and could not be read is `null`
  /// rather than a guess.
  DestructionState? _known() {
    try {
      final bytes = _bytes();
      return _seen = bytes == null
          ? const DestructionState.clean()
          : _parse(bytes) ?? const DestructionState.clean();
    } catch (_) {
      return null;
    }
  }

  /// What the file holds, or `null` when there is provably no file.
  Uint8List? _bytes() {
    try {
      return _file.readAsBytesSync();
    } on PathNotFoundException {
      return null;
    }
  }

  /// The state [bytes] spell, or `null` when they spell none.
  static DestructionState? _parse(Uint8List bytes) {
    if (bytes.length != 3 || bytes[0] != _version) return null;
    final destroying = bytes[1];
    if (destroying != 0 && destroying != 1) return null;
    return DestructionState(failures: bytes[2], destroying: destroying == 1);
  }

  /// Whether the file provably says that nothing is owed: it is absent, or it
  /// was read and it spells the clean state.
  bool _provablyClean() {
    try {
      final bytes = _bytes();
      const clean = DestructionState.clean();
      if (bytes != null && _parse(bytes) != clean) return false;
      _seen = clean;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Writes the state. Best-effort `bool`, like the choices file.
  bool save(DestructionState state) {
    final out = Uint8List(3);
    out[0] = _version;
    out[1] = state.destroying ? 1 : 0;
    out[2] = state.failures > _maxFailures ? _maxFailures : state.failures;
    try {
      _next.writeAsBytesSync(out, flush: true);
      _next.renameSync(_file.path);
      _seen = _parse(out);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Records one more failed open and returns the count as it is on disk.
  int recordFailure() {
    final read = _known();
    if (read == null) return 0;
    final current = _resetPending && !read.owed
        ? const DestructionState.clean()
        : read;
    final next = current.failures >= _maxFailures
        ? _maxFailures
        : current.failures + 1;
    if (save(
      DestructionState(failures: next, destroying: current.destroying),
    )) {
      _resetPending = false;
    }
    return load().failures;
  }

  /// Forgets the run of failures. Called after entry into an existing space.
  bool clearFailures() {
    final current = _known() ?? _seen;
    if (current == null) {
      _resetPending = true;
      return false;
    }
    if (current.owed) return false;
    if (current.failures == 0) {
      // Nothing to clear, and no reason to touch a file's timestamps.
      _resetPending = false;
      return true;
    }
    if (!save(const DestructionState.clean()) || !_provablyClean()) delete();
    _resetPending = !_provablyClean();
    return !_resetPending;
  }

  /// Tries again a reset that did not land, if there is one. Called when a
  /// space is left.
  void retryReset() {
    if (_resetPending) clearFailures();
  }

  /// Marks a destruction as begun — durably, before the first byte changes.
  bool markDestroying() {
    save(const DestructionState(failures: 0, destroying: true));
    return load().destroying;
  }

  /// Marks it finished, and forgets the failures that caused it.
  bool clearDestroying() {
    if (!save(const DestructionState.clean()) || !_provablyClean()) delete();
    return _provablyClean();
  }

  /// Forgets everything an earlier container left here, before a new one is
  /// built. Returns whether nothing is left to be read later.
  bool clearForNewContainer() {
    delete();
    if (!_provablyClean()) save(const DestructionState.clean());
    return _provablyClean();
  }

  /// Removes the file entirely. Used once the container is gone anyway.
  void delete() {
    for (final file in <File>[_file, _next]) {
      try {
        file.deleteSync();
      } catch (_) {
        // Best effort: the container is already gone.
      }
    }
  }
}
