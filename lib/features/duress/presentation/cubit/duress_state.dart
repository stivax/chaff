/// The duress screen's states. Hand-written, no fields — the same argument as
/// `UnlockState`: a field is somewhere a cause can sit.
library;

sealed class DuressState {
  const DuressState();
}

class DuressIdle extends DuressState {
  const DuressIdle();
}

class DuressWorking extends DuressState {
  const DuressWorking();
}

/// The one failure string. An add refused for any reason, or two entries that
/// do not match, or an empty one.
class DuressFailure extends DuressState {
  const DuressFailure();
}

/// Back to the record list. Reached by an accepted add and by every removal.
class DuressDone extends DuressState {
  const DuressDone();
}
