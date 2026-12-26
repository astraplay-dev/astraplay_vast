import 'dart:async';
import 'dart:collection';
import 'dart:math';

import '../beacons.dart';
import '../http_get.dart';
import '../tracking/ad_break_tracker.dart';
import '../tracking/ad_tracker.dart';
import '../tracking/media_selection.dart';
import '../vast/macros.dart';
import '../vast/model.dart';
import '../vast/resolver.dart';
import '../vmap/model.dart';
import '../vmap/scheduler.dart';
import 'ad_player_host.dart';
import 'ad_state.dart';

/// How long an [AdSession] waits before it gives up, so that the viewer is
/// never stuck in a break.
final class AdLimits {
  /// Creates the limits.
  const AdLimits({
    this.resolve = const Duration(seconds: 10),
    this.load = const Duration(seconds: 10),
    this.stall = const Duration(seconds: 10),
    this.host = const Duration(seconds: 5),
    this.waitForAd = const Duration(seconds: 20),
    this.overrun = const Duration(seconds: 30),
    this.unknownLength = const Duration(minutes: 5),
  });

  /// For the ads of one break to be found, with all wrappers. After it the
  /// break is dropped with code 301. The content goes on meanwhile, except
  /// before a pre-roll and between two breaks.
  final Duration resolve;

  /// For [AdPlayerHost.loadAd]. After it the ad fails with code 402 and the
  /// break ends, because the player may still be loading.
  final Duration load;

  /// For an ad that is not paused to get further, also to its first position
  /// above zero. After it the ad fails with code 405, or counts as complete if
  /// it was within 500 ms of its end.
  final Duration stall;

  /// For a break to show its first ad, from the moment the content is stopped,
  /// however many ads are tried, and in the same way for the next ad after each
  /// one that has played. After it the break ends.
  ///
  /// It stands still from [AdSession.pause] to [AdSession.resume].
  final Duration waitForAd;

  /// For each call of [AdPlayerHost.pauseContent],
  /// [AdPlayerHost.resumeContent] and [AdPlayback.dispose].
  ///
  /// A [AdPlayerHost.resumeContent] that takes longer is only reported to
  /// `onError`, and is not called again. The host must carry on with it.
  final Duration host;

  /// How much longer than the VAST response says an ad may play, whatever length
  /// the player reports. Paused time does not count. After it the ad is ended:
  /// as complete, or with code 405 if it did not get to its declared end.
  ///
  /// What an ad gets further while it should be paused does count. So this also
  /// ends an ad whose player does not follow [AdSession.pause].
  final Duration overrun;

  /// How long an ad may play if the VAST response gives no length, whatever the
  /// player reports. Paused time does not count. It is then ended as complete.
  final Duration unknownLength;
}

/// Plays the ad breaks of one video through the player of your app.
///
/// It asks the ad server, stops the content, loads and plays each ad, sends the
/// beacons and goes on with the content. You supply an [AdPlayerHost], tell the
/// session what the content does, and draw [state].
///
/// 1. Call [start] before the content, and wait for it.
/// 2. Set [contentDuration], and call [contentPosition] and [contentSeek] as
///    the content plays.
/// 3. Call [contentEnded] after the content, and wait for it.
/// 4. Call [dispose].
///
/// An `AdBreakScheduler` decides which breaks are due. Breaks play one after
/// the other. The content stays stopped between two breaks that are both due.
/// Reports of the content position and seeks are ignored from the moment the
/// content is stopped until it goes on, so a player that is released and made
/// again does no harm.
///
/// The session does not know when the viewer pauses the content. A break whose
/// ads are being looked for can start then, and [AdPlayerHost.resumeContent] is
/// called after it.
final class AdSession {
  /// Creates a session for [breaks], such as those of `parseVmap`.
  /// For one ad tag before the content, use [AdBreak.preRoll].
  ///
  /// [selectFile] picks the video of an ad. The default is [selectMediaFile];
  /// give your own to set the limits of the device.
  ///
  /// [ping], [clock] and [random] are those of [AdTracker]. The default
  /// [resolver] sends its error URLs with [ping] too, and stops when a break
  /// ends early. A resolver of your own sends them its own way, and that can
  /// still happen after [dispose], [abandonBreak] or [AdLimits.resolve].
  ///
  /// [onError] is told what went wrong: a [VastError], a [TimeoutException], or
  /// what the host threw or reported. It is only for logs, since the session
  /// deals with all of them. It is not called after [dispose].
  AdSession({
    required this._host,
    required List<AdBreak> breaks,
    SeekPolicy seekPolicy = SeekPolicy.playLast,
    this.limits = const AdLimits(),
    this._resolver,
    this._selectFile = selectMediaFile,
    this._ping,
    this._clock,
    this._random,
    this._onError,
  }) : _scheduler = AdBreakScheduler(breaks, seekPolicy: seekPolicy);

