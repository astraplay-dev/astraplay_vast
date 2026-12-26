import '../vast/offset.dart';
import 'model.dart';

/// What happens to the breaks a jump forward goes over.
enum SeekPolicy {
  /// Give only the last break passed. The others count as played.
  playLast,

  /// Give every break passed.
  playAll,
}

/// Says which ad breaks are due. It holds state but has no timers: the player
/// tells it what happens.
///
/// 1. Call [preRolls] before the content.
/// 2. Call [onPosition] as the content plays, and [onSeek] for each seek.
/// 3. Call [onContentEnded] after the content.
///
/// Each method returns the breaks to play now, and never gives a break again.
/// The exception is `repeatAfter`: each repeat is given once. A `repeatAfter`
/// under 1 second is ignored, so the break plays once. To watch the
/// content again with its ads, create a new scheduler.
///
/// Only breaks whose `breakTypes` include `linear`, or are empty, are
/// scheduled. A break at `0:00:00` or `0%` is a pre-roll, and one at `100%` a
/// post-roll.
///
/// When playback resumes, set [contentDuration], call [preRolls] and then
/// `onSeek(Duration.zero, position)`: that gives the pre-roll and then the last
/// missed mid-roll. Without the duration, under [SeekPolicy.playLast]
/// percentage breaks before the position are skipped; [SeekPolicy.playAll]
/// gives them once the duration is known.
/// Call [onSeek] even if the player only reports the new position, because
/// players often report 0 first. To skip the missed mid-rolls, ignore what
/// [onSeek] returns. A first [onPosition] in the middle of the content is also
/// treated as a resume.
final class AdBreakScheduler {
  /// Creates a scheduler for [breaks]. The list is copied.
  AdBreakScheduler(
    List<AdBreak> breaks, {
    Duration? contentDuration,
    this.seekPolicy = SeekPolicy.playLast,
  }) : _breaks = List.unmodifiable(breaks.where(_isScheduled)),
       unscheduled = List.unmodifiable(breaks.where((b) => !_isScheduled(b))) {
    this.contentDuration = contentDuration;
  }

  final List<AdBreak> _breaks;

  /// The breaks that are never due: those whose `breakTypes` name only other
  /// types than `linear`, and the `#n` breaks, which need cue points that the
  /// player does not give.
  final List<AdBreak> unscheduled;

  /// What happens to the breaks a jump forward goes over.
  final SeekPolicy seekPolicy;

  /// How many times each break, by its index, has been passed.
  late final _passed = List.filled(_breaks.length, 0);

  /// The furthest position reported, or `null` before the first one.
  Duration? _reached;

  /// The jumps that are dealt with: what they went over, after `from` (`null`
  /// for the start) up to `to`. Under [SeekPolicy.playLast] a break found
  /// there later counts as played.
  final _jumps = <(Duration?, Duration)>[];

  bool _preRollsGiven = false;
  bool _postRollsGiven = false;
  Duration? _contentDuration;

  /// The length of the content, or `null` while it is not known.
  Duration? get contentDuration => _contentDuration;

  /// Set it as soon as the player knows it. Percentage breaks wait for it.
  /// Zero or less means not known.
  ///
  /// A percentage break that playback has already played through is given at
  /// the next report. With [SeekPolicy.playLast], one that a jump went over
  /// counts as played if that jump was a call of [onSeek], or a resume that
  /// gave a break; of several others already behind, only the last is given.
  set contentDuration(Duration? value) {
    _contentDuration = value != null && value > Duration.zero ? value : null;
    _dropJumped();
  }

  /// The breaks to play before the content, in document order.
  List<AdBreak> preRolls() {
    if (_preRollsGiven) return const [];
    _preRollsGiven = true;
    return List.unmodifiable(_breaks.where((b) => _isPreRoll(b.offset)));
  }

  /// The breaks that became due now that the content is at [playhead], in the
  /// order of their times, then in document order.
  List<AdBreak> onPosition(Duration playhead) =>
      _advance(playhead, jumped: _reached == null, sought: false);

  /// The breaks to play because of a seek. A seek back gives none. [seekPolicy]
  /// decides what a seek forward gives.
  ///
  /// Call it before you report the new position to [onPosition]. If the
  /// duration is not known yet, the percentage breaks before [to] are skipped
  /// under [SeekPolicy.playLast].
  List<AdBreak> onSeek(Duration from, Duration to) =>
      to <= from ? const [] : _advance(to, jumped: true, sought: true);

  /// The breaks to play after the content, in document order. Mid-rolls that
  /// playback never reached are not among them.
  List<AdBreak> onContentEnded() {
    if (_postRollsGiven) return const [];
    _postRollsGiven = true;
    return List.unmodifiable(_breaks.where((b) => _isPostRoll(b.offset)));
  }

