import '../vast/resolver.dart';

/// What an `AdSession` shows the viewer: [NoAd], [AdLoading] or [AdPlaying].
sealed class AdState {
  const AdState();
}

/// No ad is on the screen. The content plays, or may play.
///
/// It is also the state while the ads of a mid-roll are looked for, until the
/// content is stopped.
final class NoAd extends AdState {
  /// Creates the state.
  const NoAd();
}

/// There is no content on the screen, or it is about to be stopped, and no ad
/// plays yet. Show a loading sign.
///
/// It is also the state while `AdSession.start` or `AdSession.contentEnded` waits
/// and the ads of a break are looked for. [number] and [count] are `null` then.
///
/// It does not say whether the viewer has paused. If your app allows a pause while
/// an ad loads, remember it yourself until [AdPlaying.paused] says it.
final class AdLoading extends AdState {
  /// Creates the state.
  const AdLoading({this.number, this.count});

  /// Which ad is loading, starting at 1. `null` between two ads, and while the
  /// ads of a break are looked for.
  final int? number;

  /// How many ads of the break have a file that can be played, or `null` as for
  /// [number].
  final int? count;
}

/// An ad is on the screen. It may still wait for its first picture.
final class AdPlaying extends AdState {
  /// Creates the state.
  const AdPlaying({
    required this.ad,
    required this.number,
    required this.count,
    this.position = Duration.zero,
    this.duration,
    this.skipRemaining,
    this.paused = false,
    this.clickThroughUrl,
  });

  /// The ad, for its title and the like.
  final ResolvedAd ad;

  /// Which ad of the break this is, starting at 1.
  final int number;

  /// How many ads of the break have a file that can be played. One of them can
  /// still fail.
  final int count;

  /// Where the ad is.
  final Duration position;

  /// The length of the ad: that of the player, or else of the VAST response.
  final Duration? duration;

  /// How long until the viewer may skip: zero when that is allowed now, and
  /// `null` when the ad cannot be skipped.
  final Duration? skipRemaining;

  /// Whether the viewer may skip now.
  bool get canSkip => skipRemaining == Duration.zero;

  /// Whether the ad is paused, by the viewer or by the player itself. It can stay
  /// so for ever: offer a button that calls `AdSession.resume`.
  final bool paused;

  /// The page to open when the viewer selects the ad, its macros filled in.
  /// `null` if there is none.
  final Uri? clickThroughUrl;
}