  final AdPlayerHost _host;
  final AdBreakScheduler _scheduler;
  final VastResolver? _resolver;
  final VastMediaFile? Function(List<VastMediaFile> files) _selectFile;
  final BeaconSender? _ping;
  final DateTime Function()? _clock;
  final Random? _random;
  final void Function(Object error, StackTrace stackTrace)? _onError;

  /// How long the session waits for each step.
  final AdLimits limits;

  final _states = StreamController<AdState>.broadcast();

  /// The breaks that are due, and whether a seek brought them.
  final _queue = Queue<(AdBreak, bool)>();

  AdState _state = const NoAd();

  /// What plays the queue now, or `null` when nothing is left to play.
  _Run? _run;

  /// The ad that is being disposed.
  Future<void>? _disposing;

  /// How many times [abandonBreak] or [dispose] was called.
  int _stops = 0;
  bool _disposed = false;
  Duration? _contentPosition;
  bool _contentHasEnded = false;

  /// The first position that was reported after the end of the content. It can
  /// be the last one of the player, or the first one of a replay.
  Duration? _positionAfterEnd;

  /// A seek that came while the content was being stopped or resumed. Several
  /// are joined to one.
  (Duration, Duration)? _heldSeek;

  /// How many calls of [AdPlayerHost.loadAd] have not been answered.
  int _openLoads = 0;

  /// What to show now.
  AdState get state => _state;

  /// Each new [state], also when only the position of the ad changed. It gives
  /// nothing after [dispose] except its end. It is always the same stream, and
  /// more than one can listen to it.
  late final Stream<AdState> states = _states.stream.where((_) => !_disposed);

  /// The breaks that are never played, because this package cannot play them:
  /// see [AdBreakScheduler.unscheduled].
  List<AdBreak> get unscheduled => _scheduler.unscheduled;

  /// The length of the content, or `null` while it is not known. Breaks at a
  /// percentage wait for it. Set it as soon as you know it, also during a break,
  /// and never to the length of an ad.
  Duration? get contentDuration => _scheduler.contentDuration;
  set contentDuration(Duration? value) => _scheduler.contentDuration = value;

  /// Plays the pre-rolls. Call it once, before the content.
  ///
  /// To resume in the middle, set [contentDuration] if you know it and give the
  /// position as [at]. That plays the pre-roll and then the breaks that
  /// [AdBreakScheduler.onSeek] gives for the part that is passed over.
  ///
  /// While it waits and no ad plays, the [state] is [AdLoading], because there is
  /// no content to show yet.
  ///
  /// It completes when no break is left to play, with `true` if you may start
  /// the content now. If an ad was played, [AdPlayerHost.resumeContent] has
  /// already been called. It gives `false` if [abandonBreak] or [dispose] was
  /// called meanwhile.
  Future<bool> start({Duration at = Duration.zero}) {
    if (_disposed) return Future.value(false);
    _contentPosition = at;
    _enqueue(_scheduler.preRolls());
    _enqueue(_scheduler.onSeek(Duration.zero, at), bySeek: true);
    _showWaiting();
    return _whenDone();
  }

  /// Say where the content is, as it plays.
  ///
  /// After [contentEnded], reports are ignored until they show that the content
  /// plays again: by two positions that are more than 1 second apart. A
  /// [contentSeek] shows it at once.
  void contentPosition(Duration position) {
    if (!_contentIsOn) return;
    if (_contentHasEnded && !_isReplay(position)) return;
    _contentHasEnded = false;
    _contentPosition = position;
    _enqueue(_scheduler.onPosition(position));
  }

  /// Whether [position], reported after the end, shows that the content plays
  /// again. Players often report the end itself once more.
  bool _isReplay(Duration position) {
    if (_run != null) return false;
    final first = _positionAfterEnd ??= position;
    return (position - first).abs() > _second;
  }

