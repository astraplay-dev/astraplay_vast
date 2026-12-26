# Follow wrappers

`VastResolver` gives you only inline ads. The impressions, error URLs, click
tracking and tracking events of the wrappers are added to each ad.

```dart
final url = Uri.parse(replaceMacros(adTagUrl));
final result = await VastResolver().resolve(url);

for (final ad in result.ads) {
  print(ad.title);
}
for (final error in result.errors) {
  print('${error.code}: ${error.message}');
}
```

- `resolve` does not throw for a bad response. It reports a `VastError` and
  calls the error URLs with `[ERRORCODE]` replaced.
- `resolveXml` and `resolveDocument` do the same for a response you have.
- `followWrappers` and `allowMultipleAds` of these methods take the
  `followRedirects` and `allowMultipleAds` of a VMAP `AdSource`. `false` for the
  first gives code 302 for a wrapper. `null` allows both.
- The codes are 100 (not VAST), 300 (wrapper without a tag URL), 301 (timeout,
  unreachable or too large), 302 (wrapper limit) and 303 (no ads, also for a
  blank body or HTTP 204).
- By default it follows 5 wrappers in a chain, reads at most 50 ad tags in one
  call, and waits 5 seconds for each request. The wait is not a limit on the
  whole call.
- A response over `maxResponseBytes` (5 MB by default) is given up. On that and
  on a timeout, the connection is closed.
- In one call, the same error URL is sent only once for each code, and at most
  100 error URLs are sent. So a wrapper with several children that fail in the
  same way gets one error beacon.
- The error URLs of a wrapper are also part of each of its ads. When several of
  these fail in the player, each one sends them again.
- `maxRequests` or `maxResponseBytes` below 1 is an `ArgumentError`.
- A result has at most one pod: that of the first response, or else the first
  one behind its wrappers. Ads of other pods have no sequence.
- One failed ad does not lose the others.
- `followAdditionalWrappers="false"` stops at the next response. A wrapper found
  there is reported with code 302.
- `allowMultipleAds="false"` takes only the first ad that is not in a pod. A
  wrapper without the attribute is treated as `true`.
- `fallbackOnNoAd="true"` on a wrapper in a pod lets an ad outside the pod take
  its place when it gives nothing. If that ad is a wrapper that leads to several
  ads, only those needed for the place are kept: its pod, or else its first ad.
  The others are dropped without an error.

Pass `fetch` to read URLs your own way, and `onErrorUrl` to send error URLs
yourself.

An `AdSession` makes its own resolver, and sends no error URLs after a break was
ended early. It cannot do that for a resolver that you give it: that one can still
send some after `dispose()`, `abandonBreak()` or the `resolve` limit.
