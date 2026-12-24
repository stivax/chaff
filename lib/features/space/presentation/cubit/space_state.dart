/// The record list's states.
library;

import '../../domain/entities/space_record.dart';

sealed class SpaceState {
  const SpaceState();
}

class SpaceLoading extends SpaceState {
  const SpaceLoading();
}

/// The records, newest first. An empty list is the empty state; nothing else.
class SpaceLoaded extends SpaceState {
  const SpaceLoaded(this.records);

  final List<SpaceRecord> records;
}

/// Something did not work. Rendered as the same thing every other failure is.
class SpaceFailure extends SpaceState {
  const SpaceFailure();
}

/// The space is closed and its keys are zeroed. the unlock screen is where this
/// goes.
class SpaceClosed extends SpaceState {
  const SpaceClosed();
}