  /// Say that the viewer moved the content. Call it before you report the new
  /// position to [contentPosition].
  ///
  /// **Remember [to] in your host.** A break can call
  /// [AdPlayerHost.pauseContent] before the player has moved, so while it is still
  /// at the old position. [AdPlayerHost.resumeContent] must then go on from [to].
  ///
  /// While the content is being stopped or resumed, the seek is kept until the
  /// content is on again. While an ad is on the screen or loads, it is ignored.
  ///
  /// With [SeekPolicy.playLast], a break that waits because of an earlier seek is
  /// dropped when a newer one brings another. A break whose ads are already
  /// looked for stays.
  void contentSeek(Duration from, Duration to) {
    if (_disposed) return;
    final run = _run;
    if (run?.content == _Content.stopped) return;
    if (_contentHasEnded && (run == null || to < from)) {
      _contentHasEnded = false;
      // The content is on the screen again.
      if (run?.content != _Content.pausing) _show(const NoAd());
    }
    _contentPosition = to;
    if (_contentIsOn) {
      _enqueue(_scheduler.onSeek(from, to), bySeek: true);
    } else {
      _heldSeek = (_heldSeek?.$1 ?? from, to);
    }
  }

  /// Say that the content has played to its end. It plays the post-rolls.
  ///
  /// While it waits and no ad plays, the [state] is [AdLoading], because there is
  /// no content to show any more.
  ///
  /// It completes when no break is left to play, with `true` if the video is
  /// over. It gives `false` if [abandonBreak] or [dispose] was called meanwhile,
  /// or if the viewer went back meanwhile, as [contentSeek] says. It also does if
  /// the content was stopped for an ad when you called it: such a call is
  /// ignored.
  ///
  /// After [abandonBreak], call it again when the viewer returns to a video that
  /// has ended: the `false` of the first call did not close it. After [dispose] it
  /// always gives `false`.
  ///
  /// When the viewer goes back while a post-roll is looked for, the post-roll
  /// still plays, over the content that plays again. [AdPlayerHost.resumeContent]
  /// is then called after it.
  Future<bool> contentEnded() async {
    if (_disposed || _run?.content == _Content.stopped) return false;
    _contentHasEnded = true;
    _positionAfterEnd = null;
    _enqueue(_scheduler.onContentEnded());
    _showWaiting();
    return await _whenDone() && _contentHasEnded;
  }

  /// Skips the ad if [AdPlaying.canSkip], and goes on with the next one.
  void skip() => _run?.ad?.skip();

  /// Pauses the ad. If the break has no ad on the screen yet, the ad is loaded
  /// but does not start until [resume]. There is no time limit on that, and
  /// [AdLimits.waitForAd] stands still from here on. Each load keeps
  /// [AdLimits.load].
  ///
  /// The content is not paused by it. If no ad is left that can be played, the
  /// content goes on, also while the viewer has paused.
  void pause() {
    final run = _run;
    if (run == null || run.content == _Content.resuming) return;
    run.pauseWanted = true;
    run.start?.hold();
    run.ad?.pause();
  }

  /// Goes on with the ad after a pause.
  void resume() {
    final run = _run;
    if (run == null) return;
    run.pauseWanted = false;
    run.start?.release();
    run.ad?.resume();
  }

  /// Say that the viewer selected the ad. It sends the click tracking. Open
  /// [AdPlaying.clickThroughUrl] yourself, and call [pause] if the app stays
  /// open behind the page.
  void click() => _run?.ad?.click();

  /// Ends the break now because the viewer leaves the app, for example with the
  /// Home button. The breaks that wait are dropped too. None of them comes back:
  /// for the schedule they have been played.
  ///
  /// The ad is disposed, and no more beacons are sent for it or its break: no
  /// `complete`, `skip`, error or `breakEnd`. [AdPlayerHost.resumeContent] is not
  /// called. If the content was stopped, start it yourself when the viewer comes
  /// back. The session can still be used.
  ///
  /// It completes when the ad is disposed, or after [AdLimits.host]. An ad that
  /// is still loading is not waited for: it is disposed when it arrives. Until
  /// then no other ad is loaded, and a break that is due is dropped.
  Future<void> abandonBreak() {
    _stop();
    return _disposing ?? Future.value();
  }

  /// Ends the session, and disposes the ad if there is one. No more beacons are
  /// sent and the content is not resumed.
  ///
  /// It completes when the ad is disposed, or after [AdLimits.host]. An ad that
  /// is still loading is not waited for: it is disposed when it arrives.
  Future<void> dispose() {
    if (!_disposed) {
      _disposed = true;
      _stop();
      unawaited(_states.close());
    }
    return _disposing ?? Future.value();
  }

  /// Whether the reports of the content mean something now.
  bool get _contentIsOn =>
      !_disposed && (_run?.content ?? _Content.on) == _Content.on;

  void _stop() {
    _stops++;
    // The breaks that a held seek gives are dropped like the others.
    _takeHeldSeek();
    _queue.clear();
    final run = _run;
    if (run == null) return;
    _run = null;
    run.stop();
    _show(const NoAd());
  }

