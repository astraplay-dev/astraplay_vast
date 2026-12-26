/// A position inside an ad: a fixed time, or a share of the total duration.
sealed class VastOffset {
  const VastOffset();

  /// The position as a time, for something [total] long.
  Duration resolve(Duration total);
}

/// An offset given as `HH:MM:SS` or `HH:MM:SS.mmm`.
final class VastTimeOffset extends VastOffset {
  /// Creates a time offset.
  const VastTimeOffset(this.time);

  /// The time from the start.
  final Duration time;

  @override
  Duration resolve(Duration total) => time;
}

/// An offset given as `n%`.
final class VastPercentOffset extends VastOffset {
  /// Creates a percentage offset.
  const VastPercentOffset(this.percent);

  /// The share of the total duration, from 0 to 100.
  final double percent;

  @override
  Duration resolve(Duration total) =>
      Duration(microseconds: (total.inMicroseconds * percent / 100).round());
}

// Four digits of hours at most, so that a Duration cannot overflow.
final _time = RegExp(r'^(\d{1,4}):([0-5]?\d):([0-5]?\d)(?:\.(\d{1,3}))?$');
final _percent = RegExp(r'^(\d+(?:\.\d+)?)%$');

/// Reads `HH:MM:SS(.mmm)`, or returns `null`.
Duration? parseVastTime(String? text) {
  final match = _time.firstMatch(text?.trim() ?? '');
  if (match == null) return null;
  return Duration(
    hours: int.parse(match[1]!),
    minutes: int.parse(match[2]!),
    seconds: int.parse(match[3]!),
    milliseconds: int.parse((match[4] ?? '').padRight(3, '0')),
  );
}

/// Reads a time or percentage offset, or returns `null`.
VastOffset? parseVastOffset(String? text) {
  final match = _percent.firstMatch(text?.trim() ?? '');
  if (match != null) {
    final percent = double.parse(match[1]!);
    return percent <= 100 ? VastPercentOffset(percent) : null;
  }
  final time = parseVastTime(text);
  return time == null ? null : VastTimeOffset(time);
}
