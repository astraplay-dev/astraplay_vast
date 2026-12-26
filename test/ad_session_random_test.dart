import 'dart:async';
import 'dart:math';

import 'package:astraplay_vast/astraplay_vast.dart';
import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'fake_ad_player.dart' show ad, adBreak, s, tagBreak;

// Random orders of what the player, the ad server, the viewer and the app do.
//
// The oracle knows only what a host and an app can see: the calls, the beacons,
// the states and the futures. It checks rules that hold for every order. It does
// not know which ad should play next, which beacons are missing, whether an
// error code is right, or the exact time of a limit: ad_session_test.dart has
// those. A broken rule is written down and not thrown, because the session
// catches on purpose what its callbacks throw. Time passes only in steps, so
// orders inside one microtask are covered only as far as random answers make
// them. The seeds are fixed: the test finds the same orders each time, not new
// ones.

const _sessions = 3000;

/// The defaults of `AdLimits`.
const _hostLimit = Duration(seconds: 5);
const _waitForAd = Duration(seconds: 20);
const _overrun = 30;

void main() {
  test('random orders keep the rules', () {
    final seen = <String, int>{};
    // For each broken rule, the seeds that broke it and what the first one did.
    final broken = <String, (Set<int>, String)>{};
    for (var seed = 0; seed < _sessions; seed++) {
      fakeAsync((async) {
        final world = _World(async, Random(seed), seen);
        // The session has its own resolver, wired as in an app.
        http.runWithClient(world.run, () => MockClient(world.serve));
        for (final (what, history) in world.violations) {
          broken.putIfAbsent(what, () => ({}, history)).$1.add(seed);
        }
      });
    }
    if (broken.isNotEmpty) {
      fail(
        [
          for (final MapEntry(key: what, value: (seeds, _)) in broken.entries)
            '$what: ${seeds.length} seeds, first ${seeds.first}',
          broken.values.first.$2,
        ].join('\n'),
      );
    }
    // The test is worth something only if all of this really happens.
    for (final what in [
      'complete',
      'skip',
      'error301',
      'error402',
      'error405',
      'pause beacon',
      'resume beacon',
      'pauseContent',
      'resumeContent',
      'late ad',
      'abandon',
      'replay',
      'back after the end',
      'dispose during an ad',
      'dispose before an ad',
      'timeout',
      'a long ad',
      'an error URL of a wrapper',
    ]) {
      expect(seen[what] ?? 0, greaterThan(20), reason: '$what in $seen');
    }
  });
}

final class _World extends AdPlayerHost {
  _World(this.async, this.random, this.seen);

  final FakeAsync async;
  final Random random;
  final Map<String, int> seen;

  /// Each broken rule, and what had happened until then.
  final violations = <(String, String)>[];
  final history = <String>[];
  final ads = <_Ad>[];
  late final AdSession session;

  /// How many calls of [loadAd] have no answer yet. Each may hold a decoder.
  int openLoads = 0;

  bool contentStopped = false;

  /// Whether the session knows that the content has ended.
  bool ended = false;
  bool disposed = false;

  /// The ads with a length in the VAST response.
  final declared = <String>{};

  /// How each ad and wrapper ended, by its name.
  final endings = <String, String>{};

  /// The names that are paused, as far as the beacons say.
  final paused = <String>{};

  /// The ads that have sent their impression.
  final begun = <String>{};

  /// Every name that was used, and those that an abandonBreak has ended.
  final used = <String>{};
  final abandoned = <String>{};

  /// Whether a break waits for an ad to begin, and since when that must be in
  /// time. The time is `null` while the viewer has paused.
  bool isWaiting = false;
  Duration? waitingSince;
  bool viewerPaused = false;

  void wait() {
    isWaiting = true;
    waitingSince = viewerPaused ? null : async.elapsed;
  }

  void stopWaiting() {
    final since = waitingSince;
    if (isWaiting && since != null) {
      // An ad that hangs in dispose can add the limit of the host.
      final longest = _waitForAd + _hostLimit;
      rule(async.elapsed - since <= longest, 'too long without an ad');
    }
    isWaiting = false;
    waitingSince = null;
  }