  Future<bool> _whenDone() async {
    final stops = _stops;
    await _run?.done.future;
    return stops == _stops;
  }

  /// Shows that something is waited for while there is no content to show.
  void _showWaiting() {
    if (_run != null && _state is NoAd) _show(const AdLoading());
  }

  void _enqueue(List<AdBreak> breaks, {bool bySeek = false}) {
    if (breaks.isEmpty) return;
    if (bySeek && _scheduler.seekPolicy == SeekPolicy.playLast) {
      _queue.removeWhere((entry) => entry.$2);
    }
    _queue.addAll([for (final adBreak in breaks) (adBreak, bySeek)]);
    if (_run == null) unawaited(_playQueue(_run = _Run()));
  }

  Future<void> _playQueue(_Run run) async {
    try {
      // The content can end while it is resumed, so there may be more to play.
      while (_queue.isNotEmpty) {
        while (_queue.isNotEmpty) {
          try {
            await _playBreak(run, _queue.removeFirst().$1);
          } on _Stopped {
            rethrow;
          } catch (error, stackTrace) {
            // A callback of the app threw where it must not, such as its clock.
            _report(error, stackTrace);
            run.check();
            _queue.clear();
            run.ad?.end();
            run.ad = null;
          }
          run.check();
        }
        await _resumeContent(run);
        run.check();
      }
    } on _Stopped {
      // The session has already moved on.
      return;
    }
    _run = null;
    _show(const NoAd());
    run.done.complete();
  }

  /// The breaks that a held seek gives. For the schedule they are played.
  List<AdBreak> _takeHeldSeek() {
    final seek = _heldSeek;
    if (seek == null) return const [];
    _heldSeek = null;
    return _scheduler.onSeek(seek.$1, seek.$2);
  }

  Future<void> _playBreak(_Run run, AdBreak adBreak) async {
    final breakTracker = AdBreakTracker(
      adBreak,
      ping: _ping,
      clock: _clock,
      random: _random,
      contentPlayhead: () => _contentPosition,
    );
    // The content must not wait for a break that cannot load anything.
    if (run.content == _Content.stopped && _openLoads > 0) {
      return _dropBreak(breakTracker);
    }
    final VastResult result;
    var isResolving = true;
    final resolver =
        _resolver ??
        VastResolver(
          onErrorUrl: (url) =>
              isResolving && !run.isStopped ? _sendErrorUrl(url) : null,
        );
    try {
      result = await _limited(
        run,
        limits.resolve,
        'The ads of a break',
        () => _resolve(resolver, adBreak.source),
      );
    } on _Stopped {
      rethrow;
    } catch (error, stackTrace) {
      isResolving = false;
      breakTracker.onError(301);
      _report(error, stackTrace);
      run.check();
      return;
    }
    for (final error in result.errors) {
      breakTracker.onError(error.code);
      _report(error, StackTrace.current);
    }
    run.check();

    // The ads of a pod come first, in playing order. Without a pod, play one.
    final pod = result.ads.where((ad) => ad.sequence != null).toList();
    final ads = [
      for (final ad in pod.isEmpty ? result.ads.take(1) : pod) _prepare(ad),
    ];
    final count = ads.where((ad) => ad.file != null).length;
    final start = run.start = _BreakStart(limits.waitForAd);
    if (run.pauseWanted) start.hold();
    var number = 0;
    try {
      for (final ad in ads) {
        run.check();
        if (start.isTooLate || number > 0 && _openLoads > 0) break;
        final int? errorCode;
        if (ad.file case (final url, final file)) {
          number++;
          if (number == 1) {
            if (_openLoads > 0) return _dropBreak(breakTracker);
            if (!await _pauseContent(run, breakTracker, count)) return;
            breakTracker.onBreakStart();
            run.check();
            start.watch();
          }
          errorCode = await _playAd(run, ad.tracker, url, file, number, count);
        } else {
          errorCode = 403;
          ad.tracker.onError(errorCode);
        }
        if (errorCode != null) breakTracker.onError(errorCode);
      }
    } finally {
      start.stop();
    }
    run.check();
    breakTracker.onBreakEnd();
    run.check();
  }

  /// Gives up a break because an earlier ad is still loading, so that there are
  /// never two at once.
  void _dropBreak(AdBreakTracker breakTracker) {
    breakTracker.onError(900);
    _report(
      StateError('A break was dropped: an earlier loadAd has not ended'),
      StackTrace.current,
    );
  }

