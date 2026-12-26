/// A fake player and a bench for the tests of `AdSession`.
library;

import 'dart:async';

import 'package:astraplay_vast/astraplay_vast.dart';
import 'package:fake_async/fake_async.dart';

Duration s(num seconds) => Duration(milliseconds: (seconds * 1000).round());

const _events = [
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

VastInLine ad(
  String name, {
  int? sequence,
  int? seconds = 8,
  int? skipAfter,
  String type = 'video/mp4',
  String? page,
}) => VastInLine(
  id: name,
  sequence: sequence,
  impressionUrls: ['https://t.example.com/$name/impression'],
  errorUrls: ['https://t.example.com/$name/error[ERRORCODE]'],
  creatives: [
    VastLinear(
      duration: seconds == null ? null : s(seconds),
      skipOffset: skipAfter == null ? null : VastTimeOffset(s(skipAfter)),
      mediaFiles: [
        VastMediaFile(url: 'https://cdn.example.com/$name', type: type),
      ],
      trackingEvents: [
        for (final event in _events)
          VastTracking(event: event, url: 'https://t.example.com/$name/$event'),
      ],
      clickThroughUrl: page,
      clickTrackingUrls: ['https://t.example.com/$name/click'],
    ),
  ],
);

List<VastTracking> breakEvents(String name) => [
  for (final event in ['breakStart', 'breakEnd'])
    VastTracking(event: event, url: 'https://t.example.com/$name/$event'),
  VastTracking(
    event: 'error',
    url: 'https://t.example.com/$name/error[ERROR_CODE]',
  ),
];

/// [at] is a number of seconds, `end` or `n%`.
AdBreakOffset _offset(Object? at) => switch (at) {
  null => const AdBreakStart(),
  'end' => const AdBreakEnd(),
  final num seconds => AdBreakTime(s(seconds)),
  final String percent => AdBreakPercentage(
    double.parse(percent.replaceAll('%', '')),
  ),
  _ => throw ArgumentError.value(at),
};

AdBreak adBreak(List<VastAd> ads, {Object? at, String? name}) => AdBreak(
  offset: _offset(at),
  source: InlineVastSource(VastDocument(ads: ads)),
  trackingEvents: name == null ? const [] : breakEvents(name),
);

AdBreak tagBreak(String page, {Object? at, String? name}) => AdBreak(
  offset: _offset(at),
  source: AdTagSource('https://ads.example.com/$page'),
  trackingEvents: name == null ? const [] : breakEvents(name),
);

/// A player whose answers the test decides. Without a decision it answers at
/// once.
final class FakeHost extends AdPlayerHost {
  FakeHost(this.log);

  final List<String> log;

  /// Every ad that was made, in order.
  final ads = <FakePlayback>[];

  Future<void> Function()? pauseReply;
  Future<void> Function()? resumeReply;

  /// What to wait for before the ad with a name is made.
  Future<void>? Function(String name)? loadReply;

  /// Called with each new ad. The load fails if it throws.
  void Function(FakePlayback ad)? onLoad;

  final _held = <Completer<void>>[];

  /// An answer that comes with [release].
  Future<void> held() {
    final reply = Completer<void>();
    _held.add(reply);
    return reply.future;
  }

  void release() {
    for (final reply in _held) {
      if (!reply.isCompleted) reply.complete();
    }
  }

  @override
  Future<void> pauseContent() {
    log.add('pauseContent');
    return pauseReply?.call() ?? Future.value();
  }

  @override
  Future<void> resumeContent() {
    log.add('resumeContent');
    return resumeReply?.call() ?? Future.value();
  }

  @override
  Future<AdPlayback> loadAd(Uri url, VastMediaFile file) async {
    final name = url.pathSegments.last;
    log.add('load $name');
    await loadReply?.call(name);
    final ad = FakePlayback(url, name, log);
    onLoad?.call(ad);
    ads.add(ad);
    return ad;
  }
}

final class FakePlayback extends AdPlayback {
  FakePlayback(this.url, this.name, this.log);

  final Uri url;
  final String name;
  final List<String> log;

  @override
  Duration? duration;

  bool playFails = false;
  Future<void>? playReply;
  Future<void>? pauseReply;
  Future<void> Function()? disposeReply;
  int disposals = 0;

  @override
  Future<void> play() async {
    log.add('play $name');
    if (playFails) throw StateError('play');
    await playReply;
  }

  @override
  Future<void> pause() async {
    log.add('pause $name');
    await pauseReply;
  }

  @override
  Future<void> dispose() async {
    disposals++;
    log.add('dispose $name');
    await disposeReply?.call();
  }
}

/// The value of a future, once it has one. `true` for a `Future<void>`.
class Followed {
  bool? value;
}

/// A session with a fake player, a fake ad server and a fake clock.
class Bench {
  Bench(this.async);

  final FakeAsync async;

  /// The calls of the player and the beacons, in order.
  final log = <String>[];

  /// The beacons as they were requested.
  final urls = <Uri>[];
  final states = <AdState>[];
  final errors = <Object>[];

  /// What the ad server gives, by path. It never answers for another path.
  final pages = <String, String>{};
  final requests = <Uri>[];

  void Function(String name)? onBeacon;

  late final host = FakeHost(log);
  late final AdSession session;

  List<String> get beacons => [
    for (final entry in log)
      if (entry.contains('/')) entry,
  ];

  int count(String entry) => log.where((e) => e == entry).length;

  void open(
    List<AdBreak> breaks, {
    AdLimits limits = const AdLimits(),
    SeekPolicy seekPolicy = SeekPolicy.playLast,
    VastMediaFile? Function(List<VastMediaFile> files) selectFile =
        selectMediaFile,
    void Function(Object error, StackTrace stackTrace)? onError,
    DateTime Function()? clock,
    bool usesDefaultResolver = false,
    Future<void>? lateReply,
  }) {
    session = AdSession(
      host: host,
      breaks: breaks,
      limits: limits,
      seekPolicy: seekPolicy,
      selectFile: selectFile,
      resolver: usesDefaultResolver
          ? null
          : VastResolver(
              // Longer than the limits of the session, so that those are tested.
              timeout: const Duration(minutes: 1),
              fetch: (url) async {
                requests.add(url);
                await lateReply;
                final page = pages[url.pathSegments.last];
                return page == null
                    ? Completer<String>().future
                    : Future.value(page);
              },
            ),
      ping: (url) {
        final name = url.path.substring(1);
        urls.add(url);
        log.add(name);
        onBeacon?.call(name);
      },
      clock: clock ?? () => DateTime.utc(2026, 1, 2, 3, 4, 5),
      onError: onError ?? (error, _) => errors.add(error),
    );
    session.states.listen(states.add);
  }

  /// Opens a pre-roll and plays it up to its first ad.
  void playing(List<VastAd> ads) {
    open([adBreak(ads)]);
    session.start();
    flush();
  }

  Followed follow(Future<Object?> future) {
    final followed = Followed();
    future.then((value) => followed.value = value is bool ? value : true);
    return followed;
  }

  void flush() => async.flushMicrotasks();

  void elapse(num seconds) => async.elapse(s(seconds));

  /// Plays the ad that is on the screen to its end.
  void playToEnd() {
    final ad = host.ads.lastWhere((ad) => ad.disposals == 0);
    for (var second = 1; second <= 8; second++) {
      ad.reportPosition(s(second));
    }
    ad.reportEnded();
    flush();
  }
}
