/// The constant-delay envelope, in one place because two operations need it.
library;

/// Runs an operation and does not return before [budget] has elapsed.
class ConstantDelay {
  const ConstantDelay({
    required this.budget,
    Future<void> Function(Duration)? sleep,
  }) : _sleep = sleep ?? _realSleep;

  /// `OPEN_TIME_BUDGET` ≈ 4.9 s.
  static const Duration openTimeBudget = Duration(milliseconds: 4900);

  final Duration budget;
  final Future<void> Function(Duration) _sleep;

  static Future<void> _realSleep(Duration d) => Future<void>.delayed(d);

  /// Runs [body], swallows whatever it throws, and pays out the remainder.
  Future<T?> run<T>(Future<T?> Function() body) async {
    final started = Stopwatch()..start();
    T? result;
    try {
      result = await body();
    } catch (_) {
      result = null;
    }
    started.stop();
    final remaining = budget - started.elapsed;
    if (remaining > Duration.zero) await _sleep(remaining);
    return result;
  }
}
