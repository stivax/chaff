/// What `presentation` is allowed to know about an open space.
library;

/// A space is open. That is all this says, and all it can say.
class SpaceSessionHandle {
  const SpaceSessionHandle();

  @override
  bool operator ==(Object other) => other is SpaceSessionHandle;

  @override
  int get hashCode => 0;

  @override
  String toString() => 'SpaceSessionHandle';
}