  /// Marks everything up to [playhead] as passed, and returns what to play.
  /// [sought] is true for a call of [onSeek].
  List<AdBreak> _advance(
    Duration playhead, {
    required bool jumped,
    required bool sought,
  }) {
    final before = _reached;
    final isFurther = before == null || playhead > before;
    if (isFurther) _reached = playhead;

    final due = <(Duration, int)>[];
    for (final (index, adBreak) in _breaks.indexed) {
      final (count, time) = _occurrences(adBreak, playhead);
      if (count <= _passed[index]) continue;
      // A late repeat counts from the last time that was played through.
      due.add((_notJumped(index, count, time) ?? time, index));
      _passed[index] = count;
    }
    // The index keeps document order for breaks at the same time.
    due.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2 - b.$2);

    final playLast = seekPolicy == SeekPolicy.playLast;
    if (playLast && jumped && isFurther && (sought || due.isNotEmpty)) {
      _jumps.add((before, playhead));
    }
    // Behind before this report: a percentage break that has just got a time.
    bool isLate(Duration time) => before != null && time <= before;
    // Under playLast, a jump gives its last time only. Ordinary playback gives
    // all it goes over, and the last of those that were late.
    final lastDue = due.lastOrNull?.$1;
    final lastLate = due.where((d) => isLate(d.$1)).lastOrNull?.$1;
    return List.unmodifiable([
      for (final (time, index) in due)
        if (!playLast ||
            (jumped ? time == lastDue : !isLate(time) || time == lastLate))
          _breaks[index],
    ]);
  }

  /// Marks as played what turns out to be inside jumps already dealt with.
  void _dropJumped() {
    final reached = _reached;
    if (reached == null) return;
    for (final (index, adBreak) in _breaks.indexed) {
      final (count, time) = _occurrences(adBreak, reached);
      if (count <= _passed[index]) continue;
      if (_notJumped(index, count, time) == null) _passed[index] = count;
    }
  }

  /// The time of the last occurrence of the break at [index] that is not yet
  /// passed and that no jump went over, or `null` if there is none. [time] is
  /// that of occurrence number [count].
  Duration? _notJumped(int index, int count, Duration time) {
    final every = _repeatAfter(_breaks[index]);
    final first = time - every * (count - 1);
    var number = count;
    while (number > _passed[index]) {
      final at = first + every * (number - 1);
      final jump = _jumps.where((jump) {
        final (from, to) = jump;
        return (from == null || at > from) && at <= to;
      }).firstOrNull;
      if (jump == null) return at;
      // Goes on with the last occurrence before the jump.
      final from = jump.$1;
      if (from == null || from < first || every <= Duration.zero) return null;
      number = (from - first).inMicroseconds ~/ every.inMicroseconds + 1;
    }
    return null;
  }

  /// How many times [adBreak] has happened up to [playhead], and when it last
  /// did. A count of 0 means not yet, or not known yet.
  (int, Duration) _occurrences(AdBreak adBreak, Duration playhead) {
    const none = (0, Duration.zero);
    final duration = _contentDuration;
    final first = switch (adBreak.offset) {
      AdBreakStart() => Duration.zero,
      AdBreakTime(:final time) => time,
      AdBreakPercentage(:final percent) =>
        percent <= 0
            ? Duration.zero
            : percent >= 100 || duration == null
            ? null
            : VastPercentOffset(percent).resolve(duration),
      AdBreakEnd() || AdBreakPosition() => null,
    };
    if (first == null || playhead < first) return none;

    final every = _repeatAfter(adBreak);
    var until = playhead;
    // A repeat does not happen at or after the end.
    if (duration != null && until >= duration) {
      until = duration - const Duration(microseconds: 1);
    }
    var count = 1;
    if (every > Duration.zero && until > first) {
      count += (until - first).inMicroseconds ~/ every.inMicroseconds;
    }
    // The time of a pre-roll itself belongs to preRolls().
    if (count == 1 && _isPreRoll(adBreak.offset)) return none;
    return (count, first + every * (count - 1));
  }
}

/// The attribute `breakType` is required. A break without it is scheduled all
/// the same, so that it is not lost.
bool _isScheduled(AdBreak adBreak) =>
    adBreak.offset is! AdBreakPosition &&
    (adBreak.breakTypes.isEmpty || adBreak.breakTypes.contains('linear'));

/// The time between repeats, or zero for a break that does not repeat. A value
/// under a second would interrupt the content all the time, so it is ignored.
Duration _repeatAfter(AdBreak adBreak) {
  final every = adBreak.repeatAfter;
  return every == null || every < const Duration(seconds: 1)
      ? Duration.zero
      : every;
}

bool _isPreRoll(AdBreakOffset offset) => switch (offset) {
  AdBreakStart() => true,
  AdBreakTime(:final time) => time == Duration.zero,
  AdBreakPercentage(:final percent) => percent <= 0,
  _ => false,
};

bool _isPostRoll(AdBreakOffset offset) => switch (offset) {
  AdBreakEnd() => true,
  AdBreakPercentage(:final percent) => percent >= 100,
  _ => false,
};
