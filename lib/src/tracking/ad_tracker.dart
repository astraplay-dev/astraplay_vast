import 'dart:math';

import '../beacons.dart';
import '../vast/model.dart';
import '../vast/offset.dart';
import '../vast/resolver.dart';

/// The tracking events that mark a quarter of the ad each, in order.
const _quartiles = ['firstQuartile', 'midpoint', 'thirdQuartile'];

/// How close to the end of the ad a pause is taken for the end itself.
const _endOfAd = Duration(milliseconds: 500);

/// Sends the beacons of one ad as it plays. Create one tracker for each time an
/// ad is played, before its media file is loaded, and use it to the end.
///
/// The player tells it what happens. It has no timers and plays nothing.
///
/// The impression, `creativeView`, `start`, the quartiles, `complete`, `skip`
/// and the error URLs are sent at most once. Each `progress` entry is sent once.
/// Nothing is sent after [onComplete], [onSkip] or [onError].
///
/// Beacons are not waited for. A URL that does not parse once its macros are
/// replaced is left out.
final class AdTracker {
  /// Creates a tracker for [ad].
  ///
  /// [ping] requests a beacon. The default is an HTTP GET that does not read
  /// the answer and is given up after 5 seconds. At most 6 of these run at the
  /// same time, for all trackers together; the rest wait. A [ping] of your own
  /// must enforce its own limits.
  ///
  /// [clock] and [random] give `[TIMESTAMP]` and `[CACHEBUSTING]`.
  /// [contentPlayhead] gives the position in the content for
  /// `[CONTENTPLAYHEAD]`. It is asked only for a URL with that macro; if it
  /// returns `null` or throws, the value is `-1`. [playerDuration] and
  /// [assetUrl] can also be set later.
  AdTracker(
    this.ad, {
    BeaconSender? ping,
    DateTime Function()? clock,
    Random? random,
    Duration? Function()? contentPlayhead,
    this.playerDuration,
    this.assetUrl,
  }) : _beacons = Beacons(
         ping: ping,
         clock: clock,
         random: random,
         contentPlayhead: contentPlayhead,
       );

  /// The ad being tracked.
  final ResolvedAd ad;

  /// The URL of the media file being played, for `[ASSETURI]`.
  String? assetUrl;

  /// The length of the ad as the player reports it. It is used only when the
  /// VAST response has none: see [duration].
  ///
  /// Set it as soon as the player knows it, also during playback. What it shows
  /// to be reached already is sent at the next [onPosition].
  Duration? playerDuration;

  final Beacons _beacons;

  Duration _position = Duration.zero;
  bool _started = false;
  bool _ended = false;
  bool _paused = false;
  bool _muted = false;
  int _quartilesSent = 0;

  /// The `progress` entries already sent, by their place in the creative.
  final _progressSent = <int>{};

  /// The creative that is tracked: the first one with media files, or else the
  /// first one. `null` if the ad has none. Play a file of this creative.
  late final VastLinear? creative =
      ad.creatives.where((c) => c.mediaFiles.isNotEmpty).firstOrNull ??
      ad.creatives.firstOrNull;

  /// The length of the ad that is used: that of [creative], or else
  /// [playerDuration]. `null` if neither is above zero.
  Duration? get duration =>
      _positive(creative?.duration) ?? _positive(playerDuration);

  /// Call it as the ad plays. The first position above zero sends the
  /// impression, `creativeView` and `start`. Quartiles and `progress` entries
  /// passed since the last call are sent in the order of their times. A
  /// position that goes back sends nothing again.
  void onPosition(Duration position) {
    if (_ended) return;
    _position = position.isNegative ? Duration.zero : position;
    if (!_started && _position == Duration.zero) return;
    _start();
    _send(_reached(_position));
  }

  /// Call it when the ad has played to its end. It first sends what was not
  /// sent yet: the impression, `creativeView`, `start`, the quartiles, and the
  /// `progress` entries within the [duration].
  void onComplete() {
    if (_ended) return;
    _ended = true;
    final length = duration;
    if (length != null && _position < length) _position = length;
    _start();
    if (length != null) {
      _send(_reached(length));
    } else {
      // Without a length, only the end tells that the quarters were passed.
      final missing = _quartiles.skip(_quartilesSent).toList();
      _quartilesSent = _quartiles.length;
      _send([for (final event in missing) ..._urls(event)]);
    }
    _send(_urls('complete'));
  }

