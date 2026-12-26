# Time limits

`AdLimits` holds the time limits of an `AdSession`. After each one the session goes on
by itself.

| Limit | Default | For | Then |
|---|---|---|---|
| `resolve` | 10 s | finding the ads of one break | the break is dropped, error 301 |
| `load` | 10 s | `loadAd` | the ad fails, error 402, and the break ends |
| `waitForAd` | 20 s | a break to show its first ad, and the next one after each ad that has played, however many are tried | the break ends |
| `stall` | 10 s | an ad that is not paused and gets no further | the ad fails, error 405 |
| `host` | 5 s | `pauseContent`, `resumeContent` and `dispose` | the session goes on without the answer |
| `overrun` | 30 s | an ad that plays longer than the VAST response says | the ad is ended |
| `unknownLength` | 5 min | an ad with no length in the VAST response | the ad is ended as complete |

- **The longest wait before a pre-roll.** With the defaults, the first ad begins
  after at most 35 s: `resolve` (10 s), `pauseContent` (5 s) and `waitForAd` (20 s).
  If there is none by then, `start()` completes after at most 45 s: a `dispose` and
  a `resumeContent` that hang can add 5 s each. Each further break before the
  content has its own `resolve` and `waitForAd`. Set lower limits if this is too long
  for your viewers.
- An ad that stops within 500 ms of its end without saying so counts as complete.
  So does one that is ended by `overrun`, if it got to its declared end; if not,
  it gets error 405. The length that the player reports does not count here.
- An ad that is paused has no limit, and paused time does not count. `waitForAd`
  stands still while the viewer has paused, but each `loadAd` keeps its own limit. If
  the player does not follow the pause and the ad gets further, that does count.
- Dart cannot cancel a call. When `loadAd` passes its limit, your player may still
  be loading while the content goes on. The session loads no other ad until that
  call ends: a break that is due before that is dropped with error 900. An ad that
  arrives late is disposed at once. So give `loadAd` a shorter limit of its own, as
  in [Playing ad breaks](https://github.com/astraplay-dev/astraplay_vast/blob/main/doc/playing-ad-breaks.md); then the next ad of the break can be tried.
- **If a `loadAd` call never ends, no more ads play in this session.** Every later
  break is dropped, and the content plays without ads.
- In the same way, a `pauseContent` that is late can finish after `resumeContent`
  was called. The last call must win.
- A `resumeContent` that takes longer than `host` is only reported to `onError`. It is
  not called again, so your host must carry on with it.
