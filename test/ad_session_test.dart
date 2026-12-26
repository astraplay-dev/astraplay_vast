import 'dart:async';

import 'package:astraplay_vast/astraplay_vast.dart';
import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'fake_ad_player.dart';

void main() {
  group('playing', () {
    test('a pre-roll from an ad tag, from start to content', () {
      check((t) {
        t.pages['tag'] =
            '<VAST version="4.2"><Ad id="a"><InLine>'
            '<Impression>https://t.example.com/a/impression</Impression>'
            '<Creatives><Creative><Linear><Duration>00:00:08</Duration>'
            '<MediaFiles><MediaFile type="video/mp4">'
            'https://cdn.example.com/a?cb=[CACHEBUSTING]</MediaFile></MediaFiles>'
            '</Linear></Creative></Creatives></InLine></Ad></VAST>';
        t.open([AdBreak.preRoll('https://ads.example.com/tag?t=[TIMESTAMP]')]);
        final done = t.follow(t.session.start());
        t.flush();
        expect(t.requests.single.query, 't=2026-01-02T03%3A04%3A05.000Z');
        expect(t.host.ads.single.url.query, matches(r'^cb=\d{8}$'));
        expect(done.value, isNull);
        t.playToEnd();
        expect(t.log, [
          'pauseContent',
          'load a',
          'play a',
          'a/impression',
          'dispose a',
          'resumeContent',
        ]);
        expect(done.value, isTrue);
        expect(t.session.state, isA<NoAd>());
      });
    });

    test('sends the beacons of the ad and the break in order', () {
      check((t) {
        t.open([
          adBreak([ad('a')], name: 'pre'),
        ]);
        t.session.start();
        t.flush();
        t.playToEnd();
        expect(t.log, [
          'pauseContent',
          'pre/breakStart',
          'load a',
          'play a',
          'a/impression',
          'a/start',
          'a/firstQuartile',
          'a/midpoint',
          'a/thirdQuartile',
          'a/complete',
          'dispose a',
          'pre/breakEnd',
          'resumeContent',
        ]);
      });
    });

    test('a pod plays in the order of its sequence, and nothing else', () {
      check((t) {
        t.open([
          adBreak([
            ad('c', sequence: 3),
            ad('x'),
            ad('a', sequence: 1),
            ad('b', sequence: 2),
          ]),
        ]);
        t.session.start();
        t.flush();
        for (final (index, name) in ['a', 'b', 'c'].indexed) {
          expect(t.host.ads.last.name, name);
          final state = t.session.state as AdPlaying;
          expect((state.number, state.count), (index + 1, 3));
          expect(state.ad.id, name);
          t.playToEnd();
        }
        expect(t.host.ads, hasLength(3));
        expect(t.count('pauseContent'), 1);
        expect(t.count('resumeContent'), 1);
      });
    });

    test('without a pod, only the first ad plays', () {
      check((t) {
        t.open([
          adBreak([ad('a'), ad('b')]),
        ]);
        t.session.start();
        t.flush();
        t.playToEnd();
        expect(t.host.ads.map((ad) => ad.name), ['a']);
        expect(t.session.state, isA<NoAd>());
      });
    });

    test('shows the state of the ad', () {
      check((t) {
        t.open([
          adBreak([ad('a', skipAfter: 5, page: 'https://shop.example.com')]),
        ]);
        t.session.start();
        t.flush();
        t.host.ads.last
          ..duration = s(9)
          ..reportPosition(s(2));
        t.flush();
        final playing = t.session.state as AdPlaying;
        expect(playing.position, s(2));
        // The player knows better than the VAST response, which says 8.
        expect(playing.duration, s(9));
        expect(playing.skipRemaining, s(3));
        expect(playing.canSkip, isFalse);
        expect(playing.paused, isFalse);
        expect(playing.clickThroughUrl, Uri.parse('https://shop.example.com'));
        expect(t.states.first, isA<AdLoading>());
        expect(t.states.last, same(playing));
        t.playToEnd();
        expect(t.states.last, isA<NoAd>());
      });
    });

    test('the content waits until the ad is gone', () {
      check((t) {
        t.host.onLoad = (ad) => ad.disposeReply = t.host.held;
        t.playing([ad('a')]);
        t.playToEnd();
        t.elapse(1);
        expect(t.log.last, 'dispose a');
        expect(t.session.state, isA<AdLoading>());
        t.host.release();
        t.flush();
        expect(t.log.last, 'resumeContent');
      });
    });

    test('gives the same stream each time', () {
      check((t) {
        t.open([]);
        expect(t.session.states, same(t.session.states));
      });
    });

    test('an ad that cannot be skipped has no skip time', () {
      check((t) {
        t.playing([ad('a')]);
        final state = t.session.state as AdPlaying;
        expect(state.skipRemaining, isNull);
        expect(state.canSkip, isFalse);
      });
    });

    test('mute is remembered from before the ad plays', () {
      check((t) {
        t.host.onLoad = (ad) => ad.reportMuted(true);
        t.playing([ad('a')]);
        t.host.ads.last.reportPosition(s(1));
        t.host.ads.last.reportMuted(false);
        expect(t.beacons, ['a/impression', 'a/start', 'a/mute', 'a/unmute']);
      });
    });
  });

  group('nothing to play', () {
    test('does not stop the content, and reports why', () {
      check((t) {
        t.pages['empty'] = '<VAST version="4.2"/>';
        t.open([
          tagBreak('empty', name: 'one'),
          adBreak([ad('a', type: 'video/webm')], name: 'two'),
        ]);
        final done = t.follow(t.session.start());
        t.flush();
        expect(t.log, ['one/error303', 'a/error403', 'two/error403']);
        expect(t.states, [isA<AdLoading>(), isA<NoAd>()]);
        expect(done.value, isTrue);
        expect(t.errors.single, isA<VastError>());
      });
    });

    test('the ads are resolved before the content stops', () {
      check((t) {
        t.open([tagBreak('slow', at: 10)]);
        t.session.start();
        t.session.contentPosition(s(9));
        t.session.contentPosition(s(10));
        t.elapse(3);
        expect(t.requests, hasLength(1));
        expect(t.log, isEmpty);
        expect(t.states, isEmpty);
        expect(t.session.state, isA<NoAd>());
      });
    });

    group('while there is no content on the screen, it is loading', () {
      final isLoading = isA<AdLoading>()
          .having((state) => state.number, 'number', isNull)
          .having((state) => state.count, 'count', isNull);

      test('for a pre-roll', () {
        check((t) {
          t.open([tagBreak('slow')]);
          t.session.start();
          expect(t.session.state, isLoading);
          t.elapse(10.1);
          expect(t.session.state, isA<NoAd>());
          expect(t.log, isEmpty);
        });
      });

      test('for a post-roll, unless the viewer goes back', () {
        for (final goesBack in [true, false]) {
          check((t) {
            t.open([tagBreak('slow', at: 'end')]);
            t.session.start();
            expect(t.session.state, isA<NoAd>());
            t.session.contentPosition(s(100));
            t.session.contentEnded();
            expect(t.session.state, isLoading);
            t.elapse(1);
            if (goesBack) {
              t.session.contentSeek(s(100), s(10));
              expect(t.session.state, isA<NoAd>());
            }
            t.elapse(10);
            expect(t.session.state, isA<NoAd>());
          });
        }
      });

      test('also if the viewer goes back while the content is stopped', () {
        check((t) {
          t.host.pauseReply = t.host.held;
          t.open([
            adBreak([ad('a')], at: 'end'),
          ]);
          t.session.start();
          t.session.contentPosition(s(100));
          t.session.contentEnded();
          t.flush();
          expect(t.log, ['pauseContent']);
          t.session.contentSeek(s(100), s(10));
          expect(t.session.state, isA<AdLoading>());
        });
      });

      test('for a late mid-roll after the end', () {
        check((t) {
          t.open([tagBreak('slow', at: 99)]);
          t.session.start();
          t.session.contentPosition(s(98));
          t.session.contentPosition(s(99));
          t.flush();
          expect(t.session.state, isA<NoAd>());
          t.session.contentEnded();
          expect(t.session.state, isLoading);
          t.elapse(10);
          expect(t.session.state, isA<NoAd>());
        });
      });

      test('but not when there is no break', () {
        check((t) {
          t.open([]);
          t.session.start();
          t.session.contentEnded();
          t.flush();
          expect(t.states, isEmpty);
        });
      });
    });

    test('an ad without a file is reported, and the next one plays', () {
      check((t) {
        t.open([
          adBreak([
            ad('a', sequence: 1, type: 'video/webm'),
            ad('b', sequence: 2),
          ], name: 'pre'),
        ]);
        t.session.start();
        t.flush();
        final state = t.session.state as AdPlaying;
        expect((state.number, state.count), (1, 1));
        expect(t.log, [
          'a/error403',
          'pre/error403',
          'pauseContent',
          'pre/breakStart',
          'load b',
          'play b',
        ]);
      });
    });

    test('a file choice that throws counts as no file', () {
      check((t) {
        t.open([
          adBreak([ad('a')]),
        ], selectFile: (_) => throw StateError('no'));
        t.session.start();
        t.flush();
        expect(t.log, ['a/error403']);
        expect(t.errors.single, isA<StateError>());
      });
    });

    test('a break with a bad ad tag is dropped', () {
      check((t) {
        t.open([
          AdBreak(
            offset: const AdBreakStart(),
            source: const AdTagSource('http://[bad'),
            trackingEvents: breakEvents('pre'),
          ),
        ]);
        final done = t.follow(t.session.start());
        t.flush();
        expect(t.log, ['pre/error301']);
        expect(done.value, isTrue);
      });
    });
  });

  group('failing ads', () {
    test('one that does not load, then one that breaks, then the content', () {
      check((t) {
        t.host.onLoad = (ad) {
          if (ad.name == 'a') throw StateError('no decoder');
        };
        t.open([
          adBreak([
            ad('a', sequence: 1),
            ad('b', sequence: 2),
            ad('c', sequence: 3),
          ], name: 'pre'),
        ]);
        t.session.start();
        t.flush();
        t.host.ads.last
          ..reportPosition(s(1))
          ..reportError('network');
        t.flush();
        expect(t.host.ads.last.name, 'c');
        t.host.ads.last.reportError('codec');
        t.flush();
        expect(t.log, [
          'pauseContent',
          'pre/breakStart',
          'load a',
          'a/error405',
          'pre/error405',
          'load b',
          'play b',
          'b/impression',
          'b/start',
          'b/error405',
          'dispose b',
          'load c',
          'play c',
          'c/error405',
          'dispose c',
          'pre/breakEnd',
          'resumeContent',
        ]);
        expect(t.errors, [isA<StateError>(), 'network', 'codec']);
      });
    });

    test('one whose play() throws', () {
      check((t) {
        t.host.onLoad = (ad) => ad.playFails = true;
        t.open([
          adBreak([ad('a')]),
        ]);
        t.session.start();
        t.flush();
        expect(t.log, [
          'pauseContent',
          'load a',
          'play a',
          'a/error405',
          'dispose a',
          'resumeContent',
        ]);
      });
    });

    test('one that reports its error before loadAd returns it', () {
      check((t) {
        t.host.onLoad = (ad) => ad.reportError('early');
        t.open([
          adBreak([ad('a')]),
        ]);
        t.session.start();
        t.flush();
        expect(t.log, [
          'pauseContent',
          'load a',
          'a/error405',
          'dispose a',
          'resumeContent',
        ]);
      });
    });
  });

  group('time limits', () {
    test('resolving a break', () {
      check((t) {
        t.open([
          tagBreak('slow', name: 'one'),
          adBreak([ad('b')]),
        ], limits: const AdLimits(resolve: Duration(seconds: 3)));
        t.session.start();
        t.elapse(2.9);
        expect(t.log, isEmpty);
        t.elapse(0.2);
        expect(t.log, ['one/error301', 'pauseContent', 'load b', 'play b']);
        expect(t.errors.single, isA<TimeoutException>());
      });
    });

    test('loading an ad ends the break, and a late ad is disposed', () {
      check((t) {
        final slow = Completer<void>();
        t.host.loadReply = (_) => slow.future;
        t.open([
          adBreak([ad('a', sequence: 1), ad('b', sequence: 2)], name: 'pre'),
        ]);
        t.session.start();
        t.elapse(9.9);
        expect(t.log, ['pauseContent', 'pre/breakStart', 'load a']);
        t.elapse(0.2);
        expect(t.log.skip(3), [
          'a/error402',
          'pre/error402',
          'pre/breakEnd',
          'resumeContent',
        ]);
        slow.complete();
        t.flush();
        expect(t.log.last, 'dispose a');
        expect(t.host.ads.single.disposals, 1);
      });
    });

    test('no second ad is loaded while a late one is open', () {
      check((t) {
        final slow = Completer<void>();
        t.host.loadReply = (name) => name == 'a' ? slow.future : null;
        t.open([
          adBreak([ad('a')]),
          adBreak([ad('b')], name: 'two'),
          adBreak([ad('c')], at: 60, name: 'three'),
          adBreak([ad('d')], at: 70),
        ]);
        t.session.start();
        t.elapse(10.1);
        expect(t.log.skip(2), ['a/error402', 'two/error900', 'resumeContent']);
        t.log.clear();
        t.session.contentPosition(s(1));
        t.session.contentPosition(s(60));
        t.flush();
        expect(t.log, ['three/error900'], reason: 'the content goes on');
        slow.complete();
        t.flush();
        t.session.contentPosition(s(70));
        t.flush();
        expect(t.log.skip(1), [
          'dispose a',
          'pauseContent',
          'load d',
          'play d',
        ]);
      });
    });

    test('a break that waits is not even looked for then', () {
      check((t) {
        t.host.loadReply = (_) => Completer<void>().future;
        t.open([
          adBreak([ad('a')]),
          tagBreak('slow'),
        ]);
        t.session.start();
        t.elapse(10.1);
        expect(t.requests, isEmpty);
        expect(t.log.last, 'resumeContent');
      });
    });

    test('a loadAd with its own time limit lets the next ad load', () {
      check((t) {
        t.host.onLoad = (ad) {
          if (ad.name == 'a') throw TimeoutException('mine');
        };
        t.playing([ad('a', sequence: 1), ad('b', sequence: 2)]);
        expect(t.log.skip(2), ['a/error402', 'load b', 'play b']);
      });
    });

    group('the time to the first ad', () {
      List<VastInLine> pod() => [
        for (var i = 1; i <= 9; i++) ad('a$i', sequence: i),
      ];

      test('with ads that fail slowly', () {
        check((t) {
          t.host.loadReply = (_) =>
              Future.delayed(s(9), () => throw StateError('slow'));
          t.open([adBreak(pod())]);
          final done = t.follow(t.session.start());
          t.elapse(19.9);
          expect(t.log.last, 'load a3');
          t.elapse(0.2);
          expect(t.log.skip(t.log.length - 2), [
            'a3/error402',
            'resumeContent',
          ]);
          expect(done.value, isTrue);
        });
      });

      test('with ads that never begin', () {
        check((t) {
          t.open([
            adBreak(pod()),
          ], limits: const AdLimits(waitForAd: Duration(seconds: 15)));
          t.session.start();
          t.elapse(15.1);
          expect(t.beacons, ['a1/error405', 'a2/error405']);
          expect(t.log.last, 'resumeContent');
        });
      });

      test('counts again after a pause', () {
        check((t) {
          t.playing(pod());
          t.session.pause();
          t.elapse(3600);
          expect(t.beacons, isEmpty);
          t.session.resume();
          t.elapse(20.1);
          // The third one is only loaded at the very end.
          expect(t.beacons.take(2), ['a1/error405', 'a2/error405']);
          expect(t.log.last, 'resumeContent');
        });
      });

      test(
        'does not count while the viewer has paused, also while loading',
        () {
          check((t) {
            t.host.loadReply = (_) =>
                Future.delayed(s(8), () => throw StateError('slow'));
            t.open([adBreak(pod())]);
            t.session.start();
            t.elapse(1);
            t.session.pause();
            t.elapse(38);
            expect(t.log.last, 'load a5');
            t.session.resume();
            // One second had passed before the pause.
            t.elapse(18.9);
            expect(t.session.state, isA<AdLoading>());
            t.elapse(0.2);
            expect(t.log.last, 'resumeContent');
          });
        },
      );

      test('does not count when the viewer paused before it began', () {
        check((t) {
          t.host.loadReply = (_) =>
              Future.delayed(s(8), () => throw StateError('slow'));
          t.open([adBreak(pod())]);
          t.session.start();
          t.session.pause();
          t.elapse(39);
          expect(t.log.last, 'load a5');
        });
      });

      test('without an ad that loads, the content goes on in a pause', () {
        check((t) {
          t.host.loadReply = (_) => Completer<void>().future;
          t.open([adBreak(pod())]);
          t.session.start();
          t.session.pause();
          t.elapse(10.1);
          expect(t.log.last, 'resumeContent');
        });
      });

      test('counts again when the pause has failed', () {
        check((t) {
          t.playing(pod());
          t.host.ads.last.pauseReply = Future.error(StateError('host'));
          t.session.pause();
          t.flush();
          t.host.loadReply = (_) =>
              Future.delayed(s(8), () => throw StateError('slow'));
          t.elapse(20.1);
          expect(t.log.last, 'resumeContent');
        });
      });

      test('is not made shorter by presses of play', () {
        check((t) {
          t.host.loadReply = (_) =>
              Future.delayed(s(8), () => throw StateError('slow'));
          t.open([
            adBreak([for (var i = 1; i <= 5; i++) ad('a$i', sequence: i)]),
          ]);
          t.session.start();
          t.elapse(1);
          t.session
            ..resume()
            ..resume();
          t.elapse(18.9);
          expect(t.log.last, 'load a3');
          t.elapse(0.2);
          expect(t.log.last, 'resumeContent');
        });
      });

      test('does not count while an ad plays, also after a pause', () {
        check((t) {
          t.playing([ad('a', seconds: 60)]);
          for (var second = 1; second <= 4; second++) {
            t.host.ads.last.reportPosition(s(second));
            t.session.pause();
            t.flush();
            t.session.resume();
            t.elapse(9);
          }
          expect(t.errors, isEmpty);
          expect(t.session.state, isA<AdPlaying>());
        });
      });

      test('also ends while an ad is disposed', () {
        check((t) {
          t.host.onLoad = (ad) => ad.disposeReply = t.host.held;
          t.open([
            adBreak([
              ad('a', sequence: 1),
              ad('b', sequence: 2, type: 'video/webm'),
              ad('c', sequence: 3),
            ]),
          ], limits: const AdLimits(waitForAd: Duration(seconds: 12)));
          t.session.start();
          t.elapse(15.1);
          expect(t.beacons, ['a/error405']);
          expect(t.log.skip(t.log.length - 2), ['dispose a', 'resumeContent']);
        });
        check((t) {
          t.host.onLoad = (ad) => ad.disposeReply = t.host.held;
          t.open([
            adBreak([ad('a')]),
            adBreak([ad('b')], at: 60),
          ], limits: const AdLimits(waitForAd: Duration(seconds: 3)));
          t.session.start();
          t.flush();
          t.session.abandonBreak();
          t.session.contentPosition(s(60));
          t.elapse(5.1);
          expect(t.log, isNot(contains('load b')));
          expect(t.log.last, 'resumeContent');
        });
      });

      test('counts from zero after each ad that has played', () {
        check((t) {
          t.playing(pod());
          t.elapse(5);
          for (var second = 1; second <= 7; second++) {
            t.host.ads.last.reportPosition(s(second));
            t.elapse(4);
          }
          t.host.loadReply = (_) =>
              Future.delayed(s(8), () => throw StateError('slow'));
          t.host.ads.last.reportEnded();
          t.elapse(19.9);
          expect(t.log.last, 'load a4');
          t.elapse(0.2);
          expect(t.log.skip(t.log.length - 2), [
            'a4/error402',
            'resumeContent',
          ]);
        });
      });

      test('counts again when the viewer goes on while an ad loads', () {
        check((t) {
          t.playing(pod());
          t.session.pause();
          t.flush();
          t.host.loadReply = (_) =>
              Future.delayed(s(8), () => throw StateError('slow'));
          t.host.ads.last.reportError('lost');
          t.elapse(1);
          t.session.resume();
          t.elapse(19.9);
          expect(t.session.state, isA<AdLoading>());
          t.elapse(0.2);
          expect(t.log.last, 'resumeContent');
        });
      });

      test('counts after a paused ad that was skipped', () {
        check((t) {
          t.playing([ad('a0', sequence: 1, skipAfter: 0), ...pod()]);
          t.session.pause();
          t.flush();
          t.host.loadReply = (_) =>
              Future.delayed(s(8), () => throw StateError('slow'));
          t.session.skip();
          t.elapse(20.1);
          expect(t.log.last, 'resumeContent');
        });
      });

      test('does not end an ad that began after a pause and a resume', () {
        check((t) {
          t.host.loadReply = (_) => Future.delayed(s(5));
          t.open([
            adBreak([ad('a')]),
          ]);
          t.session.start();
          t.elapse(1);
          t.session
            ..pause()
            ..resume();
          t.elapse(5);
          for (var second = 1; second <= 7; second++) {
            t.host.ads.last.reportPosition(s(second));
            t.elapse(4);
          }
          expect(t.session.state, isA<AdPlaying>());
        });
      });

      test('is not made longer by a viewer who presses play', () {
        check((t) {
          t.host.loadReply = (_) =>
              Future.delayed(s(8), () => throw StateError('slow'));
          t.open([adBreak(pod())]);
          t.session.start();
          for (var i = 0; i < 20; i++) {
            t.session
              ..pause()
              ..resume();
            t.elapse(1);
          }
          expect(t.log.last, 'resumeContent');
        });
      });
    });

    test('an ad that never begins', () {
      check((t) {
        t.playing([ad('a')]);
        t.host.ads.last.reportPosition(Duration.zero);
        // Not a pause: it has not begun.
        t.host.ads.last.reportPlaying(false);
        t.elapse(9.9);
        expect(t.beacons, isEmpty);
        t.elapse(0.2);
        expect(t.beacons, ['a/error405']);
        expect(t.log.last, 'resumeContent');
      });
    });

    test('an ad that stops advancing', () {
      check((t) {
        t.playing([ad('a')]);
        for (var i = 1; i <= 3; i++) {
          t.elapse(8);
          t.host.ads.last.reportPosition(s(i));
        }
        for (var i = 0; i < 9; i++) {
          t.elapse(1);
          t.host.ads.last.reportPosition(s(3));
        }
        expect(t.session.state, isA<AdPlaying>());
        t.elapse(1.1);
        expect(t.beacons.last, 'a/error405');
        expect(t.log.last, 'resumeContent');
      });
    });

    test('not while the ad is paused', () {
      check((t) {
        t.playing([ad('a')]);
        t.host.ads.last.reportPosition(s(1));
        t.session.pause();
        t.elapse(3600);
        expect((t.session.state as AdPlaying).paused, isTrue);
        t.session.resume();
        t.elapse(10.1);
        expect(t.beacons.last, 'a/error405');
      });
    });

    test('not when a last position comes after the pause', () {
      check((t) {
        t.playing([ad('a')]);
        t.host.ads.last.reportPosition(s(1));
        t.session.pause();
        t.flush();
        t.host.ads.last.reportPosition(s(1.2));
        t.elapse(3600);
        expect((t.session.state as AdPlaying).paused, isTrue);
      });
    });

    test('a very short ad that never begins has failed', () {
      check((t) {
        t.playing([ad('a')]);
        t.host.ads.last.duration = s(0.4);
        t.elapse(10.1);
        expect(t.beacons, ['a/error405']);
      });
    });

    test('a resume that the player never answers', () {
      check((t) {
        t.playing([ad('a')]);
        t.host.ads.last.reportPosition(s(1));
        t.session.pause();
        t.flush();
        t.host.ads.last.playReply = Completer<void>().future;
        t.session.resume();
        t.elapse(10.1);
        expect(t.beacons.last, 'a/error405');
        expect(t.log.last, 'resumeContent');
      });
    });

    test('an ad that stops at its end without saying so is complete', () {
      check((t) {
        t.playing([ad('a')]);
        t.host.ads.last
          ..reportPosition(s(7.8))
          ..reportPlaying(false);
        expect((t.session.state as AdPlaying).paused, isFalse);
        t.elapse(10.1);
        expect(t.beacons.last, 'a/complete');
        expect(t.log.last, 'resumeContent');
      });
    });

    group('an ad that plays on', () {
      /// Plays it for as long as the session lets it, and gives that time.
      int play(Bench t, {double speed = 1, Duration Function(int)? length}) {
        var second = 0;
        while (t.session.state is AdPlaying) {
          second++;
          if (length != null) t.host.ads.last.duration = length(second);
          t.host.ads.last.reportPosition(s(second * speed));
          t.elapse(1);
          if (second > 4000) fail('no limit');
        }
        return second;
      }

      test('is complete 30 s after its declared end', () {
        check((t) {
          t.playing([ad('a')]);
          expect(play(t), 38);
          expect(t.beacons.last, 'a/complete');
        });
      });

      test('whatever length the player reports', () {
        for (final length in [(_) => s(3600), (int second) => s(second + 1)]) {
          check((t) {
            t.playing([ad('a')]);
            expect(play(t, length: length), 38);
            expect(t.beacons.last, 'a/complete');
          });
          check((t) {
            t.playing([ad('a', seconds: null)]);
            expect(play(t, length: length), 300);
            expect(t.beacons.last, 'a/complete');
          });
        }
      });

      test('with an overrun of your own', () {
        check((t) {
          t.open([
            adBreak([ad('a')]),
          ], limits: const AdLimits(overrun: Duration(seconds: 2)));
          t.session.start();
          t.flush();
          expect(play(t), 10);
        });
      });

      test('has failed if it did not get to its end', () {
        check((t) {
          t.playing([ad('a')]);
          expect(play(t, speed: 0.1), 38);
          expect(t.beacons.last, 'a/error405');
        });
      });

      test('not counting the time it is paused', () {
        check((t) {
          t.playing([ad('a')]);
          t.host.ads.last.reportPosition(s(1));
          t.elapse(5);
          t.session.pause();
          t.elapse(3600);
          t.session.resume();
          t.flush();
          expect(play(t), 33);
        });
      });
    });

    group('an ad that goes on by position only', () {
      test('after the player paused itself, plays again', () {
        check((t) {
          t.playing([ad('a')]);
          final player = t.host.ads.last..reportPosition(s(1));
          player.reportPlaying(false);
          var second = 1;
          while (t.session.state is AdPlaying && second < 1000) {
            t.elapse(1);
            player.reportPosition(s(++second));
            if (second == 3) {
              expect((t.session.state as AdPlaying).paused, isFalse);
              expect(t.beacons.skip(2), contains('a/resume'));
            }
          }
          expect(second, inInclusiveRange(37, 40));
          expect(t.beacons.last, 'a/complete');
        });
      });

      test('a last position after such a pause is still a pause', () {
        check((t) {
          t.playing([ad('a')]);
          t.host.ads.last
            ..reportPosition(s(1))
            ..reportPlaying(false)
            ..reportPosition(s(1.9));
          t.elapse(3600);
          expect((t.session.state as AdPlaying).paused, isTrue);
          expect(t.beacons, isNot(contains('a/resume')));
        });
      });

      test('against the pause of the viewer, is ended in time', () {
        for (final step in [1, 0.25]) {
          check((t) {
            t.playing([ad('a')]);
            final player = t.host.ads.last..reportPosition(s(1));
            t.session.pause();
            t.flush();
            num at = 1;
            while (t.session.state is AdPlaying && at < 1000) {
              t.elapse(step);
              expect((t.session.state as AdPlaying).paused, isTrue);
              player.reportPosition(s(at += step));
              t.flush();
            }
            expect(at, inInclusiveRange(37, 40));
            expect(t.log.last, 'resumeContent');
          });
        }
      });

      test('with a jump, which is not all playing time', () {
        check((t) {
          t.playing([ad('a')]);
          final player = t.host.ads.last..reportPosition(s(1));
          t.session.pause();
          t.flush();
          player.reportPosition(s(3600));
          t.flush();
          expect((t.session.state as AdPlaying).paused, isTrue);
        });
      });

      test('while the player keeps saying that it does not play', () {
        check((t) {
          t.playing([ad('a')]);
          final player = t.host.ads.last..reportPosition(s(1));
          num at = 1;
          while (t.session.state is AdPlaying && at < 1000) {
            t.elapse(0.25);
            player
              ..reportPlaying(false)
              ..reportPosition(s(at += 0.25));
          }
          expect(at, inInclusiveRange(30, 45));
        });
      });
    });

    test('a length that grows does not hide a pause', () {
      check((t) {
        t.playing([ad('a')]);
        for (var second = 1; second <= 3; second++) {
          t.host.ads.last
            ..duration = s(second + 0.2)
            ..reportPosition(s(second));
        }
        t.host.ads.last.reportPlaying(false);
        expect((t.session.state as AdPlaying).paused, isTrue);
      });
    });
  });

  group('a host that fails', () {
    for (final hangs in [false, true]) {
      final how = hangs ? 'hangs' : 'throws';
      Future<void> reply() =>
          hangs ? Completer<void>().future : Future.error(StateError('host'));
      final error = hangs ? isA<TimeoutException>() : isA<StateError>();

      test('in pauseContent ($how): no ad, and the content goes on', () {
        check((t) {
          t.host.pauseReply = reply;
          t.open([
            adBreak([ad('a')], name: 'pre'),
          ]);
          final done = t.follow(t.session.start());
          t.elapse(5.1);
          expect(t.log, ['pauseContent', 'pre/error900', 'resumeContent']);
          expect(t.errors, [error]);
          expect(done.value, isTrue);
          expect(t.session.state, isA<NoAd>());
        });
      });

      test('in resumeContent ($how): the next break still plays', () {
        check((t) {
          t.host.resumeReply = reply;
          t.open([
            adBreak([ad('a')]),
            adBreak([ad('b')], at: 60),
          ]);
          final done = t.follow(t.session.start());
          t.flush();
          t.playToEnd();
          t.elapse(5.1);
          expect(t.errors, [error]);
          expect(done.value, isTrue);
          t.session.contentPosition(s(1));
          t.session.contentPosition(s(60));
          t.flush();
          expect(t.log.last, 'play b');
        });
      });

      test('in dispose ($how): the next ad still plays', () {
        check((t) {
          t.host.onLoad = (ad) => ad.disposeReply = reply;
          t.open([
            adBreak([ad('a', sequence: 1), ad('b', sequence: 2)]),
          ]);
          t.session.start();
          t.flush();
          t.playToEnd();
          t.elapse(5.1);
          expect(t.log.last, 'play b');
          expect(t.errors, [error]);
          t.playToEnd();
          t.elapse(5.1);
          expect(t.log.last, 'resumeContent');
        });
      });

      test('in pause ($how): the ad goes on', () {
        check((t) {
          t.playing([ad('a')]);
          t.host.ads.last
            ..reportPosition(s(1))
            ..pauseReply = reply();
          t.session.pause();
          t.flush();
          expect((t.session.state as AdPlaying).paused, isFalse);
          t.playToEnd();
          expect(t.beacons, isNot(contains('a/pause')));
          expect(t.log.last, 'resumeContent');
        });
      });
    }

    test('in pauseContent, with two breaks due: no ad over the content', () {
      check((t) {
        t.host.pauseReply = () => Future.error(StateError('host'));
        t.open([
          adBreak([ad('a')]),
          adBreak([ad('b')]),
        ]);
        t.session.start();
        t.flush();
        expect(t.log, [
          for (var i = 0; i < 2; i++) ...['pauseContent', 'resumeContent'],
        ]);
      });
    });

    test('in pauseContent at the end: the other post-rolls are dropped', () {
      check((t) {
        t.host.pauseReply = () => Future.error(StateError('host'));
        t.open([
          adBreak([ad('a')], at: 'end'),
          adBreak([ad('b')], at: 'end'),
        ]);
        t.session.start();
        t.session.contentPosition(s(1));
        final done = t.follow(t.session.contentEnded());
        t.flush();
        expect(t.log, ['pauseContent']);
        expect(done.value, isTrue);
      });
    });

    test('in pauseContent, while a late ad is disposed: that goes first', () {
      check((t) {
        final slow = Completer<void>();
        t.host
          ..loadReply = ((_) => slow.future)
          ..onLoad = (ad) => ad.disposeReply = t.host.held;
        t.open([
          adBreak([ad('a')]),
          adBreak([ad('b')], at: 60),
        ]);
        t.session.start();
        t.elapse(10.1);
        slow.complete();
        t.flush();
        t.host.pauseReply = () => Future.error(StateError('host'));
        t.session.contentPosition(s(60));
        t.elapse(1);
        expect(t.log.skip(t.log.length - 2), ['dispose a', 'pauseContent']);
        t.host.release();
        t.flush();
        expect(t.log.last, 'resumeContent');
      });
    });

    test('a clock that throws ends the breaks, and the content goes on', () {
      check((t) {
        t.open(
          [
            adBreak([ad('a')], name: 'one'),
            adBreak([ad('b')], name: 'two'),
          ],
          clock: () =>
              t.log.isEmpty ? DateTime.utc(2026) : throw StateError('clock'),
        );
        final done = t.follow(t.session.start());
        t.flush();
        // It throws for the breakStart beacon.
        expect(t.log, ['pauseContent', 'resumeContent']);
        expect(t.errors, [isA<StateError>()]);
        expect(done.value, isTrue);
        expect(t.session.state, isA<NoAd>());
      });
    });

    test('a clock that throws while an ad plays does not hold it', () {
      check((t) {
        var works = true;
        t.open([
          adBreak([ad('a')]),
        ], clock: () => works ? DateTime.utc(2026) : throw StateError('clock'));
        final done = t.follow(t.session.start());
        t.flush();
        works = false;
        t.host.ads.last.reportPosition(s(1));
        t.elapse(10.1);
        expect(t.log.last, 'resumeContent');
        expect(t.host.ads.single.disposals, 1);
        expect(done.value, isTrue);
      });
    });

    test('a clock that throws as an ad begins: the ad goes first', () {
      check((t) {
        t.host.onLoad = (ad) => ad.disposeReply = t.host.held;
        t.open(
          [
            adBreak([ad('a', page: 'https://shop.example.com')]),
          ],
          clock: () => t.log.contains('load a')
              ? throw StateError('clock')
              : DateTime.utc(2026),
        );
        t.session.start();
        t.elapse(1);
        expect(t.log, ['pauseContent', 'load a', 'dispose a']);
        t.host.release();
        t.flush();
        expect(t.log.last, 'resumeContent');
      });
    });

    test('a synchronous throw is the same', () {
      check((t) {
        t.host.pauseReply = () => throw StateError('sync');
        t.open([
          adBreak([ad('a')]),
        ]);
        t.session.start();
        t.flush();
        expect(t.log, ['pauseContent', 'resumeContent']);
      });
    });

    test('an error callback that throws changes nothing', () {
      check((t) {
        t.host.pauseReply = () => throw StateError('sync');
        t.open([
          adBreak([ad('a')]),
        ], onError: (_, _) => throw StateError('log'));
        final done = t.follow(t.session.start());
        t.flush();
        expect(done.value, isTrue);
      });
    });
  });

  group('the viewer', () {
    test('skips only when it is allowed', () {
      check((t) {
        t.playing([ad('a', sequence: 1, skipAfter: 5), ad('b', sequence: 2)]);
        t.host.ads.last.reportPosition(s(4.9));
        t.session.skip();
        t.flush();
        expect(t.host.ads.last.name, 'a');
        t.host.ads.last.reportPosition(s(5));
        expect((t.session.state as AdPlaying).canSkip, isTrue);
        t.session
          ..skip()
          ..skip();
        t.flush();
        expect(t.log.skip(3), [
          'a/impression',
          'a/start',
          'a/firstQuartile',
          'a/midpoint',
          'a/skip',
          'dispose a',
          'load b',
          'play b',
        ]);
        t.host.ads.last.reportPosition(s(7));
        t.session.skip();
        t.flush();
        expect(t.session.state, isA<AdPlaying>());
      });
    });

    test('pauses and resumes, with one beacon for each change', () {
      check((t) {
        t.playing([ad('a')]);
        final player = t.host.ads.last..reportPosition(s(1));
        t.session
          ..pause()
          ..pause();
        player
          ..reportPlaying(false)
          ..reportPlaying(false);
        t.flush();
        expect((t.session.state as AdPlaying).paused, isTrue);
        t.session
          ..resume()
          ..resume();
        player.reportPlaying(true);
        t.flush();
        t.session.resume();
        player.reportPlaying(true);
        expect((t.session.state as AdPlaying).paused, isFalse);
        expect(t.beacons.skip(2), ['a/pause', 'a/resume']);
      });
    });

    test('pauses with the player itself', () {
      check((t) {
        t.playing([ad('a')]);
        t.host.ads.last
          ..reportPosition(s(1))
          ..reportPlaying(false);
        expect((t.session.state as AdPlaying).paused, isTrue);
        t.elapse(60);
        t.host.ads.last.reportPlaying(true);
        expect(t.beacons.skip(2), ['a/pause', 'a/resume']);
        t.elapse(10.1);
        expect(t.beacons.last, 'a/error405');
      });
    });

    test('pauses an ad that the player has paused itself', () {
      check((t) {
        t.playing([ad('a', sequence: 1), ad('b', sequence: 2)]);
        final player = t.host.ads.last
          ..reportPosition(s(1))
          ..reportPlaying(false);
        t.session.pause();
        // It is the pause of the viewer now, so this does not end it.
        player.reportPosition(s(3));
        expect((t.session.state as AdPlaying).paused, isTrue);
        player.reportError('lost');
        t.elapse(3600);
        expect(t.log.last, 'load b');
        t.session.resume();
        t.flush();
        expect(t.log.last, 'play b');
      });
    });

    test('an ad that is held back sends nothing before it is played', () {
      check((t) {
        t.open([
          adBreak([ad('a')]),
        ]);
        t.session
          ..start()
          ..pause();
        t.flush();
        final player = t.host.ads.last
          ..reportPlaying(true)
          ..reportPosition(s(1))
          ..reportEnded();
        t.elapse(60);
        expect(t.beacons, isEmpty);
        expect((t.session.state as AdPlaying).position, Duration.zero);
        expect((t.session.state as AdPlaying).paused, isTrue);
        t.session.resume();
        player.reportPosition(s(1));
        expect(t.beacons, ['a/impression', 'a/start']);
      });
    });

    test('changes the mind before the player has answered', () {
      check((t) {
        t.playing([ad('a')]);
        final player = t.host.ads.last..reportPosition(s(1));
        final slow = Completer<void>();
        player.pauseReply = slow.future;
        t.session
          ..pause()
          ..resume();
        t.flush();
        slow.complete();
        t.flush();
        expect((t.session.state as AdPlaying).paused, isFalse);
        expect(t.log.skip(2), [
          'play a',
          'a/impression',
          'a/start',
          'pause a',
          'play a',
        ]);
      });
    });

    test('pauses while the player is still about to play', () {
      check((t) {
        t.playing([ad('a')]);
        final player = t.host.ads.last..reportPosition(s(1));
        t.session.pause();
        t.flush();
        final starting = Completer<void>();
        player.playReply = starting.future;
        t.session
          ..resume()
          ..pause();
        // As a browser does with a play() that a pause() came after.
        starting.completeError(StateError('AbortError'));
        t.flush();
        t.elapse(60);
        expect((t.session.state as AdPlaying).paused, isTrue);
        expect(t.errors, isEmpty);
      });
    });

    test('goes on, and the player says "not playing" before it does', () {
      check((t) {
        t.playing([ad('a')]);
        final player = t.host.ads.last..reportPosition(s(1));
        t.session.pause();
        t.flush();
        t.session.resume();
        t.flush();
        player.reportPlaying(false);
        expect((t.session.state as AdPlaying).paused, isFalse);
        expect(t.beacons.skip(2), ['a/pause', 'a/resume']);
        t.elapse(9.9);
        expect(t.session.state, isA<AdPlaying>());
        t.elapse(0.2);
        expect(t.beacons.last, 'a/error405');
      });
    });

    test('goes on, and after that the player pauses itself', () {
      for (final advances in [true, false]) {
        check((t) {
          t.playing([ad('a')]);
          final player = t.host.ads.last..reportPosition(s(1));
          t.session.pause();
          t.flush();
          t.session.resume();
          t.flush();
          advances ? player.reportPosition(s(2)) : player.reportPlaying(true);
          player.reportPlaying(false);
          expect((t.session.state as AdPlaying).paused, isTrue);
        });
      }
    });

    test('goes on, and only the position says that it worked', () {
      check((t) {
        t.playing([ad('a')]);
        final player = t.host.ads.last..reportPosition(s(1));
        t.session.pause();
        t.flush();
        player.playReply = Completer<void>().future;
        t.session.resume();
        for (var second = 2; second <= 7; second++) {
          t.elapse(5);
          player.reportPosition(s(second));
        }
        expect((t.session.state as AdPlaying).paused, isFalse);
        expect(t.beacons, contains('a/resume'));
        expect(t.beacons, isNot(contains('a/error405')));
      });
    });

    test('pauses before there is an ad: it loads but does not start', () {
      for (final phase in ['resolving', 'loading']) {
        check((t) {
          final slow = Completer<void>();
          if (phase == 'loading') t.host.loadReply = (_) => slow.future;
          t.open([
            adBreak([ad('a', sequence: 1), ad('b', sequence: 2)]),
          ]);
          t.session.start();
          if (phase == 'loading') t.flush();
          t.session.pause();
          slow.complete();
          t.elapse(3600);
          expect(t.log, ['pauseContent', 'load a']);
          expect((t.session.state as AdPlaying).paused, isTrue);
          t.session.resume();
          t.flush();
          expect(t.log.last, 'play a');
          t.playToEnd();
          expect(t.log.last, 'play b');
          expect(t.beacons, isNot(contains('a/resume')));
        });
      }
    });

    test('a pause while the content is resumed holds no later ad', () {
      check((t) {
        t.host.resumeReply = t.host.held;
        t.open([
          adBreak([ad('a')]),
          adBreak([ad('b')], at: 'end'),
        ]);
        t.session.start();
        t.flush();
        t.playToEnd();
        t.session.pause();
        t.session.contentEnded();
        t.host.release();
        t.flush();
        expect(t.log.last, 'play b');
      });
    });

    test('changes the mind before there is an ad', () {
      check((t) {
        t.open([
          adBreak([ad('a')]),
        ]);
        t.session
          ..start()
          ..pause()
          ..resume();
        t.flush();
        expect(t.log.last, 'play a');
      });
    });

    test('a paused ad that breaks does not start the next one', () {
      check((t) {
        t.playing([ad('a', sequence: 1), ad('b', sequence: 2)]);
        t.host.ads.last.reportPosition(s(1));
        t.session.pause();
        t.flush();
        t.host.ads.last.reportError('the system took the decoder');
        t.elapse(3600);
        expect(t.log.last, 'load b');
        t.session.resume();
        t.elapse(10.1);
        expect(t.log, containsAllInOrder(['load b', 'play b', 'b/error405']));
      });
    });

    test('skips a paused ad, and the next one starts', () {
      check((t) {
        t.playing([ad('a', sequence: 1, skipAfter: 0), ad('b', sequence: 2)]);
        t.session.pause();
        t.flush();
        t.session.skip();
        t.flush();
        expect(t.log.last, 'play b');
      });
    });

    test('selects the ad', () {
      check((t) {
        t.playing([ad('a')]);
        t.session.click();
        expect(t.beacons, ['a/click']);
      });
    });

    test('does nothing without an ad', () {
      check((t) {
        t.open([]);
        t.session
          ..skip()
          ..pause()
          ..resume()
          ..click();
        t.flush();
        expect(t.log, isEmpty);
      });
    });
  });

  group('breaks', () {
    test('due at the same time play in turn, with the content stopped', () {
      check((t) {
        t.open([
          adBreak([ad('a')], at: 10, name: 'one'),
          adBreak([ad('b')], at: 10, name: 'two'),
        ]);
        t.session.start();
        t.session.contentPosition(s(9));
        t.session.contentPosition(s(10));
        t.flush();
        t.playToEnd();
        t.playToEnd();
        expect(t.log.where((entry) => !entry.contains(RegExp('^[ab]/'))), [
          'pauseContent',
          'one/breakStart',
          'load a',
          'play a',
          'dispose a',
          'one/breakEnd',
          'two/breakStart',
          'load b',
          'play b',
          'dispose b',
          'two/breakEnd',
          'resumeContent',
        ]);
      });
    });

    test('one that becomes due while another is resolved waits', () {
      check((t) {
        t.open([
          tagBreak('slow', at: 10, name: 'one'),
          adBreak([ad('b')], at: 12),
        ]);
        t.session.start();
        t.session.contentPosition(s(9));
        t.session.contentPosition(s(10));
        t.elapse(2);
        t.session.contentPosition(s(12));
        t.elapse(2);
        expect(t.log, isEmpty);
        t.elapse(7);
        expect(t.log, ['one/error301', 'pauseContent', 'load b', 'play b']);
      });
    });

    test('content reports during an ad change nothing', () {
      check((t) {
        t.open([
          adBreak([ad('a')], at: 10),
          adBreak([ad('b')], at: 20),
          adBreak([ad('c')], at: 'end'),
        ]);
        t.session.start();
        t.session.contentPosition(s(9));
        t.session.contentPosition(s(10));
        t.flush();
        t.session
          ..contentPosition(Duration.zero)
          ..contentPosition(s(500))
          ..contentSeek(Duration.zero, s(500));
        final ended = t.follow(t.session.contentEnded());
        t.flush();
        expect(ended.value, isFalse);
        t.playToEnd();
        expect(t.log.last, 'resumeContent');
        t.session.contentPosition(s(11));
        t.flush();
        expect(t.log.last, 'resumeContent');
        t.session.contentPosition(s(20));
        t.flush();
        expect(t.log.last, 'play b');
      });
    });

    test('a post-roll stops the content and does not resume it', () {
      check((t) {
        t.open([
          adBreak([ad('a')], at: 'end'),
        ]);
        t.session.start();
        t.session.contentPosition(s(100));
        final done = t.follow(t.session.contentEnded());
        t.flush();
        expect(done.value, isNull);
        t.playToEnd();
        expect(done.value, isTrue);
        expect(t.log.first, 'pauseContent');
        expect(t.log.last, 'dispose a');
        expect(t.session.state, isA<NoAd>());
      });
    });

    group('the viewer goes back while a post-roll is looked for', () {
      void run({required String page, required void Function(Bench t) then}) {
        check((t) {
          final reply = Completer<void>();
          t.open([tagBreak('late', at: 'end')], lateReply: reply.future);
          t.pages['late'] = page;
          t.session.start();
          t.session.contentPosition(s(100));
          final done = t.follow(t.session.contentEnded());
          t.elapse(1);
          t.session.contentSeek(s(100), s(10));
          reply.complete();
          t.flush();
          then(t);
          expect(done.value, isFalse, reason: 'the video is not over');
          // At the next end it is.
          t.session.contentPosition(s(100));
          final again = t.follow(t.session.contentEnded());
          t.flush();
          expect(again.value, isTrue);
        });
      }

      test('and there is none', () {
        run(page: '<VAST version="4.2"/>', then: (t) => expect(t.log, isEmpty));
      });

      test('and it plays', () {
        run(
          page:
              '<VAST version="4.2"><Ad id="a"><InLine><Creatives><Creative>'
              '<Linear><Duration>00:00:08</Duration><MediaFiles>'
              '<MediaFile type="video/mp4">https://cdn.example.com/a</MediaFile>'
              '</MediaFiles></Linear></Creative></Creatives></InLine></Ad></VAST>',
          then: (t) {
            expect(t.log.last, 'play a');
            t.playToEnd();
            expect(t.log.last, 'resumeContent');
          },
        );
      });
    });

    test('content that ends during a late mid-roll is not resumed', () {
      check((t) {
        t.open([
          tagBreak('slow', at: 99),
          adBreak([ad('b')], at: 'end'),
        ]);
        t.session.start();
        t.session.contentPosition(s(98));
        t.session.contentPosition(s(99));
        t.elapse(1);
        final done = t.follow(t.session.contentEnded());
        // A player that goes back to its start by itself.
        t.session.contentPosition(Duration.zero);
        t.elapse(10);
        t.playToEnd();
        expect(done.value, isTrue);
        expect(t.log, isNot(contains('resumeContent')));
      });
    });

    test('content that ends while it is resumed still gets its post-roll', () {
      check((t) {
        final slow = Completer<void>();
        t.host.resumeReply = () => slow.future;
        t.open([
          adBreak([ad('a')], at: 99),
          adBreak([ad('b')], at: 'end'),
        ]);
        t.session.start();
        t.session.contentPosition(s(98));
        t.session.contentPosition(s(99));
        t.flush();
        t.playToEnd();
        final done = t.follow(t.session.contentEnded());
        slow.complete();
        t.flush();
        expect(t.log.last, 'play b');
        t.playToEnd();
        expect(done.value, isTrue);
        expect(t.count('resumeContent'), 1);
      });
    });

    test('content that plays again after its end is resumed', () {
      for (final reportsSeek in [true, false]) {
        check((t) {
          t.open([
            adBreak([ad('a')], at: 50),
          ]);
          t.session.start();
          t.session.contentPosition(s(20));
          t.session.contentEnded();
          t.flush();
          if (reportsSeek) t.session.contentSeek(s(20), s(10));
          t.session.contentPosition(s(10));
          t.session.contentPosition(s(50));
          t.flush();
          t.playToEnd();
          expect(t.log.last, 'resumeContent');
        });
      }
    });

    test('a last position after the end plays nothing', () {
      check((t) {
        t.open([
          adBreak([ad('a')], at: 100),
        ]);
        t.session.start();
        t.session.contentPosition(s(99));
        final done = t.follow(t.session.contentEnded());
        t.flush();
        expect(done.value, isTrue);
        for (final position in [99.7, 100, 100, 100.3]) {
          t.session.contentPosition(s(position));
          t.flush();
        }
        expect(t.log, isEmpty);
        // The viewer watches the end again.
        t.session.contentPosition(s(90));
        t.session.contentPosition(s(100));
        t.flush();
        t.playToEnd();
        expect(t.log.last, 'resumeContent');
      });
    });

    test('a seek just before the end brings no break after it', () {
      check((t) {
        t.host.pauseReply = t.host.held;
        t.open([
          adBreak([ad('a')], at: 10),
          adBreak([ad('b')], at: 60),
        ]);
        t.session.start();
        t.session.contentPosition(s(9));
        t.session.contentPosition(s(10));
        t.flush();
        t.session.contentSeek(s(10), s(99));
        final done = t.follow(t.session.contentEnded());
        t.elapse(5.1);
        expect(t.log, ['pauseContent']);
        expect(done.value, isTrue);
      });
    });

    test('content that is played again from a later point is resumed', () {
      for (final seeks in [true, false]) {
        check((t) {
          t.open([
            adBreak([ad('a')], at: 50),
          ]);
          t.session.start();
          t.session.contentPosition(s(20));
          t.session.contentEnded();
          t.flush();
          if (seeks) {
            t.session.contentSeek(s(20), s(60));
          } else {
            t.session.contentPosition(s(30));
            t.session.contentPosition(s(50));
          }
          t.flush();
          t.playToEnd();
          expect(t.log.last, 'resumeContent');
        });
      }
    });

    test('a seek while the content is stopped or resumed is not lost', () {
      for (final phase in ['pausing', 'resuming']) {
        check((t) {
          t.open([
            for (final (index, name) in ['a', 'b', 'c', 'd'].indexed)
              adBreak([ad(name)], at: (index + 1) * 10),
          ]);
          t.session.start();
          t.session.contentPosition(s(9));
          if (phase == 'pausing') {
            t.host.pauseReply = t.host.held;
          } else {
            t.host.resumeReply = t.host.held;
          }
          t.session.contentPosition(s(10));
          t.flush();
          if (phase == 'resuming') t.playToEnd();
          t.session
            ..contentSeek(s(10), s(45))
            ..contentSeek(s(45), s(35));
          t.host
            ..pauseReply = null
            ..resumeReply = null
            ..release();
          t.flush();
          if (phase == 'pausing') t.playToEnd();
          t.session.contentPosition(s(35));
          t.flush();
          expect(t.host.ads.map((ad) => ad.name), ['a', 'c']);
          t.playToEnd();
          t.session.contentPosition(s(36));
          t.flush();
          expect(t.host.ads, hasLength(2));
          t.session.contentPosition(s(40));
          t.flush();
          expect(t.host.ads.last.name, 'd');
        });
      }
    });

    test('resume in the middle: the pre-roll, then the last mid-roll', () {
      check((t) {
        t.open([
          adBreak([ad('pre')]),
          adBreak([ad('a')], at: '10%'),
          adBreak([ad('b')], at: 20),
          adBreak([ad('c')], at: 40),
        ]);
        t.session.contentDuration = s(100);
        final done = t.follow(t.session.start(at: s(30)));
        t.flush();
        t.playToEnd();
        t.playToEnd();
        expect(t.host.ads.map((ad) => ad.name), ['pre', 'b']);
        expect(done.value, isTrue);
        t.session.contentPosition(s(30));
        t.session.contentPosition(s(40));
        t.flush();
        expect(t.host.ads.last.name, 'c');
      });
    });

    test('a seek plays the last break, or all of them', () {
      for (final policy in SeekPolicy.values) {
        check((t) {
          t.open([
            adBreak([ad('a')], at: 10),
            adBreak([ad('b')], at: 20),
          ], seekPolicy: policy);
          t.session.start();
          t.session.contentPosition(s(1));
          t.session.contentSeek(s(1), s(30));
          t.flush();
          while (t.session.state is AdPlaying) {
            t.playToEnd();
          }
          t.session.contentSeek(s(30), s(5));
          t.session.contentSeek(s(5), s(30));
          t.flush();
          expect(
            t.host.ads.map((ad) => ad.name),
            policy == SeekPolicy.playAll ? ['a', 'b'] : ['b'],
          );
        });
      }
    });

    test('a newer seek replaces the breaks of an earlier one', () {
      for (final policy in SeekPolicy.values) {
        check((t) {
          t.open([
            tagBreak('slow', at: 10),
            for (final (index, name) in ['b', 'c', 'd'].indexed)
              adBreak([ad(name)], at: (index + 2) * 10),
          ], seekPolicy: policy);
          t.session.start();
          t.session.contentPosition(s(9));
          t.session.contentPosition(s(10));
          t.elapse(1);
          t.session
            ..contentSeek(s(10), s(25))
            ..contentSeek(s(25), s(35))
            // Passes no break, so the last one stays.
            ..contentSeek(s(35), s(37))
            ..contentSeek(s(37), s(12));
          t.elapse(10);
          while (t.session.state is AdPlaying) {
            t.playToEnd();
          }
          expect(
            t.host.ads.map((ad) => ad.name),
            policy == SeekPolicy.playLast ? ['c'] : ['b', 'c'],
          );
        });
      }
    });

    test('also when the newer one was held while the content stops', () {
      check((t) {
        final stops = Completer<void>();
        t.host.pauseReply = () => stops.future;
        t.open([
          for (final (index, name) in ['a', 'b', 'c'].indexed)
            adBreak([ad(name)], at: (index + 1) * 10),
        ]);
        t.session.start();
        t.session.contentPosition(s(9));
        t.session.contentPosition(s(10));
        t.session.contentSeek(s(10), s(25));
        t.flush();
        expect(t.log, ['pauseContent']);
        t.session.contentSeek(s(25), s(35));
        t.host.pauseReply = null;
        stops.completeError(StateError('host'));
        t.flush();
        t.playToEnd();
        expect(t.host.ads.map((ad) => ad.name), ['c']);
      });
    });

    test('a seek does not replace breaks that playback reached', () {
      check((t) {
        t.open([
          tagBreak('slow', at: 10),
          adBreak([ad('b')], at: 12),
          adBreak([ad('c')], at: 30),
        ]);
        t.session.start();
        t.session.contentPosition(s(9));
        t.session.contentPosition(s(10));
        t.session.contentPosition(s(12));
        t.session.contentSeek(s(12), s(35));
        t.elapse(10.1);
        t.playToEnd();
        t.playToEnd();
        expect(t.host.ads.map((ad) => ad.name), ['b', 'c']);
      });
    });

    test('fills in the content position', () {
      check((t) {
        t.open([
          adBreak([ad('a')], at: 10, name: 'mid?p=[CONTENTPLAYHEAD]&e='),
        ]);
        t.session.start();
        t.session.contentPosition(s(9));
        t.session.contentPosition(s(10));
        t.flush();
        expect(t.urls.first.queryParameters['p'], '00:00:10.000');
      });
    });

    test('those that cannot be played are listed', () {
      check((t) {
        t.open([
          AdBreak(
            offset: const AdBreakPosition(1),
            source: InlineVastSource(VastDocument(ads: [ad('a')])),
          ),
        ]);
        expect(t.session.unscheduled, hasLength(1));
      });
    });
  });

  group('the error URLs of the default resolver', () {
    const wrapper =
        '<VAST version="4.2"><Ad><Wrapper>'
        '<VASTAdTagURI>https://ads.example.com/next</VASTAdTagURI>'
        '<Error>https://t.example.com/w/error[ERRORCODE]</Error>'
        '</Wrapper></Ad></VAST>';

    void run(void Function(Bench t, Completer<String> next) body) => check((t) {
      final next = Completer<String>();
      final client = MockClient((request) async {
        final isFirst = request.url.path == '/tag';
        return http.Response(isFirst ? wrapper : await next.future, 200);
      });
      http.runWithClient(() {
        t.open(
          [tagBreak('tag', name: 'pre')],
          limits: const AdLimits(resolve: Duration(seconds: 3)),
          usesDefaultResolver: true,
        );
        t.session.start();
        t.elapse(1);
        body(t, next);
      }, () => client);
    });

    test('are sent with ping', () {
      run((t, next) {
        next.complete('<VAST version="4.2"/>');
        t.flush();
        expect(t.log, ['w/error303', 'pre/error303']);
      });
    });

    test('are not sent after dispose or abandonBreak', () {
      for (final stop in [
        (AdSession session) => session.dispose(),
        (AdSession session) => session.abandonBreak(),
      ]) {
        run((t, next) {
          stop(t.session);
          next.complete('<VAST version="4.2"/>');
          t.elapse(60);
          expect(t.log, isEmpty);
        });
      }
    });

    test('are not sent after the time limit', () {
      run((t, next) {
        t.elapse(2.1);
        expect(t.log, ['pre/error301']);
        next.complete('<VAST version="4.2"/>');
        t.elapse(60);
        expect(t.log, ['pre/error301']);
      });
    });
  });

  group('dispose', () {
    void expectSilence(Bench t, {required int disposals}) {
      final before = [...t.log];
      final states = t.states.length;
      final errors = t.errors.length;
      final done = t.follow(t.session.dispose());
      t.session.dispose();
      t.host.release();
      for (final ad in t.host.ads) {
        ad
          ..reportPosition(s(4))
          ..reportPlaying(false)
          ..reportEnded()
          ..reportError('late');
      }
      t.session
        ..contentPosition(s(1000))
        ..contentSeek(Duration.zero, s(2000))
        ..skip()
        ..pause()
        ..resume()
        ..click();
      t.session.contentEnded();
      t.session.start();
      t.elapse(100);
      expect(done.value, isTrue);
      expect(t.log.skip(before.length), [
        for (var i = 0; i < disposals; i++) 'dispose a',
      ]);
      expect(t.states, hasLength(states));
      expect(t.errors, hasLength(errors));
      expect(t.session.state, isA<NoAd>());
    }

    test('while a break is resolved', () {
      check((t) {
        t.open([tagBreak('slow')]);
        final started = t.follow(t.session.start());
        t.elapse(1);
        expectSilence(t, disposals: 0);
        expect(started.value, isFalse);
      });
    });

    test('while the content is paused', () {
      check((t) {
        t.host.pauseReply = t.host.held;
        t.open([
          adBreak([ad('a')]),
        ]);
        t.session.start();
        t.flush();
        expect(t.log, ['pauseContent']);
        expectSilence(t, disposals: 0);
      });
    });

    test('while an ad is loaded', () {
      check((t) {
        t.host.loadReply = (_) => t.host.held();
        t.open([
          adBreak([ad('a')]),
        ]);
        t.session.start();
        t.flush();
        expect(t.log.last, 'load a');
        expectSilence(t, disposals: 1);
      });
    });

    test('in any moment just after an ad is loaded', () {
      for (var steps = 0; steps < 12; steps++) {
        check((t) {
          final reply = Completer<void>();
          t.host.loadReply = (_) => reply.future;
          t.open([
            adBreak([ad('a')]),
          ]);
          t.session.start();
          t.flush();
          void disposeAfter(int steps) => steps == 0
              ? t.session.dispose()
              : scheduleMicrotask(() => disposeAfter(steps - 1));
          reply.complete();
          disposeAfter(steps);
          t.elapse(100);
          expect(t.host.ads.single.disposals, 1);
          expect(t.beacons, isEmpty);
          expect(t.errors, isEmpty);
          expect(t.log.last, 'dispose a');
        });
      }
    });

    test('while an ad plays', () {
      check((t) {
        t.playing([ad('a')]);
        t.host.ads.last.reportPosition(s(1));
        t.flush();
        t.session.dispose();
        expect(t.log.last, 'dispose a', reason: 'at once');
        t.log.removeLast();
        expectSilence(t, disposals: 0);
      });
    });

    test('while the content is resumed', () {
      check((t) {
        t.host.resumeReply = t.host.held;
        t.playing([ad('a')]);
        t.playToEnd();
        expect(t.log.last, 'resumeContent');
        expectSilence(t, disposals: 0);
      });
    });

    test('of an ad that fails to go is not reported', () {
      check((t) {
        t.playing([ad('a')]);
        t.host.ads.last.disposeReply = () => Future.error(StateError('host'));
        final done = t.follow(t.session.dispose());
        t.flush();
        expect(done.value, isTrue);
        expect(t.errors, isEmpty);
      });
    });

    test('from a beacon, a state and an error', () {
      check((t) {
        t.playing([ad('a')]);
        t.onBeacon = (name) {
          if (name == 'a/start') t.session.dispose();
        };
        t.host.ads.last.reportPosition(s(1));
        t.flush();
        expect(t.log.skip(3), ['a/impression', 'a/start', 'dispose a']);
      });
      check((t) {
        t.open([
          adBreak([ad('a')], at: 10),
        ]);
        t.session.states.listen((_) => t.session.dispose());
        t.session.start();
        t.session.contentPosition(s(9));
        t.session.contentPosition(s(10));
        t.flush();
        expect(t.log, ['pauseContent']);
        expect(t.states, hasLength(1));
      });
      check((t) {
        t.host.onLoad = (_) => throw StateError('no');
        t.open([
          adBreak([ad('a', sequence: 1), ad('b', sequence: 2)]),
        ], onError: (_, _) => t.session.dispose());
        t.session.start();
        t.flush();
        expect(t.log, ['pauseContent', 'load a', 'a/error405']);
      });
    });
  });

  group('abandonBreak', () {
    test('ends the break without beacons or resumeContent', () {
      check((t) {
        t.open([
          adBreak([ad('a', sequence: 1), ad('b', sequence: 2)], name: 'one'),
          adBreak([ad('c')], name: 'two'),
          adBreak([ad('d')], at: 60),
        ]);
        final started = t.follow(t.session.start());
        t.flush();
        t.host.ads.last.reportPosition(s(1));
        t.log.clear();
        final done = t.follow(t.session.abandonBreak());
        expect(t.session.state, isA<NoAd>());
        t.elapse(100);
        expect(done.value, isTrue);
        expect(started.value, isFalse);
        expect(t.log, ['dispose a']);
        expect(t.states.last, isA<NoAd>());

        // The viewer is back, and the app has started the content.
        t.session.contentPosition(s(1));
        t.session.contentPosition(s(60));
        t.flush();
        expect(t.log, ['dispose a', 'pauseContent', 'load d', 'play d']);
        t.playToEnd();
        expect(t.log.last, 'resumeContent');
      });
    });

    test('the next ad waits until the abandoned one is gone', () {
      check((t) {
        t.host.onLoad = (ad) => ad.disposeReply = t.host.held;
        t.open([
          adBreak([ad('a')]),
          adBreak([ad('b')], at: 60),
        ]);
        t.session.start();
        t.flush();
        final done = t.follow(t.session.abandonBreak());
        t.session.contentPosition(s(1));
        t.session.contentPosition(s(60));
        t.elapse(1);
        expect(done.value, isNull);
        expect(t.log.last, 'pauseContent');
        t.host.release();
        t.flush();
        expect(done.value, isTrue);
        expect(t.log.last, 'play b');
      });
    });

    test('and a new break at once, in any moment as a break ends', () {
      for (final resumes in [true, false]) {
        for (var steps = 0; steps < 16; steps++) {
          check((t) {
            final reply = Completer<void>();
            if (resumes) t.host.resumeReply = () => reply.future;
            t.open([
              adBreak([ad('a')]),
              adBreak([ad('b')], at: 60),
              adBreak([ad('c')], at: 60),
            ]);
            t.session.start();
            t.flush();
            void abandonAfter(int steps) {
              if (steps > 0) {
                return scheduleMicrotask(() => abandonAfter(steps - 1));
              }
              t.session.abandonBreak();
              t.session.contentPosition(s(1));
              t.session.contentPosition(s(60));
            }

            if (resumes) {
              t.playToEnd();
              reply.complete();
            } else {
              t.host.ads.last.reportEnded();
            }
            abandonAfter(steps);
            t.flush();
            t.host.resumeReply = null;
            t.playToEnd();
            t.playToEnd();
            expect(t.host.ads.map((ad) => ad.name), ['a', 'b', 'c']);
            expect(t.host.ads.map((ad) => ad.disposals), [1, 1, 1]);
            expect(t.log.last, 'resumeContent');
            expect(t.session.state, isA<NoAd>());
          });
        }
      }
    });

    test('in every other phase', () {
      check((t) {
        t.host
          ..pauseReply = t.host.held
          ..loadReply = (_) => t.host.held();
        t.open([
          tagBreak('slow'),
          for (var i = 1; i <= 3; i++) adBreak([ad('a')], at: i * 10),
        ]);
        t.session.start();
        t.flush();
        t.session.abandonBreak();
        t.elapse(30);
        expect(t.log, isEmpty);

        t.session.contentPosition(s(1));
        t.session.contentPosition(s(10));
        t.flush();
        t.session.abandonBreak();
        t.elapse(30);
        expect(t.log, ['pauseContent']);

        t.host.pauseReply = null;
        t.session.contentPosition(s(20));
        t.flush();
        t.session.abandonBreak();
        t.elapse(30);
        expect(t.log.skip(1), ['pauseContent', 'load a']);
        t.host.release();
        t.flush();
        expect(t.log.last, 'dispose a');

        t.host
          ..loadReply = null
          ..resumeReply = t.host.held;
        t.session.contentPosition(s(30));
        t.flush();
        t.playToEnd();
        t.session.abandonBreak();
        t.elapse(30);
        expect(t.log.last, 'resumeContent');
        expect(t.errors, isEmpty);
      });
    });

    test('drops the breaks of a seek that was kept', () {
      check((t) {
        t.host.resumeReply = t.host.held;
        t.open([
          adBreak([ad('a')]),
          adBreak([ad('b')], at: 30),
          adBreak([ad('c')], at: 60),
        ]);
        t.session.start();
        t.flush();
        t.playToEnd();
        t.session.contentSeek(Duration.zero, s(45));
        t.session.abandonBreak();
        t.session.contentPosition(s(45));
        t.flush();
        expect(t.host.ads, hasLength(1));
        t.session.contentPosition(s(60));
        t.flush();
        expect(t.log.last, 'play c');
      });
    });

    test('without a break it does nothing', () {
      check((t) {
        t.open([]);
        final done = t.follow(t.session.abandonBreak());
        t.flush();
        expect(done.value, isTrue);
        expect(t.states, isEmpty);
      });
    });
  });
}

/// Runs [body] on a fake clock.
void check(void Function(Bench t) body) =>
    fakeAsync((async) => body(Bench(async)));
