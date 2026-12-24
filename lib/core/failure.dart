/// The one failure type that exists above `data`.
library;

/// Something did not work. That is the entire content of this type.
class Failure {
  const Failure();

  @override
  bool operator ==(Object other) => other is Failure;

  @override
  int get hashCode => 0;

  /// Constant, and it names no cause. Never interpolate anything here.
  @override
  String toString() => 'Failure';
}

/// The single instance. There is nothing to distinguish between.
const failure = Failure();
