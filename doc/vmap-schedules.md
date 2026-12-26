# Ad breaks with VMAP

`parseVmap` reads the schedule. This package does not download it: your app
fetches the VMAP document, with its own timeout and size limit, and must catch
`VmapParseException`.

`AdSession` uses an `AdBreakScheduler`, and you can also use one alone. It has no
timers and plays nothing: you tell it what the player does, and it returns the
breaks to play.

```dart
VmapDocument vmap;
try {
  vmap = parseVmap(xml);
} on VmapParseException {
  vmap = VmapDocument(); // Play the content without ads.
}
final scheduler = AdBreakScheduler(vmap.breaks);

play(scheduler.preRolls());

// When the player knows the length. Percentage breaks wait for it.
scheduler.contentDuration = duration;

// While the content plays.
play(scheduler.onPosition(position));

// For each seek, before the next onPosition.
play(scheduler.onSeek(from, to));

// After the content.
play(scheduler.onContentEnded());
```

Here `play` is your code: it plays the breaks one after the other.

The scheduler works like this:

- Only breaks whose `breakType` includes `linear` are scheduled. A break with a
  missing or empty `breakType` counts as linear.
- A break at `start`, `00:00:00` or `0%` is a pre-roll. One at `end` or `100%`
  is a post-roll.
- Each break is given once, also after a seek back. To watch the content again
  with its ads, create a new scheduler.
- A seek forward gives only the last break passed (`SeekPolicy.playLast`). Use
  `SeekPolicy.playAll` to get every one. Breaks at the same time stay together.
- To resume, set `contentDuration`, call `preRolls()` and then
  `onSeek(Duration.zero, position)`. You get the pre-roll and then the last
  missed mid-roll. Without the duration, with `playLast`, percentage breaks
  before the position are skipped; with `playAll` they are given once the
  duration is known. Call `onSeek` even if your player only reports the new
  position, because players often report 0 first. To skip the missed mid-rolls, ignore
  what `onSeek` returns. A first `onPosition` in the middle is also treated as a
  resume.
- A percentage break that playback played through before the duration was
  known is given at the next `onPosition`. With `playLast`, one that was jumped
  over is dropped: by any `onSeek`, or by a resume that already gave a break.
- `repeatAfter` repeats a mid-roll or pre-roll until the end of the content.
  Several repeats passed at once give the break one time. A `repeatAfter` under
  1 second is ignored, and the break plays once.
- A mid-roll that playback never reached is not given at the end.
- Breaks that are not `linear`, and `#n` breaks, which need cue points that the
  player does not give, are in `unscheduled`.

`parseVmap` throws `VmapParseException` for bad XML or a root that is not
`VMAP`. A break with no usable `timeOffset` or ad source is left out, and so is
a `CustomAdData` source.
