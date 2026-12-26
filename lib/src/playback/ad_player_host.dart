import 'dart:async';

import '../vast/model.dart';

/// The player of your app, as an `AdSession` needs it. Extend it.
///
/// The session never has two calls of [pauseContent] and [resumeContent] open
/// at once, unless one took longer than its time limit or the app called
/// `AdSession.abandonBreak`. The same is true of the ads: the next one is
/// loaded after the last one is disposed, and never while an earlier [loadAd]
/// is still open.
///
/// Each method may throw. The session then goes on without it.
abstract base class AdPlayerHost {
  /// For subclasses.
  const AdPlayerHost();

  /// Stops the content, and completes when the decoder is free for an ad.
  ///
  /// Pause the player, or release it if the device cannot hold two videos.
  /// Called once before the first ad that can be played. It is not called when
  /// there is nothing to play. For a pre-roll the content may not have begun.
  ///
  /// After `AdLimits.host` the session gives up and calls [resumeContent], and
  /// this call can still be running then. The last call must win: do not pause
  /// or release the player any more once [resumeContent] was called.
  Future<void> pauseContent();

  /// Loads the ad at [url] and shows its video, but does not start it.
  ///
  /// [url] is the address of [file] with its macros filled in. Give a new
  /// [AdPlayback] each time. Throw if the ad cannot be loaded, and release what
  /// you made for it first.
  ///
  /// Give it a time limit of its own, shorter than `AdLimits.load`: after it,
  /// release the player and throw a `TimeoutException`. The next ad can then be
  /// tried. Dart cannot cancel a call, so when the session itself has to stop
  /// waiting, the break ends, and no other ad is loaded until this call ends. An
  /// ad that arrives later is disposed and never played.
  Future<AdPlayback> loadAd(Uri url, VastMediaFile file);

  /// Goes on with the content where [pauseContent] stopped it. If you released
  /// the player, make it again and seek to that position first, then play. If the
  /// viewer was moving the content, go on from the target of that seek instead: see
  /// `AdSession.contentSeek`.
  ///
  /// After `AdLimits.host` the session only reports it to `onError` and goes on.
  /// Carry on with this call: there is no second one.
  ///
  /// Called once after the break, also after errors, and only if [pauseContent]
  /// was called. After the content has ended, after `AdSession.abandonBreak` and
  /// after `AdSession.dispose` it is not called.
  Future<void> resumeContent();
}

/// One loaded ad video. Extend it, and call the `report` methods when the
/// player says that something changed.
///
/// Reports before [play] is called are ignored, except [reportError] and
/// [reportMuted]. So are all reports after [dispose] is called. The same report
/// twice does no harm, so you can send everything from one listener:
///
/// ```dart
/// void onChange() {
///   if (player.hasError) return reportError(player.error);
///   if (player.isCompleted) return reportEnded();
///   // Waiting for data is not a pause.
///   if (player.isPlaying || !player.isBuffering) {
///     reportPlaying(player.isPlaying);
///   }
///   reportPosition(player.position);
/// }
/// ```
abstract base class AdPlayback {
  AdPlaybackListener? _listener;
  (Object, StackTrace?)? _error;
  bool _muted = false;

  /// The length of the video, or `null` while it is not known.
  Duration? get duration;

  /// Starts the video, or goes on after a pause. Complete when it plays, or
  /// when the player has taken the command; not when the video ends. Until you
  /// report `true` or a further position, a report of "not playing" is ignored.
  ///
  /// If it throws, the ad has failed.
  Future<void> play();

  /// Pauses the video. Complete when it is paused.
  Future<void> pause();

  /// Stops the video, removes it and frees the decoder. Remove your listener
  /// from the player first. Called exactly once.
  Future<void> dispose();

  /// Say where the ad is. Call it at least about once a second while it plays;
  /// four times a second gives a smooth countdown.
  void reportPosition(Duration position) => _listener?.onPosition(position);

  /// Say whether the video plays or is paused, also when something else than
  /// the session caused it. Waiting for data is not a pause.
  ///
  /// An ad that is paused has no time limit, also when the player paused it by
  /// itself. So the app must offer the viewer a way to go on whenever
  /// `AdPlaying.paused` is true: a button that calls `AdSession.resume`.
  ///
  /// After a pause that the session did not ask for, a position more than 1
  /// second further also says that the video plays.
  void reportPlaying(bool playing) => _listener?.onPlaying(playing);

  /// Say whether the sound is off. Optional: it is only for the `mute` and
  /// `unmute` beacons.
  void reportMuted(bool muted) {
    _muted = muted;
    _listener?.onMuted(muted);
  }

  /// Say that the video has played to its end.
  void reportEnded() => _listener?.onEnded();

  /// Say that the video cannot be played any further.
  void reportError(Object error, [StackTrace? stackTrace]) {
    _error ??= (error, stackTrace);
    _listener?.onError(error, stackTrace);
  }
}

/// Gets the reports of an [AdPlayback]. Not exported.
abstract interface class AdPlaybackListener {
  /// See [AdPlayback.reportPosition].
  void onPosition(Duration position);

  /// See [AdPlayback.reportPlaying].
  void onPlaying(bool playing);

  /// See [AdPlayback.reportMuted].
  void onMuted(bool muted);

  /// See [AdPlayback.reportEnded].
  void onEnded();

  /// See [AdPlayback.reportError].
  void onError(Object error, StackTrace? stackTrace);
}

/// Sends the reports of [playback] to [listener] from now on, or to nobody.
/// The listener gets what it must not miss from before. Not exported.
void listenToAd(AdPlayback playback, AdPlaybackListener? listener) {
  playback._listener = listener;
  if (listener == null) return;
  if (playback._muted) listener.onMuted(true);
  if (playback._error case (final error, final stackTrace)) {
    listener.onError(error, stackTrace);
  }
}