  FutureOr<void> _sendErrorUrl(Uri url) =>
      _ping == null ? httpPing(url, const Duration(seconds: 5)) : _ping(url);

  Future<VastResult> _resolve(VastResolver resolver, AdSource source) =>
      switch (source) {
        AdTagSource(:final adTagUrl) => resolver.resolve(
          Uri.parse(_fillMacros(adTagUrl)),
          followWrappers: source.followRedirects,
          allowMultipleAds: source.allowMultipleAds,
        ),
        InlineVastSource(:final document) => resolver.resolveDocument(
          document,
          followWrappers: source.followRedirects,
          allowMultipleAds: source.allowMultipleAds,
        ),
      };

  String _fillMacros(String url) => replaceMacros(
    url,
    contentPlayhead: _contentPosition,
    timestamp: _clock?.call(),
    random: _random,
  );

  /// The tracker of [ad], and the file to play if there is one.
  ({AdTracker tracker, (Uri, VastMediaFile)? file}) _prepare(ResolvedAd ad) {
    final tracker = AdTracker(
      ad,
      ping: _ping,
      clock: _clock,
      random: _random,
      contentPlayhead: () => _contentPosition,
    );
    (Uri, VastMediaFile)? chosen;
    try {
      final file = _selectFile(tracker.creative?.mediaFiles ?? const []);
      // A media file URL can hold macros too.
      final url = file == null ? null : Uri.tryParse(_fillMacros(file.url));
      if (file != null && url != null) chosen = (url, file);
    } catch (error, stackTrace) {
      _report(error, stackTrace);
    }
    return (tracker: tracker, file: chosen);
  }

  /// Stops the content, unless an earlier break has. Gives `false` if that
  /// fails: an ad over content that may still play is worse than no ad.
  Future<bool> _pauseContent(
    _Run run,
    AdBreakTracker breakTracker,
    int count,
  ) async {
    if (run.content != _Content.on) return true;
    _show(AdLoading(number: 1, count: count));
    run.content = _Content.pausing;
    try {
      await _limited(run, limits.host, 'pauseContent', _host.pauseContent);
    } on _Stopped {
      rethrow;
    } catch (error, stackTrace) {
      // 900 is the undefined error of VMAP. No ad has failed.
      breakTracker.onError(900);
      _report(error, stackTrace);
      run.check();
      // The content is not resumed after its end, so another try would be a
      // second pause.
      if (_contentHasEnded) _queue.clear();
      await _resumeContent(run);
      return false;
    }
    run.check();
    run.content = _Content.stopped;
    return true;
  }

  Future<void> _resumeContent(_Run run) async {
    if (run.content == _Content.on) return;
    _show(const NoAd());
    // A late ad may still hold the decoder.
    await _disposing;
    run.check();
    if (!_contentHasEnded) {
      run.content = _Content.resuming;
      try {
        await _limited(run, limits.host, 'resumeContent', _host.resumeContent);
      } on _Stopped {
        rethrow;
      } catch (error, stackTrace) {
        _report(error, stackTrace);
      }
    }
    run.content = _Content.on;
    if (run.isStopped) return;
    final passed = _takeHeldSeek();
    // After the end of the content, only its post-rolls play.
    if (!_contentHasEnded) _enqueue(passed, bySeek: true);
  }

  /// Plays one ad. Gives the VAST error code if that fails.
  Future<int?> _playAd(
    _Run run,
    AdTracker tracker,
    Uri url,
    VastMediaFile file,
    int number,
    int count,
  ) async {
    tracker.assetUrl = url.toString();
    // The first ad was already shown as loading when the content was stopped.
    if (_state case AdLoading(number: null) || AdPlaying() || NoAd()) {
      _show(AdLoading(number: number, count: count));
    }
    // An ad that was abandoned may still hold the decoder.
    await _disposing;
    run.check();
    if (run.start!.isTooLate) return null;

    final AdPlayback playback;
    try {
      playback = await _limited(
        run,
        limits.load,
        'loadAd',
        () => _load(url, file),
        orAfter: run.start!.tooLate.future,
        late: _disposeAd,
      );
    } on _Stopped {
      rethrow;
    } catch (error, stackTrace) {
      final code = error is TimeoutException ? 402 : 405;
      tracker.onError(code);
      _report(error, stackTrace);
      run.check();
      return code;
    }
    if (run.isStopped) {
      unawaited(_disposeAd(playback));
      run.check();
    }

    final ad = run.ad = _PlayingAd(this, run, tracker, playback, number, count);
    ad.begin();
    final errorCode = await ad.ended.future;
    run.check();
    run.ad = null;
    // Until the next ad begins, or the break ends.
    run.start!.watch();
    _show(const AdLoading());
    await ad.disposed;
    run.check();
    return errorCode;
  }