  /// Call it when the viewer skips the ad. Before playback began it sends
  /// nothing, and nothing is sent later.
  void onSkip() {
    if (_ended) return;
    _ended = true;
    if (_started) _send(_urls('skip'));
  }

  /// Call it when the viewer or the app pauses the ad. It sends nothing before
  /// playback began or when already paused. It also sends nothing when the
  /// position is within 500 ms of the [duration], before or after it: players
  /// pause as a video ends, and declared durations are rounded.
  void onPause() {
    final length = duration;
    if (_ended || !_started || _paused) return;
    if (length != null && (_position - length).abs() <= _endOfAd) return;
    _paused = true;
    _send(_urls('pause'));
  }

  /// Call it when playback goes on. It sends only after a pause.
  void onResume() {
    if (_ended || !_paused) return;
    _paused = false;
    _send(_urls('resume'));
  }

  /// Call it when the sound is turned off. Before playback began it sends
  /// nothing yet: `mute` then follows `start`, unless [onUnmute] comes first.
  void onMute() {
    if (_ended || _muted) return;
    _muted = true;
    if (_started) _send(_urls('mute'));
  }

  /// Call it when the sound is turned on again.
  void onUnmute() {
    if (_ended || !_muted) return;
    _muted = false;
    if (_started) _send(_urls('unmute'));
  }

  /// Call it each time the viewer selects the ad. It sends the click tracking
  /// URLs. To open the page, use `clickThroughUrl` of [creative].
  void onClick() {
    if (_ended) return;
    _send(creative?.clickTrackingUrls ?? const []);
  }

  /// Call it when the ad cannot be played, with the VAST error [code], such as
  /// 400 (playback problem), 403 (no playable media file) or 405.
  void onError(int code) {
    if (_ended) return;
    _ended = true;
    _send(ad.errorUrls, errorCode: code);
  }

  /// Whether the viewer may skip at [position].
  bool canSkip(Duration position) => skipRemaining(position) == Duration.zero;

  /// How long from [position] until the viewer may skip. `null` if the ad
  /// cannot be skipped, or its skip offset is a percentage and the [duration]
  /// is not known.
  Duration? skipRemaining(Duration position) {
    final length = duration;
    final at = switch (creative?.skipOffset) {
      null => null,
      VastTimeOffset(:final time) => time,
      final VastPercentOffset percent =>
        length == null ? null : percent.resolve(length),
    };
    if (at == null) return null;
    final left = at - (position.isNegative ? Duration.zero : position);
    return left.isNegative ? Duration.zero : left;
  }

  void _start() {
    if (_started) return;
    _started = true;
    _send([
      ...ad.impressionUrls,
      ..._urls('creativeView'),
      ..._urls('start'),
      if (_muted) ..._urls('mute'),
    ]);
  }

  /// The URLs of the quartiles and `progress` entries newly reached at
  /// [position], in time order. It marks them as sent.
  List<String> _reached(Duration position) {
    final length = duration;
    // The rank puts a quartile before a progress entry of the same time, and
    // keeps document order otherwise.
    final due = <(Duration, int, List<String>)>[];
    while (length != null && _quartilesSent < _quartiles.length) {
      final time = length * (_quartilesSent + 1) ~/ 4;
      if (position < time) break;
      due.add((time, _quartilesSent, _urls(_quartiles[_quartilesSent])));
      _quartilesSent++;
    }
    final tracking = creative?.trackingEvents ?? const <VastTracking>[];
    for (final (index, entry) in tracking.indexed) {
      final offset = entry.offset;
      if (entry.event != 'progress' || offset == null) continue;
      if (length == null && offset is VastPercentOffset) continue;
      final time = offset.resolve(length ?? Duration.zero);
      if (position < time || !_progressSent.add(index)) continue;
      due.add((time, _quartiles.length + index, [entry.url]));
    }
    due.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2 - b.$2);
    return [for (final (_, _, urls) in due) ...urls];
  }

  List<String> _urls(String event) => [
    for (final entry in creative?.trackingEvents ?? const <VastTracking>[])
      if (entry.event == event) entry.url,
  ];

  void _send(List<String> urls, {int? errorCode}) => _beacons.send(
    urls,
    errorCode: errorCode,
    adPlayhead: _position,
    assetUrl: assetUrl,
  );
}

Duration? _positive(Duration? time) =>
    time != null && time > Duration.zero ? time : null;
