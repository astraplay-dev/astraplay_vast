# Without the session

You can do it all yourself with the parts that the session uses. In short, for
one break:

```dart
final breakTracker = AdBreakTracker(adBreak);
final result = await VastResolver().resolve(Uri.parse(replaceMacros(adTagUrl)));
// Only the first error of a break is sent.
for (final error in result.errors) {
  breakTracker.onError(error.code);
}
if (result.ads.isEmpty) return;

breakTracker.onBreakStart();
// The ads of a pod come first, in playing order. Without a pod, play one.
final pod = result.ads.where((ad) => ad.sequence != null).toList();
for (final ad in pod.isEmpty ? result.ads.take(1) : pod) {
  // One tracker for the ad, from loading to its end.
  final tracker = AdTracker(ad);
  final file = selectMediaFile(tracker.creative?.mediaFiles ?? const []);
  if (file == null) {
    tracker.onError(403);
    breakTracker.onError(403);
    continue;
  }
  final url = replaceMacros(file.url);
  tracker.assetUrl = url;
  // Play url. Call tracker.onPosition, onPause, onResume and onComplete, or
  // onSkip when tracker.canSkip(position), or onError(405).
}
breakTracker.onBreakEnd();
```

The parts:

- `VastResolver`: [Follow wrappers](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/wrappers.md)
- `selectMediaFile`: [Choose a media file](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/media-files.md)
- `AdTracker` and `AdBreakTracker`: [Tracking](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/tracking.md)
- `replaceMacros`: [Macros](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/macros.md)
- `AdBreakScheduler`: [Ad breaks with VMAP](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/vmap-schedules.md)
