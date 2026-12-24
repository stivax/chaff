/// The unlock screen's four outcome states, and one state that is not an
/// outcome.
library;

sealed class UnlockState {
  const UnlockState();
}

/// The field, empty. Cold start, resume, quick exit and a returned-from session
/// all land here identically.
class UnlockIdle extends UnlockState {
  const UnlockIdle();
}

/// The class choice after a long press — the shell shows the screen that asks
/// it.
class UnlockChoosing extends UnlockState {
  const UnlockChoosing();
}

/// An indeterminate indicator, for `OPEN_TIME_BUDGET`, whatever the outcome.
class UnlockWorking extends UnlockState {
  const UnlockWorking();
}

/// The field clears, one fixed message, one fixed animation. Always the same.
class UnlockFailure extends UnlockState {
  const UnlockFailure();
}

/// Transition to the record list. Carries no handle: the open space lives in
/// `data`.
class UnlockSuccess extends UnlockState {
  const UnlockSuccess();
}
