import 'dart:math';

import '../beacons.dart';
import '../vmap/model.dart';

/// Sends the beacons of one VMAP ad break: `breakStart`, `breakEnd` and
/// `error`. Use a new tracker each time the break is played.
///
/// It is separate from the `AdTracker` of each ad in the break. Each event is
/// sent once, to all of its URLs.
final class AdBreakTracker {
  /// Creates a tracker for [adBreak].
  ///
  /// [ping], [clock], [random] and [contentPlayhead] are those of `AdTracker`,
  /// and so is the limit on default pings.
  AdBreakTracker(
    this.adBreak, {
    BeaconSender? ping,
    DateTime Function()? clock,
    Random? random,
    Duration? Function()? contentPlayhead,
  }) : _beacons = Beacons(
         ping: ping,
         clock: clock,
         random: random,
         contentPlayhead: contentPlayhead,
       );

  /// The ad break being tracked.
  final AdBreak adBreak;

  final Beacons _beacons;
  final _sent = <String>{};

  /// Call it when the first ad of the break is about to play.
  void onBreakStart() => _send('breakStart');

  /// Call it when the break is over and the content goes on. It sends nothing
  /// if [onBreakStart] was not called.
  void onBreakEnd() {
    if (_sent.contains('breakStart')) _send('breakEnd');
  }

  /// Call it when the break, or an ad in it, fails. Only the first error is
  /// sent.
  ///
  /// [code] is for `[ERROR_CODE]`. VMAP asks for the VAST code when the VAST
  /// response or ad failed, and has codes of its own, such as 900 for an
  /// undefined error. [message] is for `[ERROR_MESSAGE]`.
  void onError(int code, {String? message}) =>
      _send('error', errorCode: code, errorMessage: message);

  void _send(String event, {int? errorCode, String? errorMessage}) {
    if (!_sent.add(event)) return;
    _beacons.send(
      [
        for (final entry in adBreak.trackingEvents)
          if (entry.event == event) entry.url,
      ],
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
  }
}
