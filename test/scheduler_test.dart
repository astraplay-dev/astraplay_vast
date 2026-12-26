import 'package:astraplay_vast/astraplay_vast.dart';
import 'package:test/test.dart';

Duration s(int seconds) => Duration(seconds: seconds);

AdBreak brk(
  String id,
  AdBreakOffset offset, {
  int? every,
  List<String> types = const ['linear'],
}) => AdBreak(
  id: id,
  offset: offset,
  breakTypes: types,
  source: const AdTagSource('https://ads.example.com/a'),
  repeatAfter: every == null ? null : s(every),
);

AdBreak at(String id, int seconds, {int? every}) =>
    brk(id, AdBreakTime(s(seconds)), every: every);

AdBreak percent(String id, double value, {int? every}) =>
    brk(id, AdBreakPercentage(value), every: every);

List<String?> ids(List<AdBreak> breaks) => [for (final b in breaks) b.id];

/// Plays forward one second at a time and lists what became due and when.
List<(int, String?)> play(AdBreakScheduler scheduler, int from, int to) => [
  for (var t = from; t <= to; t++)
    for (final b in scheduler.onPosition(s(t))) (t, b.id),
];

void main() {
  group('pre-rolls and post-rolls', () {
    AdBreakScheduler build() => AdBreakScheduler([
      brk('end', const AdBreakEnd()),
      brk('start', const AdBreakStart()),
      at('zero', 0),
      percent('0%', 0),
      at('mid', 10),
      percent('100%', 100),
    ]);

    test('start, 0:00:00 and 0% are pre-rolls, given once', () {
      final scheduler = build();
      expect(ids(scheduler.preRolls()), ['start', 'zero', '0%']);
      expect(scheduler.preRolls(), isEmpty);
    });

    test('end and 100% are post-rolls, given once', () {
      final scheduler = build();
      expect(ids(scheduler.onContentEnded()), ['end', '100%']);
      expect(scheduler.onContentEnded(), isEmpty);
    });

    test('a position never gives a pre-roll or a post-roll', () {
      final scheduler = build()..contentDuration = s(20);
      expect(play(scheduler, 0, 20), [(10, 'mid')]);
    });
  });

  group('normal playback', () {
    test('gives each break once, when the playhead reaches it', () {
      final scheduler = AdBreakScheduler([at('b', 7), at('a', 3)]);
      expect(play(scheduler, 0, 12), [(3, 'a'), (7, 'b')]);
      expect(play(scheduler, 0, 12), isEmpty);
    });

    test('breaks passed between two reports come in time order', () {
      final scheduler = AdBreakScheduler([at('b', 7), at('a', 3)]);
      scheduler.onPosition(s(0));
      expect(ids(scheduler.onPosition(s(8))), ['a', 'b']);
    });

    test('breaks at the same offset are all given, in document order', () {
      final scheduler = AdBreakScheduler([at('one', 5), at('two', 5)]);
      expect(play(scheduler, 0, 6), [(5, 'one'), (5, 'two')]);
    });

    test('the given list is copied', () {
      final breaks = [at('a', 3)];
      final scheduler = AdBreakScheduler(breaks);
      breaks.clear();
      expect(ids(scheduler.onPosition(s(3))), ['a']);
    });
  });

  group('seeking', () {
    List<AdBreak> three() => [at('a', 10), at('b', 20), at('c', 30)];

    test('playLast is the default: only the last break passed', () {
      final scheduler = AdBreakScheduler(three());
      expect(scheduler.seekPolicy, SeekPolicy.playLast);
      scheduler.onPosition(s(0));
      expect(ids(scheduler.onSeek(s(0), s(25))), ['b']);
      expect(play(scheduler, 25, 40), [(30, 'c')]);
      scheduler.onSeek(s(40), s(0));
      expect(play(scheduler, 0, 40), isEmpty);
    });

    test('playAll gives every break passed', () {
      final scheduler = AdBreakScheduler(
        three(),
        seekPolicy: SeekPolicy.playAll,
      );
      scheduler.onPosition(s(0));
      expect(ids(scheduler.onSeek(s(0), s(30))), ['a', 'b', 'c']);
      expect(scheduler.onPosition(s(30)), isEmpty);
    });

    test('playLast gives all breaks that share the last offset', () {
      final scheduler = AdBreakScheduler([at('a', 5), at('b', 9), at('c', 9)]);
      expect(ids(scheduler.onSeek(s(0), s(20))), ['b', 'c']);
    });

    test('seeking back gives nothing and does not replay', () {
      final scheduler = AdBreakScheduler(three());
      play(scheduler, 0, 15);
      expect(scheduler.onSeek(s(15), s(5)), isEmpty);
      expect(play(scheduler, 5, 20), [(20, 'b')]);
    });

    test('seeking back keeps the breaks not yet reached', () {
      final scheduler = AdBreakScheduler(three());
      play(scheduler, 0, 5);
      expect(scheduler.onSeek(s(5), s(0)), isEmpty);
      expect(play(scheduler, 0, 10), [(10, 'a')]);
    });

    test('a break between the last report and the seek is not lost', () {
      final scheduler = AdBreakScheduler(three());
      scheduler.onPosition(s(9));
      expect(ids(scheduler.onSeek(s(11), s(15))), ['a']);
    });

    test('a seek onto a break gives it', () {
      final scheduler = AdBreakScheduler(three());
      expect(ids(scheduler.onSeek(s(0), s(10))), ['a']);
      expect(scheduler.onPosition(s(10)), isEmpty);
    });
  });

  group('resuming in the middle', () {
    List<AdBreak> list() => [
      brk('pre', const AdBreakStart()),
      at('a', 10),
      at('b', 20),
      at('c', 30),
    ];

    test('the first report is treated as a seek from the start', () {
      final scheduler = AdBreakScheduler(list());
      expect(ids(scheduler.preRolls()), ['pre']);
      expect(ids(scheduler.onPosition(s(25))), ['b']);
      expect(play(scheduler, 26, 30), [(30, 'c')]);
    });

    test('with playAll it gives all the breaks before', () {
      final scheduler = AdBreakScheduler(
        list(),
        seekPolicy: SeekPolicy.playAll,
      );
      expect(ids(scheduler.onPosition(s(25))), ['a', 'b']);
    });

    test('dropping the result of a seek skips them all', () {
      final scheduler = AdBreakScheduler(list());
      scheduler.onSeek(Duration.zero, s(25));
      expect(play(scheduler, 25, 30), [(30, 'c')]);
    });
  });

  group('percentage breaks', () {
    test('use the duration given at the start', () {
      final scheduler = AdBreakScheduler([
        percent('half', 50),
      ], contentDuration: s(40));
      expect(scheduler.contentDuration, s(40));
      expect(play(scheduler, 0, 40), [(20, 'half')]);
    });

    test('wait until the duration is known', () {
      final scheduler = AdBreakScheduler([percent('half', 50)]);
      expect(play(scheduler, 0, 10), isEmpty);
      scheduler.contentDuration = s(40);
      expect(play(scheduler, 11, 40), [(20, 'half')]);
    });

    test('a zero duration is not a known duration', () {
      final scheduler = AdBreakScheduler([
        percent('half', 50),
      ], contentDuration: Duration.zero);
      expect(scheduler.contentDuration, isNull);
      expect(play(scheduler, 0, 10), isEmpty);
    });

    test('one already passed is given at the next report', () {
      final scheduler = AdBreakScheduler([percent('quarter', 25)]);
      play(scheduler, 0, 15);
      scheduler.contentDuration = s(40);
      expect(ids(scheduler.onPosition(s(16))), ['quarter']);
      expect(scheduler.onPosition(s(17)), isEmpty);
    });

    test('playLast gives only the last of several already passed', () {
      final scheduler = AdBreakScheduler([percent('a', 10), percent('b', 20)]);
      play(scheduler, 0, 30);
      scheduler.contentDuration = s(100);
      expect(ids(scheduler.onPosition(s(31))), ['b']);
      expect(play(scheduler, 0, 100), isEmpty);
    });

    test('playLast drops one that is before a break already given', () {
      final scheduler = AdBreakScheduler([
        percent('early', 10),
        at('late', 20),
      ]);
      expect(ids(scheduler.onPosition(s(50))), ['late']);
      scheduler.contentDuration = s(100);
      expect(scheduler.onPosition(s(51)), isEmpty);
      scheduler.onSeek(s(51), s(0));
      expect(play(scheduler, 0, 100), isEmpty);
    });

    test('playAll gives it even after a later break', () {
      final scheduler = AdBreakScheduler([
        percent('early', 10),
        at('late', 20),
      ], seekPolicy: SeekPolicy.playAll);
      expect(ids(scheduler.onPosition(s(50))), ['late']);
      scheduler.contentDuration = s(100);
      expect(ids(scheduler.onPosition(s(51))), ['early']);
    });

    test('a changed duration does not replay a break', () {
      final scheduler = AdBreakScheduler([
        percent('half', 50),
      ], contentDuration: s(20));
      expect(play(scheduler, 0, 10), [(10, 'half')]);
      scheduler.contentDuration = s(40);
      expect(play(scheduler, 11, 40), isEmpty);
    });
  });

  group('repeatAfter', () {
    test('repeats from the offset of the break', () {
      final scheduler = AdBreakScheduler([at('r', 10, every: 20)]);
      expect(play(scheduler, 0, 70), [
        (10, 'r'),
        (30, 'r'),
        (50, 'r'),
        (70, 'r'),
      ]);
    });

    test('stops before the end of the content', () {
      final scheduler = AdBreakScheduler([
        at('r', 10, every: 10),
      ], contentDuration: s(30));
      expect(play(scheduler, 0, 30), [(10, 'r'), (20, 'r')]);
      expect(scheduler.onContentEnded(), isEmpty);
    });

    test('a pre-roll repeats during the content', () {
      final scheduler = AdBreakScheduler([
        brk('r', const AdBreakStart(), every: 10),
      ]);
      expect(ids(scheduler.preRolls()), ['r']);
      expect(play(scheduler, 0, 20), [(10, 'r'), (20, 'r')]);
    });

    test('a percentage break repeats once the duration is known', () {
      final scheduler = AdBreakScheduler([
        percent('r', 25, every: 10),
      ], contentDuration: s(40));
      expect(play(scheduler, 0, 40), [(10, 'r'), (20, 'r'), (30, 'r')]);
    });

    test('a post-roll does not repeat', () {
      final scheduler = AdBreakScheduler([
        brk('end', const AdBreakEnd(), every: 10),
      ]);
      expect(play(scheduler, 0, 30), isEmpty);
      expect(ids(scheduler.onContentEnded()), ['end']);
    });

    test('playLast gives the last repeat or break passed, and only once', () {
      final scheduler = AdBreakScheduler([at('r', 10, every: 10), at('a', 25)]);
      expect(ids(scheduler.onSeek(s(0), s(45))), ['r']);
      expect(play(scheduler, 45, 50), [(50, 'r')]);
      scheduler.onSeek(s(50), s(0));
      expect(play(scheduler, 0, 50), isEmpty);
    });

    test('playAll gives a repeating break once per call', () {
      final scheduler = AdBreakScheduler([
        at('r', 10, every: 10),
        at('a', 25),
      ], seekPolicy: SeekPolicy.playAll);
      // Ordered by the last time each one was passed.
      expect(ids(scheduler.onSeek(s(0), s(45))), ['a', 'r']);
      expect(scheduler.onPosition(s(45)), isEmpty);
    });

    test('a repeat and a break at the same time are both given', () {
      final scheduler = AdBreakScheduler([at('r', 10, every: 10), at('a', 20)]);
      expect(ids(scheduler.onSeek(s(0), s(29))), ['r', 'a']);
    });

    test('under a second is ignored', () {
      AdBreakScheduler repeating(int milliseconds) => AdBreakScheduler([
        AdBreak(
          id: 'r',
          offset: AdBreakTime(s(10)),
          source: const AdTagSource('https://ads.example.com/a'),
          repeatAfter: Duration(milliseconds: milliseconds),
        ),
      ]);
      expect(play(repeating(999), 0, 15), [(10, 'r')]);
      expect(play(repeating(1000), 0, 12), [(10, 'r'), (11, 'r'), (12, 'r')]);
    });

    test('a very short repeat over a long seek is quick', () {
      final scheduler = AdBreakScheduler([
        AdBreak(
          offset: const AdBreakStart(),
          breakTypes: ['linear'],
          source: const AdTagSource('https://ads.example.com/a'),
          repeatAfter: s(1),
        ),
      ]);
      expect(scheduler.onSeek(s(0), const Duration(hours: 9999)), hasLength(1));
    });
  });

  group('a duration that arrives after a jump', () {
    // With a duration of 60: at 15 and at 30.
    List<AdBreak> quarters() => [percent('25', 25), percent('50', 50)];

    AdBreakScheduler all(List<AdBreak> breaks) =>
        AdBreakScheduler(breaks, seekPolicy: SeekPolicy.playAll);

    test('gives nothing that a host skip went over', () {
      final scheduler = AdBreakScheduler(quarters());
      scheduler.onSeek(Duration.zero, s(40));
      scheduler.contentDuration = s(60);
      expect(scheduler.onPosition(s(40)), isEmpty);
      scheduler.onSeek(s(40), s(0));
      expect(play(scheduler, 0, 60), isEmpty);
    });

    test('gives no second mid-roll after a resume that gave one', () {
      final scheduler = AdBreakScheduler([at('t10', 10), ...quarters()]);
      expect(ids(scheduler.onPosition(s(40))), ['t10']);
      scheduler.contentDuration = s(60);
      expect(scheduler.onPosition(s(40)), isEmpty);
    });

    test('gives the last one if the resume had given nothing yet', () {
      final scheduler = AdBreakScheduler(quarters());
      expect(scheduler.onPosition(s(40)), isEmpty);
      scheduler.contentDuration = s(60);
      expect(ids(scheduler.onPosition(s(40))), ['50']);
      expect(scheduler.onPosition(s(41)), isEmpty);
    });

    test('with playAll gives them after a skip', () {
      final scheduler = all(quarters());
      scheduler.onSeek(Duration.zero, s(40));
      scheduler.contentDuration = s(60);
      expect(ids(scheduler.onPosition(s(40))), ['25', '50']);
    });

    test('with playAll gives them after a resume', () {
      final scheduler = all([at('t10', 10), ...quarters()]);
      expect(ids(scheduler.onPosition(s(40))), ['t10']);
      scheduler.contentDuration = s(60);
      expect(ids(scheduler.onPosition(s(40))), ['25', '50']);
    });

    test('still gives one played through before the jump', () {
      final scheduler = AdBreakScheduler(quarters());
      play(scheduler, 0, 20);
      expect(scheduler.onSeek(s(20), s(40)), isEmpty);
      scheduler.contentDuration = s(60);
      expect(ids(scheduler.onPosition(s(40))), ['25']);
      expect(play(scheduler, 41, 60), isEmpty);
    });

    test('still gives one played through after the jump', () {
      final scheduler = AdBreakScheduler(quarters());
      scheduler.onPosition(s(0));
      scheduler.onSeek(s(0), s(20));
      play(scheduler, 20, 40);
      scheduler.contentDuration = s(60);
      expect(ids(scheduler.onPosition(s(41))), ['50']);
      scheduler.onSeek(s(41), s(0));
      expect(play(scheduler, 0, 60), isEmpty);
    });

    test('still gives one played through before a later time break', () {
      final scheduler = AdBreakScheduler([percent('10', 10), at('t', 20)]);
      expect(play(scheduler, 0, 25), [(20, 't')]);
      scheduler.contentDuration = s(60);
      expect(ids(scheduler.onPosition(s(26))), ['10']);
    });

    test('keeps the breaks ahead of the jump', () {
      final scheduler = AdBreakScheduler([...quarters(), percent('75', 75)]);
      scheduler.onSeek(Duration.zero, s(40));
      scheduler.contentDuration = s(60);
      expect(play(scheduler, 40, 60), [(45, '75')]);
    });

    test('skips the repeats inside the jump only', () {
      final scheduler = AdBreakScheduler([percent('r', 25, every: 20)]);
      scheduler.onSeek(Duration.zero, s(40));
      scheduler.contentDuration = s(60);
      expect(play(scheduler, 40, 60), [(55, 'r')]);
    });
  });

  group('a repeating percentage break and a late duration', () {
    AdBreak repeating() => percent('r', 25, every: 20);

    test('keeps the occurrence that playback played through', () {
      final scheduler = AdBreakScheduler([repeating()]);
      play(scheduler, 0, 20);
      scheduler.onSeek(s(20), s(40));
      scheduler.contentDuration = s(60);
      expect(play(scheduler, 40, 60), [(40, 'r'), (55, 'r')]);
    });

    test('orders it by the occurrence that was played through', () {
      final scheduler = AdBreakScheduler([repeating(), percent('30', 30)]);
      play(scheduler, 0, 20);
      scheduler.onSeek(s(20), s(40));
      scheduler.contentDuration = s(60);
      expect(ids(scheduler.onPosition(s(40))), ['30']);
    });

    test('drops it when every occurrence was inside a jump', () {
      final scheduler = AdBreakScheduler([repeating()]);
      scheduler.onSeek(Duration.zero, s(20));
      scheduler.onSeek(s(20), s(40));
      scheduler.contentDuration = s(60);
      expect(scheduler.onPosition(s(40)), isEmpty);
    });
  });

  group('a duration change during playback', () {
    test('does not drop a time break', () {
      final scheduler = AdBreakScheduler([
        at('a', 5),
        at('b', 6),
      ], contentDuration: s(60));
      play(scheduler, 0, 4);
      scheduler.contentDuration = s(61);
      expect(ids(scheduler.onPosition(s(7))), ['a', 'b']);
    });

    test('does not drop one when the duration first arrives', () {
      final scheduler = AdBreakScheduler([at('a', 5), at('b', 6)]);
      play(scheduler, 0, 4);
      scheduler.contentDuration = s(60);
      expect(ids(scheduler.onPosition(s(7))), ['a', 'b']);
    });

    test('does not drop one next to a late percentage break', () {
      final scheduler = AdBreakScheduler([
        percent('p', 5),
        at('a', 5),
        at('b', 6),
      ]);
      play(scheduler, 0, 4);
      scheduler.contentDuration = s(60);
      expect(ids(scheduler.onPosition(s(7))), ['p', 'a', 'b']);
    });
  });

  group('break types', () {
    test('a break without a break type counts as linear', () {
      final scheduler = AdBreakScheduler([
        brk('pre', const AdBreakStart(), types: []),
        brk('mid', AdBreakTime(s(5)), types: []),
      ]);
      expect(scheduler.unscheduled, isEmpty);
      expect(ids(scheduler.preRolls()), ['pre']);
      expect(ids(scheduler.onPosition(s(5))), ['mid']);
    });

    test('only linear breaks are scheduled', () {
      final scheduler = AdBreakScheduler([
        brk('pre', const AdBreakStart(), types: ['display']),
        brk('a', AdBreakTime(s(5)), types: ['nonlinear', 'linear']),
        brk('display', AdBreakTime(s(10)), types: ['display']),
        brk('post', const AdBreakEnd(), types: ['nonlinear']),
      ]);
      expect(ids(scheduler.unscheduled), ['pre', 'display', 'post']);
      expect(scheduler.preRolls(), isEmpty);
      expect(ids(scheduler.onSeek(s(0), s(20))), ['a']);
      expect(scheduler.onContentEnded(), isEmpty);
    });
  });

  test('position breaks are unscheduled and never due', () {
    final scheduler = AdBreakScheduler([
      brk('second', const AdBreakPosition(2), every: 5),
      at('a', 5),
    ], contentDuration: s(20));
    expect(ids(scheduler.unscheduled), ['second']);
    expect(scheduler.preRolls(), isEmpty);
    expect(play(scheduler, 0, 20), [(5, 'a')]);
    expect(scheduler.onContentEnded(), isEmpty);
    expect(() => scheduler.unscheduled.clear(), throwsUnsupportedError);
  });
}
