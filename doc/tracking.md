# Tracking

An `AdSession` does all of this for you. Read this page if you use the trackers
yourself, or want to know when a beacon is sent.

- Create one `AdTracker` for each time an ad is played, before you load its
  media file.
- The first `onPosition` above zero sends the impression, `creativeView` and
  `start`.
- Quartiles and `progress` entries passed in one step are sent in time order. A
  position that goes back sends nothing again.
- The impression, `creativeView`, `start`, the quartiles, `complete`, `skip`
  and the error URLs are sent once. Pause, resume, mute, unmute and clicks can repeat.
- `onComplete` first sends what was not sent: the impression, `creativeView`,
  `start`, the quartiles and the `progress` entries within the duration.
- Nothing is sent after `onComplete`, `onSkip` or `onError`.
- `onSkip` before playback began sends nothing. `onError` before it sends only
  the error URLs.
- `onPause` within 500 ms of the duration, before or after it, sends nothing,
  because players pause as a video ends and declared durations are rounded.
- `onMute` before playback began sends `mute` after `start`. If `onUnmute`
  comes before playback, neither is sent.
- `duration` is that of the VAST response, or else `playerDuration`. Set
  `playerDuration` as soon as your player knows the length, also during
  playback. With neither, the quartiles are sent by `onComplete`.
- A tracker follows one creative: the first with media files.
- `onClick` sends click tracking only. Open `clickThroughUrl` yourself.
- Other events that are not named above are not sent. They
  are in `trackingEvents` if you need them.
- Beacons are plain GET requests that are not waited for or tried again. A
  failure is ignored. Pass `ping` to send them your own way, and `clock` and
  `random` for tests.
- The default ping does not read the answer, and gives up after 5 seconds. At
  most 6 run at the same time, for all trackers and resolvers together. The rest
  wait in order, so slow servers can delay later beacons.

`AdBreakTracker` sends `breakStart`, `breakEnd` and `error` of a VMAP break, each
once. `onBreakEnd` sends nothing if `onBreakStart` was not called.

The macros in the URLs are filled in: see [Macros](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/macros.md).