  Future<AdPlayback> _load(Uri url, VastMediaFile file) async {
    _openLoads++;
    try {
      return await _host.loadAd(url, file);
    } finally {
      _openLoads--;
    }
  }

  /// Never throws, and does not wait longer than [AdLimits.host].
  Future<void> _disposeAd(AdPlayback playback) {
    late final Future<void> done;
    Future<void> run() async {
      try {
        await _limited(null, limits.host, 'dispose', playback.dispose);
      } catch (error, stackTrace) {
        _report(error, stackTrace);
      }
      if (identical(_disposing, done)) _disposing = null;
    }

    return _disposing = done = run();
  }

  /// The result of [call], or a [TimeoutException] after [limit] or [orAfter],
  /// or [_Stopped] as soon as [run] is stopped. A result that comes after that
  /// goes to [late], and a late error is dropped.
  Future<T> _limited<T>(
    _Run? run,
    Duration limit,
    String what,
    Future<T> Function() call, {
    Future<void>? orAfter,
    void Function(T value)? late,
  }) {
    final result = Completer<T>();
    Timer? timer;
    void fail(Object error, [StackTrace? stackTrace]) {
      if (result.isCompleted) return;
      timer?.cancel();
      result.completeError(error, stackTrace);
    }

    void timeOut() => fail(TimeoutException('$what took too long', limit));
    timer = Timer(limit, timeOut);
    orAfter?.then((_) => timeOut());
    run?.stopped.future.then((_) => fail(const _Stopped()));
    Future.sync(call).then((value) {
      if (result.isCompleted) {
        late?.call(value);
      } else {
        timer?.cancel();
        result.complete(value);
      }
    }, onError: fail);
    return result.future;
  }

  void _show(AdState state) {
    if (state is NoAd && _state is NoAd) return;
    _state = state;
    if (!_disposed) _states.add(state);
  }

  void _report(Object error, StackTrace? stackTrace) {
    if (_disposed) return;
    try {
      _onError?.call(error, stackTrace ?? StackTrace.empty);
    } catch (_) {
      // A log that fails must not stop the break.
    }
  }
}

/// What the content does while breaks are played.
enum _Content { on, pausing, stopped, resuming }

/// Thrown inside a [_Run] that was stopped, to leave it.
final class _Stopped implements Exception {
  const _Stopped();
}

/// The playing of all breaks that are due, until none is left.
final class _Run {
  final done = Completer<void>();
  final stopped = Completer<void>();
  _Content content = _Content.on;
  _PlayingAd? ad;

  /// The start of the break that plays now.
  _BreakStart? start;

  /// Whether the viewer has paused, also before there was an ad to pause.
  bool pauseWanted = false;

  bool get isStopped => stopped.isCompleted;

  void check() {
    if (isStopped) throw const _Stopped();
  }

  void stop() {
    stopped.complete();
    done.complete();
    ad?.end();
  }
}

/// The time that a break has no ad that plays: from the stop of the content, or
/// the end of an ad, to the next ad that begins.
final class _BreakStart {
  _BreakStart(this._limit);

  final Duration _limit;

  /// Completes when it took too long.
  final tooLate = Completer<void>();

  Timer? _timer;

  /// How much of the limit has passed. A timer alone cannot say that when it is
  /// stopped, so it is counted in small steps.
  Duration _waited = Duration.zero;

  /// Whether the break has no ad that plays, so that the time matters.
  bool _isWaiting = false;
  bool _isHeld = false;

  bool get isTooLate => tooLate.isCompleted;

  /// Starts to count from zero, unless the break waits already.
  void watch() {
    if (!_isWaiting) _waited = Duration.zero;
    _isWaiting = true;
    _count();
  }

  /// Stops counting while the viewer has paused.
  void hold() {
    _isHeld = true;
    _stopTimer();
  }

  /// Ends [hold]. If no ad plays yet, it goes on counting. It does not start from
  /// zero, or a viewer who keeps pressing pause and play would never get out.
  void release() {
    _isHeld = false;
    if (_isWaiting) _count();
  }

  /// Stops counting: an ad has begun, or the break is over.
  void stop() {
    _isWaiting = false;
    _stopTimer();
  }