  bool chance(double share) => random.nextDouble() < share;

  void note(String what) {
    history.add(what);
    seen[what] = (seen[what] ?? 0) + 1;
  }

  void rule(bool holds, String what) {
    if (!holds) violations.add((what, [...history, '-> $what'].join('\n')));
  }

  /// An answer now, later, never, or an error.
  Future<void> reply() {
    final kind = random.nextInt(20);
    if (kind < 12) return Future.value();
    if (kind < 16) return Future.delayed(s(random.nextInt(20)));
    if (kind < 18) return Completer<void>().future;
    if (kind < 19) return Future.delayed(s(3), () => throw StateError('late'));
    throw StateError('now');
  }

  /// The ad server: wrappers around nothing.
  Future<http.Response> serve(http.Request request) async {
    final [name, ...depth] = request.url.pathSegments;
    used.add(name);
    // Often slow enough to pass the limit of the session with all wrappers, but
    // not the one of a request.
    if (chance(0.5)) await Future<void>.delayed(s(4));
    await reply();
    if (depth.length == 3) return http.Response('<VAST version="4.2"/>', 200);
    return http.Response(
      '<VAST version="4.2"><Ad><Wrapper>'
      '<VASTAdTagURI>${request.url}/x</VASTAdTagURI>'
      '<Error>https://t.example.com/$name/error[ERRORCODE]</Error>'
      '</Wrapper></Ad></VAST>',
      200,
    );
  }

  @override
  Future<void> pauseContent() {
    note('pauseContent');
    rule(!disposed, 'a call after dispose');
    rule(!contentStopped, 'paused twice');
    rule(!isOver, 'a break after the end');
    contentStopped = true;
    return reply();
  }

  @override
  Future<void> resumeContent() {
    note('resumeContent');
    rule(!disposed, 'a call after dispose');
    rule(contentStopped, 'resumed without a pause');
    rule(!ended, 'resumed after the end');
    rule(ads.every((ad) => ad.isGone), 'resumed over an ad');
    rule(openLoads <= 1, 'resumed over several loads');
    contentStopped = false;
    return reply();
  }

  @override
  Future<AdPlayback> loadAd(Uri url, VastMediaFile file) async {
    final name = url.pathSegments.last;
    history.add('load $name');
    used.add(name);
    rule(!disposed, 'a call after dispose');
    rule(contentStopped, 'an ad over the content');
    rule(ads.every((ad) => ad.isGone), 'loaded over an ad');
    rule(openLoads == 0, 'loaded over another load');
    openLoads++;
    try {
      await reply();
    } finally {
      openLoads--;
    }
    final ad = _Ad(this, name);
    ads.add(ad);
    if (chance(0.05)) ad.reportError('early');
    return ad;
  }

  void onBeacon(Uri url) {
    final [name, event] = url.pathSegments;
    history.add('$name/$event');
    used.add(name);
    rule(!disposed, 'a beacon after dispose');
    rule(!abandoned.contains(name), 'a beacon after abandonBreak');
    if (event == 'breakStart') wait();
    if (event == 'breakEnd' || event == 'impression') stopWaiting();
    if (event == 'impression') begun.add(name);
    if (name.startsWith('break')) {
      // The break is told last what went wrong with its wrappers.
      if (event.startsWith('error')) {
        endings[name.replaceFirst('break', 'wrap')] = 'the error of its break';
      }
      return;
    }
    rule(!endings.containsKey(name), 'a beacon after the end');
    if (event == 'pause') {
      note('pause beacon');
      rule(paused.add(name), 'two pause beacons');
    }
    if (event == 'resume') {
      note('resume beacon');
      rule(paused.remove(name), 'two resume beacons');
    }
    if (event == 'complete' || event == 'skip' || event.startsWith('error')) {
      endings[name] = event;
      if (begun.contains(name)) wait();
      seen[event] = (seen[event] ?? 0) + 1;
    }
    if (name.startsWith('wrap')) note('an error URL of a wrapper');
  }

