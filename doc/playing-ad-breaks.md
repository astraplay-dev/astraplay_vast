# Playing ad breaks

`AdSession` runs the breaks of one video. It asks the ad server, stops the
content, loads and plays each ad, sends the beacons and goes on with the content.

First, connect your player. `player`, `AdVideo` and their methods stand for your
own code.

```dart
import 'package:astraplay_vast/astraplay_vast.dart';

final class MyHost extends AdPlayerHost {
  // Pause it, or release it if the device cannot hold two videos.
  @override
  Future<void> pauseContent() => player.pause();

  // If you released it: make it again, seek to where it was, then play.
  @override
  Future<void> resumeContent() => player.play();

  @override
  Future<AdPlayback> loadAd(Uri url, VastMediaFile file) async {
    final video = AdVideo(url);
    try {
      // Your own limit, shorter than AdLimits.load.
      await video.load().timeout(const Duration(seconds: 8));
      return MyAd(video);
    } catch (_) {
      // A limit here too, or this call may never end.
      await video.release().timeout(
        const Duration(seconds: 1),
        onTimeout: () {},
      );
      rethrow;
    }
  }
}

final class MyAd extends AdPlayback {
  MyAd(this.video) {
    video.onChange = () {
      if (video.hasError) return reportError(video.error);
      if (video.isCompleted) return reportEnded();
      // Waiting for data is not a pause.
      if (video.isPlaying || !video.isBuffering) reportPlaying(video.isPlaying);
      reportPosition(video.position);
    };
  }

  final AdVideo video;

  @override
  Duration? get duration => video.duration;
  @override
  Future<void> play() => video.play();
  @override
  Future<void> pause() => video.pause();
  @override
  Future<void> dispose() {
    video.onChange = null;
    return video.release();
  }
}
```

**Do not report "not playing" while the player waits for data.** The session takes it
for a pause: it sends `pause` and `resume` beacons, and the `stall` limit does not
count. Look at the order of the reports of your player too. `video_player` on Android
says that the waiting is over just before it says that it plays, so the host in the
[README](https://github.com/astraplay-dev/astraplay_vast/blob/main/README.md) also
leaves out the report in between.

Then tell the session what the content does. Keep the session where your screen can
use it: `start()` completes only after the pre-roll.

```dart
final session = AdSession(
  host: MyHost(),
  breaks: parseVmap(xml).breaks, // Or [AdBreak.preRoll(adTagUrl)].
  selectFile: (files) => selectMediaFile(files, maxHeight: 1080),
  onError: (error, stackTrace) => log(error),
);

// Before the content. Use start(at: position) to resume in the middle.
if (await session.start()) player.play();

session.contentDuration = duration; // As soon as it is known.
session.contentPosition(position); // While the content plays.
session.contentSeek(from, to); // For each seek, before the next position.

// Each time the content ends. It gives false if the viewer went back meanwhile:
// keep the session then, and call it again at the next end.
if (await session.contentEnded()) closeVideo();

// When the video is closed.
await session.dispose();
```

And draw `session.state`. `session.states` is a stream of its changes.

```dart
switch (session.state) {
  case NoAd():
    // Only the content.
  case AdLoading():
    // A loading sign. There is no content on the screen.
  case AdPlaying(
    :final number,
    :final count,
    :final skipRemaining,
    :final paused,
  ):
    // "Ad 1 of 2", and a skip button that calls session.skip().
    // skipRemaining is null when the ad cannot be skipped.
    // If paused, a play button that calls session.resume().
}
```

**Always offer play while `paused` is true.** The player can pause by itself, and a
paused ad has no time limit. Without a button the viewer is stuck.

`AdState` is sealed, so that the compiler checks your `switch`. A new state in a
later version of this package is a breaking change.

`skip`, `pause`, `resume` and `click` are for the viewer. `click` sends the click
tracking; open `clickThroughUrl` of the state yourself.

See [`example/main.dart`](https://github.com/astraplay-dev/astraplay_vast/blob/main/example/main.dart) for a program that runs. The LG webOS example app in
[`astraplay_webos`](https://github.com/astraplay-dev/astraplay_webos) shows a host for the
`video_player` plugin.

## What the session does

- The ads of a mid-roll are looked for while the content still plays, and the state
  is `NoAd` until the content is stopped. A break with nothing to play never stops
  the content.
- While `start()` or `contentEnded()` waits, there is no content to show. So the
  state is `AdLoading` while the ads are looked for, with `number` and `count` `null`.
- The ads of a pod play in the order of their sequence. Without a pod, one ad
  plays.
- An ad that does not load or play sends its error beacon, and the next one
  follows. When all have failed, the content goes on.
- Breaks play one after the other. Between two that are both due, the content
  stays stopped and the state is `AdLoading`.
- While the content is stopped, reports of its position, its seeks and its end
  are ignored. You can release the player and make it again.
- `contentEnded()` completes with `false` if the viewer goes back meanwhile, so the
  sample above does not close the video. If a post-roll was already being looked for,
  it still plays, over the content that plays again. `resumeContent` follows it.
- **Remember the target of a seek in your host.** `contentSeek` is called before the
  player moves, so a break can pause the content at the old position.
  `resumeContent` must then go on from the target.
- The session does not know when the viewer pauses the content. A break whose ads are
  being looked for can start then, and the content plays after it.
- After several seeks in a row, only the last break of the newest one plays, unless
  you use `SeekPolicy.playAll`. A break whose ads are already looked for stays.
- `resumeContent` is called once after the break if `pauseContent` was called, but
  not when the content has ended.
- If `pauseContent` fails, no ad is played: the break gets error 900 and
  `resumeContent` is called. After the end of the content, the other post-rolls
  are dropped too.
- `pause()` also works before the ad is on the screen: the ad is loaded but does
  not start until `resume()`. If no ad of the break can be loaded, the content goes
  on, also while the viewer has paused.
- `AdLoading` has no `paused`. If the viewer can pause while an ad loads, remember it
  yourself until `AdPlaying` says it.
- `onError` gets every `VastError`, every time limit, and what your player threw.
- Breaks that cannot be played are in `session.unscheduled`. Look there if you
  want to log them; nothing else reports them.

Every step has a limit, so that the viewer is never stuck: see [Time limits](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/time-limits.md).

## When the viewer leaves the app

On Home, call `abandonBreak()`. It disposes the ad and drops the breaks that wait.
It sends no more beacons for them and does not call `resumeContent`, and
`start()` and `contentEnded()` complete with `false`. The dropped breaks do not
come back. When the viewer returns, start the content yourself and go on
reporting its position. If the content had already ended, call `contentEnded()` again
instead: the `false` of the first call did not close the video. An ad that was still loading is disposed when it arrives;
the future of `abandonBreak()` does not wait for that.

If you want to keep the ad instead, call `pause()`, and `resume()` later. Do that
only if your player keeps its video in the background. If it releases it, or the
system takes it, the ad fails, and when none is left the content is resumed behind
the Home screen. `abandonBreak()` is the better choice then. If you do neither, the
ad fails once it has stood still for the `stall` limit.
