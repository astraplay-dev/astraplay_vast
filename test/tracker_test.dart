import 'dart:async';

import 'package:astraplay_vast/astraplay_vast.dart';
import 'package:astraplay_vast/src/http_get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'macros_test.dart' show FixedRandom;

Duration s(num seconds) => Duration(milliseconds: (seconds * 1000).round());

const events = [
  'creativeView',
  'start',
  'firstQuartile',
  'midpoint',
  'thirdQuartile',
  'complete',
  'skip',
  'pause',
  'resume',
  'mute',
  'unmute',
];

VastTracking track(String event, {String? name, VastOffset? offset}) =>
    VastTracking(
      event: event,
      url: 'https://t.example.com/${name ?? event}',
      offset: offset,
    );

VastTracking progress(String name, VastOffset offset) =>
    track('progress', name: name, offset: offset);

VastLinear linear({
  Duration? duration = const Duration(seconds: 20),
  VastOffset? skipOffset,
  List<VastTracking> extra = const [],
  List<VastMediaFile> mediaFiles = const [],
}) => VastLinear(
  duration: duration,
  skipOffset: skipOffset,
  mediaFiles: mediaFiles,
  trackingEvents: [for (final event in events) track(event), ...extra],
  clickTrackingUrls: ['https://t.example.com/click'],
);

ResolvedAd ad([List<VastLinear>? creatives]) => ResolvedAd(
  impressionUrls: ['https://t.example.com/impression'],
  errorUrls: ['https://t.example.com/error?c=[ERRORCODE]'],
  creatives: creatives ?? [linear()],
);

/// The beacons of one tracker, as the last part of each URL.
class Log {
  final urls = <Uri>[];

  Future<void> ping(Uri url) async => urls.add(url);

  List<String> get names => [for (final url in urls) url.pathSegments.last];

  AdTracker tracker([ResolvedAd? of, Duration? playerDuration]) =>
      AdTracker(of ?? ad(), ping: ping, playerDuration: playerDuration);
}

const begun = ['impression', 'creativeView', 'start'];
const quartiles = ['firstQuartile', 'midpoint', 'thirdQuartile'];
const full = [...begun, ...quartiles, 'complete'];

