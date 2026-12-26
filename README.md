<img src="https://raw.githubusercontent.com/astraplay-dev/astraplay_vast/assets/0.1.0/logo.png" width="240" alt="AstraPlay">

# astraplay_vast

Reads VAST and VMAP video ads, plays them through your own player and sends the
tracking beacons, in pure Dart; it is not a player and draws nothing on the screen.

[![pub version](https://img.shields.io/pub/v/astraplay_vast)](https://pub.dev/packages/astraplay_vast)
[![pub points](https://img.shields.io/pub/points/astraplay_vast)](https://pub.dev/packages/astraplay_vast/score)
[![CI](https://github.com/astraplay-dev/astraplay_vast/actions/workflows/ci.yml/badge.svg)](https://github.com/astraplay-dev/astraplay_vast/actions/workflows/ci.yml)
[![License: BSD-3-Clause](https://img.shields.io/badge/license-BSD--3--Clause-blue)](https://github.com/astraplay-dev/astraplay_vast/blob/main/LICENSE)

<img src="https://raw.githubusercontent.com/astraplay-dev/astraplay_vast/assets/0.1.0/flow.png" width="960" alt="Flow of one ad from left to right: the ad server answers, the response is parsed, its ad breaks are scheduled, wrappers are followed, a media file is chosen, your player plays it and the beacons are sent">

You give it a small class that drives your player, and you draw the ad bar. The
package decides what to play and when, and goes back to the content afterwards,
also when an ad or an ad server fails. It does not need Flutter.

## Install

```sh
dart pub add astraplay_vast
```

This adds `astraplay_vast: ^0.1.0` to your `pubspec.yaml`. It needs Dart 3.12 or
later.

## Quick start

Parse one VAST response and choose the file to play:

```dart
import 'package:astraplay_vast/astraplay_vast.dart';

const xml = '''
<VAST version="4.2"><Ad><InLine><AdTitle>Spring sale</AdTitle><Creatives>
  <Creative><Linear><Duration>00:00:15</Duration><MediaFiles>
    <MediaFile type="video/mp4">https://cdn.example.com/ad.mp4</MediaFile>
  </MediaFiles></Linear></Creative>
</Creatives></InLine></Ad></VAST>''';

void main() {
  for (final ad in parseVast(xml).ads) {
    final video = ad.creatives.first;
    print('${ad.title}, ${video.duration?.inSeconds} s');
    print(selectMediaFile(video.mediaFiles)?.url);
  }
}
```

It prints:

```text
Spring sale, 15 s
https://cdn.example.com/ad.mp4
```

To load an ad tag from a server and follow its wrappers, use
[`VastResolver`](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/wrappers.md).

## Play ad breaks

`AdSession` runs the ad breaks of one video. It asks the ad server, stops the
content, loads and plays each ad, sends the beacons and goes on with the content.

<img src="https://raw.githubusercontent.com/astraplay-dev/astraplay_vast/assets/0.1.0/timeline.png" width="960" alt="Timeline of a video with a pre-roll, a mid-roll and a post-roll, and below it the beacons that are sent from the start to the end of one ad">

### 1. Connect your player

This host uses the Flutter plugin `video_player`. Any other player works the same
way: load, play, pause, release, and report what happens.

```dart
import 'package:astraplay_vast/astraplay_vast.dart';
import 'package:video_player/video_player.dart';

final class MyHost extends AdPlayerHost {
  MyHost(this.content);

  final VideoPlayerController content;

  /// Draw it with `VideoPlayer(ad)` while the state is `AdPlaying`.
  VideoPlayerController? ad;

  @override
  Future<void> pauseContent() => content.pause();
  @override
  Future<void> resumeContent() => content.play();

  @override
  Future<AdPlayback> loadAd(Uri url, VastMediaFile file) async {
    final video = ad = VideoPlayerController.networkUrl(url);
    try {
      // Shorter than AdLimits.load, so that the next ad can be tried.
      await video.initialize().timeout(const Duration(seconds: 8));
      return MyAd(video);
    } catch (_) {
      const limit = Duration(seconds: 1);
      await video.dispose().timeout(limit, onTimeout: () {});
      rethrow;
    }
  }
}

final class MyAd extends AdPlayback {
  MyAd(this.video) {
    video.addListener(_report);
  }

  final VideoPlayerController video;
  bool _wasBuffering = false;

  void _report() {
    final value = video.value;
    if (value.hasError) return reportError(value.errorDescription ?? 'error');
    if (value.isCompleted) return reportEnded();
    // Waiting for data is not a pause. On Android `isPlaying` is false then, and
    // becomes true just after `isBuffering` has become false.
    final waits = value.isBuffering || _wasBuffering;
    _wasBuffering = value.isBuffering;
    if (value.isPlaying || !waits) reportPlaying(value.isPlaying);
    reportPosition(value.position);
  }

  @override
  Duration? get duration => video.value.duration;
  @override
  Future<void> play() => video.play();
  @override
  Future<void> pause() => video.pause();
  @override
  Future<void> dispose() {
    video.removeListener(_report);
    return video.dispose();
  }
}

/// Plays [content], already initialized, with the ad breaks of [session].
Future<void> playWithAds(
  AdSession session,
  VideoPlayerController content,
) async {
  session.contentDuration = content.value.duration;
  var ending = false;
  content.addListener(() async {
    session.contentPosition(content.value.position);
    if (!content.value.isCompleted || ending) return;
    ending = true;
    // False if the viewer went back meanwhile. The content can end again then.
    if (await session.contentEnded()) await session.dispose();
    ending = false;
  });
  if (await session.start()) await content.play();
}
```

Your screen makes the host and the session and keeps both, so that it can draw
them and pass on the remote control, also during a pre-roll:

```dart
final host = MyHost(content);
final session = AdSession(host: host, breaks: [AdBreak.preRoll(adTagUrl)]);
playWithAds(session, content); // For a schedule: parseVmap(xml).breaks.
```

Call `session.contentSeek(from, to)` for each seek, before the player moves, and
remember the target: `resumeContent` must go on from there. If the device cannot
hold two videos, release the content in `pauseContent` and make it again in
`resumeContent`. Call `session.dispose()` when the screen closes.

### 2. Draw the state

`session.state` says what to show, and `session.states` is a stream of its changes.

```dart
String label(AdState state) => switch (state) {
  NoAd() => '', // Only the content.
  AdLoading() => 'Loading', // There is no content on the screen.
  AdPlaying(paused: true) => 'Play', // Calls session.resume().
  AdPlaying(canSkip: true) => 'Skip', // Calls session.skip().
  AdPlaying(:final number, :final count) => 'Ad $number of $count',
};
```

**Always offer play while `paused` is true.** The player can pause by itself, and a
paused ad has no time limit. Without a button the viewer is stuck.

`skip`, `pause`, `resume` and `click` are for the viewer. When the viewer leaves
the app, call `abandonBreak()`:
[Playing ad breaks](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/playing-ad-breaks.md)
says how to go on when the viewer returns.
[`example/main.dart`](https://github.com/astraplay-dev/astraplay_vast/blob/main/example/main.dart)
is a whole program that runs without a player and prints each step.

### Beacons of one ad

`AdSession` sends these by itself. Each one goes out if the response has a URL for
it, those of the wrappers included.

| Moment | Beacons |
|---|---|
| A VMAP break begins, before its first ad loads | `breakStart` |
| First position above zero | impression, `creativeView`, `start` |
| 25 %, 50 %, 75 % of the ad | `firstQuartile`, `midpoint`, `thirdQuartile` |
| The offset of a `progress` entry | `progress` |
| The ad ends | `complete` |
| The viewer skips, instead of `complete` | `skip` |
| The viewer pauses, resumes or selects the ad | `pause`, `resume`, click tracking |
| The player reports that the sound goes off or on | `mute`, `unmute` |
| The ad fails | error URLs, with the VAST error code; VMAP `error` |
| The VMAP break is over | `breakEnd` |

## Options

`AdSession`:

| Name | Type | Default | Meaning |
|---|---|---|---|
| `host` | `AdPlayerHost` | required | Your player |
| `breaks` | `List<AdBreak>` | required | The schedule |
| `seekPolicy` | `SeekPolicy` | `playLast` | After a seek forward, play the last break passed or, with `playAll`, every one |
| `limits` | `AdLimits` | [see the page](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/time-limits.md) | How long each step may take |
| `resolver` | `VastResolver?` | its own | Loads ad tags and follows wrappers |
| `selectFile` | `VastMediaFile? Function(List<VastMediaFile>)` | `selectMediaFile` | Picks the video of an ad |
| `ping` | `BeaconSender?` | HTTP GET | Sends one beacon |
| `clock` | `DateTime Function()?` | `DateTime.now` | The time for `[TIMESTAMP]` |
| `random` | `Random?` | `Random()` | The digits for `[CACHEBUSTING]` |
| `onError` | `void Function(Object, StackTrace)?` | none | Gets every error, for logs |

`selectMediaFile`:

| Name | Type | Default | Meaning |
|---|---|---|---|
| `maxWidth` | `int` | 3840 | Widest picture, in pixels |
| `maxHeight` | `int` | 2160 | Tallest picture, in pixels |
| `maxBitrate` | `int?` | none | Highest bitrate, in kbps |
| `types` | `List<String>` | MP4 and HLS | MIME types that your player can play |

## Supported

The version is the first VAST version that defines the element. VAST 2.0, 3.0 and
4.x are read. What is not supported is dropped, and you get no message about it,
except where the table says so. If your ad contract needs one of these, this
package is not enough.

| Element or feature | Version | Supported |
|---|---|---|
| `InLine` ads with `Linear` creatives | VAST 2.0 | yes |
| `Wrapper` chains | VAST 2.0 | yes |
| `MediaFile`: progressive MP4 and HLS | VAST 2.0 | yes |
| `Impression`, `Error`, `TrackingEvents` | VAST 2.0 | yes, for the events listed above |
| `ClickThrough`, `ClickTracking` | VAST 2.0 | yes; your app opens the page |
| Ad pods (`sequence`) | VAST 3.0 | yes |
| `skipoffset` and `progress`, as time or percentage | VAST 3.0 | yes |
| `followAdditionalWrappers`, `allowMultipleAds`, `fallbackOnNoAd` | VAST 3.0 | yes |
| `NonLinearAds` and `CompanionAds` | VAST 2.0 | no |
| `CustomClick`, `AdParameters`, `Extensions` | VAST 2.0 | no |
| VPAID and other interactive ads | VAST 2.0 | no; such files are never picked |
| `Icons` (AdChoices) | VAST 3.0 | no |
| `AdVerifications` (Open Measurement, OMID) | VAST 4.x | no |
| `ViewableImpression`, `UniversalAdId` | VAST 4.x | no |
| `Mezzanine`, `InteractiveCreativeFile`, `ClosedCaptionFiles` | VAST 4.x | no |
| `AdBreak` at `start`, `end`, a time or a percentage | VMAP 1.0 | yes |
| `AdTagURI` and VAST inside the VMAP document | VMAP 1.0 | yes |
| `breakStart`, `breakEnd`, `error` tracking | VMAP 1.0 | yes |
| `repeatAfter` | VMAP 1.0 | yes, from 1 second |
| Breaks at a cue point (`#n`), or only `nonlinear` or `display` | VMAP 1.0 | no; listed in `session.unscheduled` |
| `CustomAdData` | VMAP 1.0 | no; the break is left out |

## More

| Page | About |
|---|---|
| [Playing ad breaks](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/playing-ad-breaks.md) | A host for any player, what the session does, leaving the app |
| [Time limits](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/time-limits.md) | `AdLimits`, and the longest wait before a pre-roll |
| [Tracking](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/tracking.md) | When `AdTracker` and `AdBreakTracker` send what |
| [Macros](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/macros.md) | Which macros are replaced, and in which URLs |
| [Media files](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/media-files.md) | How a file is chosen |
| [Wrappers](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/wrappers.md) | `VastResolver`, its limits and error codes |
| [VMAP schedules](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/vmap-schedules.md) | `parseVmap`, `AdBreakScheduler`, seeks and resuming |
| [Parsing](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/parsing.md) | `parseVast`, and what happens to bad input |
| [Requests](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/requests.md) | User agent, web and CORS, private addresses |
| [Without the session](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/without-the-session.md) | Running a break with the parts alone |

## Related packages

| Package | What it is |
|---|---|
| [`astraplay`](https://pub.dev/packages/astraplay) | Player controls for Flutter TV apps |
| [`astraplay_webos`](https://github.com/astraplay-dev/astraplay_webos) | `video_player` backend for LG webOS TVs |
| `astraplay_vast` | VAST and VMAP ads in pure Dart (this package) |

## Contributing

Report a problem in the
[issue tracker](https://github.com/astraplay-dev/astraplay_vast/issues), if you can
with the VAST or VMAP document that shows it. Before a pull request, run
`dart format .`, `dart analyze` and `dart test`.

## Licence

BSD 3-Clause. See [LICENSE](https://github.com/astraplay-dev/astraplay_vast/blob/main/LICENSE).