  void _count() {
    if (_timer != null || _isHeld || isTooLate) return;
    final left = _limit - _waited;
    if (left <= Duration.zero) return tooLate.complete();
    const most = Duration(milliseconds: 500);
    final step = left < most ? left : most;
    _timer = Timer(step, () {
      _timer = null;
      _waited += step;
      _count();
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }
}

/// How close to its end a pause or a stop of an ad is taken for the end. It is
/// the same as in [AdTracker.onPause].
const _endOfAd = Duration(milliseconds: 500);

const _second = Duration(seconds: 1);

/// One ad on the screen.
final class _PlayingAd implements AdPlaybackListener {
  _PlayingAd(
    this.session,
    this.run,
    this.tracker,
    this.playback,
    this.number,
    this.count,
  );

  final AdSession session;
  final _Run run;
  final AdTracker tracker;
  final AdPlayback playback;
  final int number;
  final int count;

  /// The start of its break.
  late final _BreakStart start = run.start!;

  /// Completes when the ad is over, with the VAST error code if it failed.
  final ended = Completer<int?>();

  /// Set when the ad is over.
  Future<void>? disposed;

  Uri? _clickThroughUrl;
  Timer? _stall;
  Duration _position = Duration.zero;
  Duration _furthest = Duration.zero;
  bool _paused = false;

  /// Whether it was [pause] that paused the ad, and not the player itself.
  bool _pausedByViewer = false;

  /// Where the ad was when it was paused.
  Duration _pausedAt = Duration.zero;

  /// What was asked for last. It differs from [_paused] until the player has
  /// followed.
  bool _playWanted = true;

  /// Whether the player still has to show that it follows the last command to
  /// play. Until then it may say that it is not playing.
  bool _isStarting = true;

  /// The number of the last command given to the player.
  int _command = 0;

  /// Counts [_played] in seconds, while the ad is not paused. While it is, what
  /// the ad gets further all the same is added to [_played].
  Timer? _counter;
  Duration _played = Duration.zero;

  /// The length that the player reports, the first one, and whether it grows
  /// while the ad plays. A length that grows is that of a live stream, and says
  /// nothing about the end.
  Duration? _playerLength;
  Duration? _firstLength;
  bool _lengthGrows = false;

  bool get _isOver => ended.isCompleted;

  /// Whether the reports of the player do not count: the ad is over, or it was
  /// never told to play.
  bool get _isDeaf => _isOver || _command == 0;

  /// The length in the VAST response.
  Duration? get _declared {
    final length = tracker.creative?.duration;
    return length != null && length > Duration.zero ? length : null;
  }

  void begin() {
    final page = tracker.creative?.clickThroughUrl;
    if (page != null) {
      _clickThroughUrl = Uri.tryParse(session._fillMacros(page));
    }
    _readLength();
    if (run.pauseWanted) {
      _paused = _pausedByViewer = true;
      _playWanted = false;
    }
    _show();
    listenToAd(playback, this);
    if (_isOver) return;
    start.tooLate.future.then((_) {
      onError(
        TimeoutException('No ad has begun', session.limits.waitForAd),
        null,
      );
    });
    if (_playWanted) _play();
  }

  /// Ends the ad. It sends no beacon.
  void end([int? errorCode]) {
    if (_isOver) return;
    ended.complete(errorCode);
    _stall?.cancel();
    _counter?.cancel();
    listenToAd(playback, null);
    disposed = session._disposeAd(playback);
  }

  void skip() {
    if (_isOver || !tracker.canSkip(_position)) return;
    run.pauseWanted = false;
    start.release();
    _track(tracker.onSkip);
    end();
  }

  void click() {
    if (!_isOver) _track(tracker.onClick);
  }

  void pause() {
    if (_isOver) return;
    _pausedByViewer = true;
    // The player may have paused itself before.
    if (!_playWanted) return;
    _playWanted = false;
    // It can still be paused, if the player has not followed a resume yet.
    if (_paused) _stopTimers();
    _tell(playback.pause, playing: false);
  }

  void resume() {
    if (_isOver || _playWanted) return;
    _playWanted = true;
    _pausedByViewer = false;
    _play();
  }

  /// Tells the player to play. From here on, one that does not has stalled.
  void _play() {
    _isStarting = true;
    _watch();
    _count();
    _tell(playback.play, playing: true);
  }

  @override
  void onPosition(Duration position) {
    if (_isDeaf) return;
    final advances = position > _furthest;
    _position = position;
    _readLength();
    if (advances) {
      final step = position - _furthest;
      _furthest = position;
      start.stop();
      final wasPaused = _paused;
      // A player that paused itself plays again. A single last position can still
      // come after the pause. The pause of the viewer stays, whatever the player
      // does: the ad then ends at its longest time.
      if (_playWanted || !_pausedByViewer && position > _pausedAt + _second) {
        _isStarting = false;
        _setPlaying(true);
        if (_isOver) return;
      }
      if (!_paused) _watch();
      if (wasPaused) {
        // A jump is not all playing time.
        final most = session.limits.stall;
        _played += step < most ? step : most;
      }
    }
    _track(() => tracker.onPosition(position));
    if (_isOver) return;
    if (_played >= _longest) return _endAsTooLong();
    _show();
  }

  @override
  void onPlaying(bool playing) {
    if (_isDeaf) return;
    if (playing) _isStarting = false;
    _setPlaying(playing);
  }

  void _setPlaying(bool playing) {
    if (_isOver || playing != _paused) return;
    if (playing) {
      _paused = _pausedByViewer = false;
      _playWanted = true;
      run.pauseWanted = false;
      start.release();
      _watch();
      _count();
      _track(tracker.onResume);
    } else {
      // A player can say that it is not playing before it begins, before it
      // goes on, and as it ends. Nobody paused it then.
      if (_playWanted &&
          (_isStarting || _furthest == Duration.zero || _isAtEnd)) {
        return;
      }
      _paused = true;
      _playWanted = false;
      _pausedAt = _furthest;
      _stopTimers();
      _track(tracker.onPause);
    }
    if (!_isOver) _show();
  }

  @override
  void onMuted(bool muted) => _track(muted ? tracker.onMute : tracker.onUnmute);

  @override
  void onEnded() {
    if (_isDeaf) return;
    _readLength();
    _track(tracker.onComplete);
    end();
  }

  @override
  void onError(Object error, StackTrace? stackTrace) {
    if (_isOver) return;
    _track(() => tracker.onError(405));
    end(405);
    session._report(error, stackTrace);
  }

  /// Sends beacons. The clock of the app can throw there, and that must not
  /// reach the player or keep the ad on the screen.
  void _track(void Function() send) {
    try {
      send();
    } catch (error, stackTrace) {
      session._report(error, stackTrace);
    }
  }

  /// Gives the player a command. When it has worked, the ad is [playing] or
  /// not, unless there was a newer command.
  void _tell(Future<void> Function() command, {required bool playing}) {
    final number = ++_command;
    Future.sync(command).then(
      (_) {
        if (number == _command) _setPlaying(playing);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (number != _command || _isOver) return;
        if (playing) return onError(error, stackTrace);
        _playWanted = !_paused;
        run.pauseWanted = _pausedByViewer = _paused;
        if (!_paused) start.release();
        session._report(error, stackTrace);
      },
    );
  }

  /// Starts to wait again for the ad to get further.
  void _watch() {
    _stall?.cancel();
    final limit = session.limits.stall;
    _stall = Timer(limit, () {
      if (_isOver) return;
      if (_isAtEnd) return onEnded();
      onError(TimeoutException('The ad does not go on', limit), null);
    });
  }

  /// Counts the seconds that the ad plays, and ends it when they are too many.
  void _count() {
    _counter?.cancel();
    _counter = Timer(_second, () {
      if (_isOver) return;
      _played += _second;
      _played < _longest ? _count() : _endAsTooLong();
    });
  }

  /// The most that [_played] may become.
  Duration get _longest {
    final declared = _declared;
    return declared == null
        ? session.limits.unknownLength
        : declared + session.limits.overrun;
  }

  void _endAsTooLong() {
    final declared = _declared;
    if (declared == null || _position >= declared - _endOfAd) return onEnded();
    onError(TimeoutException('The ad does not end', _longest), null);
  }

  void _stopTimers() {
    _stall?.cancel();
    _counter?.cancel();
  }

  void _readLength() {
    Duration? length;
    try {
      length = playback.duration;
    } catch (_) {
      // The same as not known.
    }
    if (length != null && length <= Duration.zero) length = null;
    if (length != null) {
      final first = _firstLength ??= length;
      if (length > first + _endOfAd) _lengthGrows = true;
    }
    _playerLength = _lengthGrows ? null : length;
    tracker.playerDuration = _playerLength;
  }

  bool get _isAtEnd {
    final length = _playerLength ?? _declared;
    return length != null &&
        _position > Duration.zero &&
        _position >= length - _endOfAd;
  }

  void _show() => session._show(
    AdPlaying(
      ad: tracker.ad,
      number: number,
      count: count,
      position: _position,
      duration: _playerLength ?? _declared,
      skipRemaining: tracker.skipRemaining(_position),
      paused: _paused,
      clickThroughUrl: _clickThroughUrl,
    ),
  );
}