void main() {
  late Log log;
  setUp(() => log = Log());

  test('a normal ad, each beacon once and at its time', () {
    final tracker = log.tracker();
    final seen = <(int, String)>[];
    for (var t = 0; t <= 20; t++) {
      final before = log.urls.length;
      tracker.onPosition(s(t));
      seen.addAll([for (final n in log.names.skip(before)) (t, n)]);
    }
    tracker.onComplete();
    tracker.onComplete();
    expect(seen, [
      (1, 'impression'),
      (1, 'creativeView'),
      (1, 'start'),
      (5, 'firstQuartile'),
      (10, 'midpoint'),
      (15, 'thirdQuartile'),
    ]);
    expect(log.names, full);
  });

  test('a position of zero is not yet playback', () {
    final tracker = log.tracker();
    tracker.onPosition(Duration.zero);
    tracker.onPosition(s(-1));
    expect(log.urls, isEmpty);
    tracker.onPosition(s(0.001));
    expect(log.names, begun);
  });

  test('a jump fires quartiles and progress offsets in time order', () {
    final tracker = log.tracker(
      ad([
        linear(
          extra: [
            progress('p12', const VastTimeOffset(Duration(seconds: 12))),
            progress('p10%', const VastPercentOffset(10)),
            progress('p50%', const VastPercentOffset(50)),
            progress('p19', const VastTimeOffset(Duration(seconds: 19))),
          ],
        ),
      ]),
    );
    tracker.onPosition(s(16));
    expect(log.names, [
      ...begun,
      'p10%',
      'firstQuartile',
      'midpoint',
      'p50%',
      'p12',
      'thirdQuartile',
    ]);
  });

  test('positions that go backwards repeat nothing', () {
    final tracker = log.tracker();
    for (final t in [11, 2, 0, 11, 3, 16]) {
      tracker.onPosition(s(t));
    }
    expect(log.names, [...begun, ...quartiles]);
  });

  test('a very short ad that only reports its end', () {
    final tracker = log.tracker(ad([linear(duration: s(0.001))]));
    tracker.onComplete();
    expect(log.names, full);
  });

  test('a real ad shorter than the VAST duration', () {
    final tracker = log.tracker(
      ad([
        linear(
          extra: [progress('p18', const VastTimeOffset(Duration(seconds: 18)))],
        ),
      ]),
    );
    tracker.onPosition(s(8));
    tracker.onComplete();
    expect(log.names, [
      ...begun,
      'firstQuartile',
      'midpoint',
      'thirdQuartile',
      'p18',
      'complete',
    ]);
  });

  test('a real ad longer than the VAST duration', () {
    final tracker = log.tracker();
    for (final t in [1, 15, 20, 25, 30]) {
      tracker.onPosition(s(t));
    }
    tracker.onComplete();
    expect(log.names, full);
  });

  test('the duration passed in is used when VAST has none', () {
    for (final vast in [null, Duration.zero]) {
      log = Log();
      final tracker = log.tracker(ad([linear(duration: vast)]), s(8));
      expect(tracker.duration, s(8));
      tracker.onPosition(s(4));
      expect(log.names, [...begun, 'firstQuartile', 'midpoint']);
    }
    expect(log.tracker(ad(), s(8)).duration, s(20));
  });

  test('playerDuration can be set after onPosition has begun', () {
    final tracker = log.tracker(
      ad([
        linear(
          duration: null,
          skipOffset: const VastPercentOffset(50),
          extra: [progress('p25%', const VastPercentOffset(25))],
        ),
      ]),
    );
    tracker.onPosition(s(5));
    expect(log.names, begun);
    expect(tracker.skipRemaining(s(5)), isNull);

    tracker.playerDuration = s(16);
    expect(tracker.duration, s(16));
    expect(tracker.skipRemaining(s(5)), s(3));
    expect(log.names, begun);
    tracker.onPosition(s(5));
    const quarter = [...begun, 'firstQuartile', 'p25%'];
    expect(log.names, quarter);

    // A corrected value repeats nothing.
    tracker.playerDuration = s(20);
    tracker.onPosition(s(6));
    expect(log.names, quarter);
    tracker.onComplete();
    expect(log.names, [...quarter, 'midpoint', 'thirdQuartile', 'complete']);
  });

  test('the VAST duration wins over a playerDuration set later', () {
    final tracker = log.tracker()..playerDuration = s(8);
    expect(tracker.duration, s(20));
  });

  test('without a duration, quartiles come with complete', () {
    final tracker = log.tracker(
      ad([
        linear(
          duration: null,
          extra: [
            progress('p5', const VastTimeOffset(Duration(seconds: 5))),
            progress('p90', const VastTimeOffset(Duration(seconds: 90))),
            progress('p50%', const VastPercentOffset(50)),
          ],
        ),
      ]),
    );
    tracker.onPosition(s(60));
    expect(log.names, [...begun, 'p5']);
    tracker.onComplete();
    expect(log.names, [...begun, 'p5', ...quartiles, 'complete']);
  });

  test('nothing fires after complete, skip or error', () {
    for (final end in [
      (AdTracker t) => t.onComplete(),
      (AdTracker t) => t.onSkip(),
      (AdTracker t) => t.onError(405),
    ]) {
      log = Log();
      final tracker = log.tracker();
      tracker.onPosition(s(1));
      end(tracker);
      final count = log.urls.length;
      tracker
        ..onPosition(s(19))
        ..onPause()
        ..onResume()
        ..onMute()
        ..onUnmute()
        ..onClick()
        ..onComplete()
        ..onSkip()
        ..onError(900);
      expect(log.urls, hasLength(count));
    }
  });

  test('skip fires only the skip beacon', () {
    final tracker = log.tracker();
    tracker.onPosition(s(6));
    tracker.onSkip();
    expect(log.names, [...begun, 'firstQuartile', 'skip']);
  });

  test('skip before start fires nothing, then or later', () {
    final tracker = log.tracker();
    tracker.onSkip();
    tracker.onPosition(s(6));
    tracker.onComplete();
    expect(log.urls, isEmpty);
  });

  test('an error before the impression fires only the error URLs', () {
    final tracker = log.tracker();
    tracker.onError(403);
    tracker.onPosition(s(6));
    expect(log.urls.map((u) => '$u'), ['https://t.example.com/error?c=403']);
  });

  test('pause and resume, mute and unmute repeat, and only on a change', () {
    final tracker = log.tracker();
    tracker.onPosition(s(1));
    tracker
      ..onResume()
      ..onUnmute()
      ..onPause()
      ..onPause()
      ..onResume()
      ..onPause()
      ..onResume()
      ..onMute()
      ..onMute()
      ..onUnmute()
      ..onMute();
    expect(log.names, [
      ...begun,
      'pause',
      'resume',
      'pause',
      'resume',
      'mute',
      'unmute',
      'mute',
    ]);
  });

  test('before start there is no pause or mute, but mute is remembered', () {
    final tracker = log.tracker();
    tracker
      ..onPause()
      ..onResume()
      ..onMute();
    expect(log.urls, isEmpty);
    tracker.onPosition(s(1));
    expect(log.names, [...begun, 'mute']);
    tracker.onUnmute();
    expect(log.names, [...begun, 'mute', 'unmute']);
  });

  test('muted and unmuted again before start sends neither', () {
    final tracker = log.tracker();
    tracker
      ..onMute()
      ..onUnmute()
      ..onPosition(s(1));
    expect(log.names, begun);
  });

  group('pause near the end of a 15 s ad', () {
    AdTracker at(num position) {
      final tracker = log.tracker(ad([linear(duration: s(15))]));
      tracker.onPosition(s(position));
      log.urls.clear();
      tracker
        ..onPause()
        ..onResume();
      return tracker;
    }

    test('within 500 ms on either side is not sent', () {
      for (final position in [14.5, 14.97, 15, 15.5]) {
        at(position);
        expect(log.names, isEmpty, reason: '$position');
      }
    });

    test('further before or after is sent', () {
      for (final position in [10, 14.499, 15.501, 16]) {
        at(position);
        expect(log.names, ['pause', 'resume'], reason: '$position');
      }
    });
  });

  test('each click is sent, also before start', () {
    final tracker = log.tracker();
    tracker
      ..onClick()
      ..onClick();
    expect(log.names, ['click', 'click']);
  });

  test('of two creatives, the first with media is tracked', () {
    final other = VastLinear(
      duration: s(10),
      trackingEvents: [track('start', name: 'other')],
    );
    final chosen = linear(
      mediaFiles: const [VastMediaFile(url: 'https://cdn.example.com/a')],
    );
    final tracker = log.tracker(ad([other, chosen]));
    expect(tracker.creative, same(chosen));
    tracker.onPosition(s(1));
    expect(log.names, begun);
    expect(log.tracker(ad([other, linear()])).creative, same(other));
  });

  test('an ad without a linear creative still has impression and error', () {
    final tracker = log.tracker(ad([]));
    expect(tracker.creative, isNull);
    expect(tracker.duration, isNull);
    expect(tracker.canSkip(s(100)), isFalse);
    tracker.onPosition(s(1));
    tracker.onClick();
    tracker.onError(400);
    expect(log.names, ['impression', 'error']);
  });

  group('skip offset', () {
    test('as a time', () {
      final tracker = log.tracker(
        ad([linear(skipOffset: const VastTimeOffset(Duration(seconds: 5)))]),
      );
      expect(tracker.canSkip(Duration.zero), isFalse);
      expect(tracker.skipRemaining(s(1.5)), s(3.5));
      expect(tracker.skipRemaining(s(-2)), s(5));
      expect(tracker.canSkip(s(4.999)), isFalse);
      expect(tracker.canSkip(s(5)), isTrue);
      expect(tracker.skipRemaining(s(9)), Duration.zero);
    });

    test('as a percentage, which needs a duration', () {
      const offset = VastPercentOffset(25);
      final tracker = log.tracker(ad([linear(skipOffset: offset)]));
      expect(tracker.skipRemaining(s(1)), s(4));
      expect(tracker.canSkip(s(5)), isTrue);
      final unknown = log.tracker(
        ad([linear(duration: null, skipOffset: offset)]),
      );
      expect(unknown.skipRemaining(s(30)), isNull);
      expect(unknown.canSkip(s(30)), isFalse);
    });

    test('none means never', () {
      final tracker = log.tracker();
      expect(tracker.canSkip(s(20)), isFalse);
      expect(tracker.skipRemaining(s(20)), isNull);
    });
  });

  group('a content playhead that throws', () {
    const c = '?c=[CONTENTPLAYHEAD]';

    AdTracker failing() => AdTracker(
      ResolvedAd(
        impressionUrls: [
          'https://t.example.com/i1$c',
          'https://t.example.com/i2',
        ],
        errorUrls: ['https://t.example.com/e1$c', 'https://t.example.com/e2'],
        creatives: [
          VastLinear(
            duration: s(20),
            trackingEvents: [
              for (final event in events)
                VastTracking(
                  event: event,
                  url: 'https://t.example.com/$event$c',
                ),
            ],
          ),
        ],
      ),
      ping: log.ping,
      contentPlayhead: () => throw StateError('player is gone'),
    );

    void expectUnknown() {
      for (final url in log.urls) {
        expect(url.queryParameters['c'] ?? '-1', '-1');
      }
    }

    test('loses no beacon of onPosition', () {
      failing().onPosition(s(11));
      expect(log.names, [
        'i1',
        'i2',
        'creativeView',
        'start',
        'firstQuartile',
        'midpoint',
      ]);
      expectUnknown();
    });

    test('loses no beacon of onComplete', () {
      failing().onComplete();
      expect(log.names, [
        'i1',
        'i2',
        'creativeView',
        'start',
        ...quartiles,
        'complete',
      ]);
      expectUnknown();
    });

    test('loses no beacon of onError', () {
      failing().onError(405);
      expect(log.names, ['e1', 'e2']);
      expectUnknown();
    });
  });

  test('the content playhead is asked for only when a URL needs it', () {
    var asked = 0;
    final tracker = AdTracker(
      ResolvedAd(
        impressionUrls: [
          'https://t.example.com/a',
          'https://t.example.com/b?c=%5bcontentplayhead%5d',
        ],
        creatives: [linear()],
      ),
      ping: log.ping,
      contentPlayhead: () {
        asked++;
        return s(3);
      },
    );
    tracker.onPosition(s(11));
    expect(asked, 1);
    expect(log.urls[1].queryParameters['c'], '00:00:03.000');
  });

  test('macros of other vendors reach the server as written', () {
    final tracker = log.tracker(
      ResolvedAd(
        impressionUrls: ['https://t.example.com/i?cb=%%CACHEBUSTER%%'],
      ),
    );
    tracker.onPosition(s(1));
    expect(log.urls.single.queryParameters['cb'], '%%CACHEBUSTER%%');
  });

  test('macros are filled when the beacon is sent', () {
    var content = s(61);
    var now = DateTime.utc(2026, 1, 2);
    final tracker = AdTracker(
      ResolvedAd(
        impressionUrls: [
          'https://t.example.com/i?cb=[CACHEBUSTING]&t=%5BTIMESTAMP%5D'
              '&c=[CONTENTPLAYHEAD]&a=[ADPLAYHEAD]&u=[ASSETURI]&o=[OTHER]',
        ],
        creatives: [linear()],
      ),
      ping: log.ping,
      random: FixedRandom(7),
      clock: () => now,
      contentPlayhead: () => content,
    )..assetUrl = 'https://cdn.example.com/a.mp4';
    content = s(62);
    now = DateTime.utc(2026, 3, 4);
    tracker.onPosition(s(2));
    expect(
      '${log.urls.first}',
      'https://t.example.com/i?cb=00000007&t=2026-03-04T00%3A00%3A00.000Z'
          '&c=00%3A01%3A02.000&a=00%3A00%3A02.000'
          '&u=https%3A%2F%2Fcdn.example.com%2Fa.mp4&o=%5BOTHER%5D',
    );
  });

  test('a URL that does not parse is skipped', () {
    final tracker = log.tracker(
      ResolvedAd(impressionUrls: ['http://[', 'https://t.example.com/ok']),
    );
    tracker.onPosition(s(1));
    expect(log.names, ['ok']);
  });

  test('a failing ping does not throw or stop the others', () async {
    final sent = <String>[];
    var calls = 0;
    final tracker = AdTracker(
      ad(),
      ping: (url) {
        sent.add(url.pathSegments.last);
        // One throws at once, the next gives a failed future.
        if ((calls++).isEven) throw StateError('sync');
        return Future.error(StateError('async'));
      },
    );
    tracker.onPosition(s(11));
    tracker.onComplete();
    await pumpEventQueue();
    expect(sent, full);
  });

  test('a ping that never ends does not delay the others', () {
    final sent = <Uri>[];
    final tracker = AdTracker(
      ad(),
      ping: (url) {
        sent.add(url);
        return Completer<void>().future;
      },
    );
    tracker.onComplete();
    expect(sent, hasLength(full.length));
  });

  test('a ping that calls back into the tracker repeats nothing', () {
    late AdTracker tracker;
    tracker = AdTracker(
      ad(),
      ping: (url) async {
        log.urls.add(url);
        tracker.onPosition(s(11));
      },
    );
    tracker.onPosition(s(11));
    expect(log.names..sort(), [...begun, 'firstQuartile', 'midpoint']..sort());
  });

  group('default ping', () {
    test('is a GET', () async {
      final requests = <String>[];
      await http.runWithClient(
        () async {
          AdTracker(ad()).onClick();
          await pumpEventQueue();
        },
        () => MockClient((request) async {
          requests.add('${request.method} ${request.url}');
          return http.Response('', 500);
        }),
      );
      expect(requests, ['GET https://t.example.com/click']);
    });

    test('never throws, and gives up after its timeout', () async {
      final url = Uri.parse('https://t.example.com/x');
      for (final answer in <Future<http.Response> Function()>[
        () async => throw http.ClientException('offline'),
        () => Completer<http.Response>().future,
      ]) {
        await http.runWithClient(
          () => httpPing(url, const Duration(milliseconds: 10)),
          () => MockClient((_) => answer()),
        );
      }
    });
  });
}