  void run() {
    var number = 0;
    VastAd next({int? sequence}) {
      final name = 'ad${number++}';
      final isDeclared = chance(0.9);
      if (isDeclared) declared.add(name);
      return ad(
        name,
        sequence: sequence,
        seconds: isDeclared ? 8 : null,
        skipAfter: chance(0.5) ? random.nextInt(4) : null,
        type: chance(0.1) ? 'video/webm' : 'video/mp4',
      );
    }

    final breaks = [
      for (var i = 0; i < 1 + random.nextInt(5); i++)
        if (chance(0.15))
          tagBreak('wrap$i', at: random.nextInt(6) * 10, name: 'break$i')
        else
          adBreak(
            [
              for (var n = 1; n <= 1 + random.nextInt(3); n++)
                next(sequence: n),
            ],
            at: chance(0.15) ? 'end' : random.nextInt(6) * 10,
            name: 'break$i',
          ),
    ];
    session = AdSession(
      host: this,
      breaks: breaks,
      seekPolicy: SeekPolicy.values[random.nextInt(2)],
      ping: onBeacon,
      onError: (error, _) {
        rule(!disposed, 'an error after dispose');
        if (error is TimeoutException) note('timeout');
      },
    );
    session.states.listen((_) => rule(!disposed, 'a state after dispose'));

    final waiting = <String>[];
    Future<void> follow(String name, Future<bool> future) async {
      waiting.add(name);
      final end = name == 'ended' ? ++ends : 0;
      final result = await future;
      waiting.remove(name);
      if (name != 'ended') return;
      if (result) rule(ended, 'true after the content went on');
      // An answer to an earlier end says nothing about this one.
      if (end == ends) onEnded(result);
    }

    unawaited(follow('start', session.start()));
    for (var step = 0; step < 60; step++) {
      switch (random.nextInt(100)) {
        case < 55:
          final time = 1 + random.nextInt(3);
          playContent(time);
          for (final ad in ads) {
            ad.tick(time);
          }
          async.elapse(s(time));
        case < 60:
          var to = random.nextInt(70);
          if (ended) {
            // After the end, the viewer can go back while the content is still
            // on the screen, or when all is over.
            if (contentStopped && !isOver || position == 0) break;
            to = random.nextInt(position);
            note('back after the end');
            // After a post-roll, the app starts the content itself.
            contentStopped = ended = isOver = false;
          }
          history.add('seek to $to');
          session.contentSeek(s(position), s(to));
          if (!contentStopped) position = to;
        case < 68:
          session.skip();
        case < 74:
          history.add('viewer pauses');
          viewerPaused = true;
          waitingSince = null;
          session.pause();
        case < 80:
          history.add('viewer resumes');
          goOn();
        case < 82:
          session.click();
        case < 84:
          note('abandon');
          isWaiting = false;
          session.abandonBreak();
          abandoned.addAll(used);
          // The app starts the content again itself.
          contentStopped = ended = isOver = false;
        case < 86:
          if (ended) break;
          history.add('content ended');
          // An answer of `false` at once says that the call was ignored.
          ended = true;
          unawaited(follow('ended', session.contentEnded()));
          async.flushMicrotasks();
        case < 87:
          note(
            ads.any((ad) => !ad.isGone)
                ? 'dispose during an ad'
                : 'dispose before an ad',
          );
          disposed = true;
          session.dispose();
        case < 92:
          async.elapse(s(random.nextInt(12)));
        default:
          async.flushMicrotasks();
      }
    }

    // Whatever happened, time is enough to get out of every break, once the
    // viewer has asked one time to go on.
    history.add('the end');
    goOn();
    async.elapse(s(1200));
    rule(session.state is NoAd, 'not idle');
    rule(waiting.isEmpty, 'a future that never completes');
    rule(ads.every((ad) => ad.disposals == 1), 'an ad not disposed once');
    rule(!contentStopped || disposed || ended, 'the content was not resumed');
  }

