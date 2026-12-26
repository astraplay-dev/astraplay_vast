## 0.1.0

First release: a pure Dart library for VAST and VMAP video ads. It does not need
Flutter and has no player or views of its own; you connect your player.

### Added

- Parsing of VAST 2.0, 3.0 and 4.x responses: inline ads, wrappers and ad pods.
- Model of linear creatives, media files, tracking events, click URLs and skip offsets.
- Wrapper resolution with `VastResolver`, with timeout, depth and size limits.
- Parsing of VMAP 1.0 ad schedules with `parseVmap`.
- Scheduling of pre-roll, mid-roll, post-roll and repeating breaks with `AdBreakScheduler`.
- `AdSession`, which runs the ad breaks of a video through your own player.
- `AdPlayerHost` and `AdPlayback`, the two classes that connect your player.
- A sealed `AdState` to draw the ad bar from, with skip, pause, resume and click.
- Time limits (`AdLimits`) so that a failing ad or server does not hold up the content.
- `AdBreak.preRoll` for a single ad tag without a VMAP schedule.
- Impression, tracking, click and error beacons with `AdTracker`.
- VMAP `breakStart`, `breakEnd` and `error` tracking with `AdBreakTracker`.
- VAST and VMAP macro replacement with `replaceMacros`.
- Selection of a progressive MP4 or HLS media file with `selectMediaFile`.