  void goOn() {
    viewerPaused = false;
    if (isWaiting) waitingSince ??= async.elapsed;
    session.resume();
  }

  int position = 0;

  /// How many times the content has ended.
  int ends = 0;

  /// Whether the content and its post-rolls are over.
  bool isOver = false;

  void onEnded(bool result) {
    if (result) {
      isOver = true;
    } else {
      ended = false;
    }
  }

  /// Some [seconds] of the content go by, if it plays.
  void playContent(int seconds) {
    if (isOver) {
      // A player can still say where the end was, also when that is further.
      if (chance(0.3)) session.contentPosition(s(position + 0.9));
      if (!chance(0.2)) return;
      // The app plays the video again, from anywhere.
      note('replay');
      contentStopped = ended = isOver = false;
      position = random.nextInt(60);
    }
    if (!contentStopped && !ended) position += seconds;
    // A player that is made again can report anything.
    session.contentPosition(s(chance(0.05) ? 0 : position));
  }
}

final class _Ad extends AdPlayback {
  _Ad(this.world, this.name);

  final _World world;
  final String name;

  /// Whether its player says when it ends.
  late final bool saysEnd = world.chance(0.4);

  int disposals = 0;
  bool wasPlayed = false;
  bool isRunning = false;
  int seconds = 0;

  /// How many times [play] was called.
  int plays = 0;

  /// The second that was reported last.
  int reported = 0;

  bool _isReleased = false;
  Duration? _disposedAt;

  /// Whether it has freed its decoder, or the session has waited long enough.
  bool get isGone {
    final since = _disposedAt;
    return _isReleased ||
        since != null && world.async.elapsed - since >= _hostLimit;
  }

  @override
  Duration? get duration => seconds == 0 ? null : s(8);

  @override
  Future<void> play() async {
    world.history.add('play $name');
    world.rule(disposals == 0, 'played after dispose');
    world.rule(
      world.ads.every((ad) => ad == this || ad.isGone),
      'two ads at once',
    );
    wasPlayed = true;
    final before = reported;
    final play = ++plays;
    // Not running yet.
    if (world.chance(0.2)) reportPlaying(false);
    await world.reply();
    isRunning = true;
    // Some players say it, and some still say the opposite.
    final says = world.chance(0.7);
    unawaited(
      Future.delayed(s(0.1), () {
        // Only about the last command. And once the ad has got further, "not
        // playing" would be a real pause, which can last for ever.
        if (play != plays) return;
        if (says || reported == before) reportPlaying(says);
      }),
    );
  }

  @override
  Future<void> pause() async {
    world.history.add('pause $name');
    world.rule(disposals == 0, 'paused after dispose');
    await world.reply();
    isRunning = false;
  }

  @override
  Future<void> dispose() async {
    world.history.add('dispose $name');
    disposals++;
    _disposedAt ??= world.async.elapsed;
    if (!wasPlayed) world.note('late ad');
    isRunning = false;
    try {
      await world.reply();
    } finally {
      _isReleased = true;
    }
  }

  /// Some [time] goes by, in seconds. A disposed ad reports too: the session must not care.
  void tick(int time) {
    if (isRunning && disposals == 0) {
      seconds += time;
      // Its player may lag behind by what it did not report, and by the step.
      final isDeclared = world.declared.contains(name);
      world.rule(
        !isDeclared || seconds <= 8 + _overrun + 15,
        'an ad that plays for ever',
      );
      if (seconds > 8 + _overrun - 15) {
        world.seen['a long ad'] = (world.seen['a long ad'] ?? 0) + 1;
      }
    }
    switch (world.random.nextInt(40)) {
      case 0:
        reportError('broken');
      case 1:
        if (saysEnd) reportEnded();
      case 2:
        reportPlaying(world.random.nextBool());
      default:
        reportPosition(s(reported = seconds));
        if (seconds >= 8 && saysEnd) reportEnded();
    }
  }
}
