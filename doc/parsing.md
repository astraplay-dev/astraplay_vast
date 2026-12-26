# Parsing

```dart
import 'package:astraplay_vast/astraplay_vast.dart';

final document = parseVast(xml);

for (final ad in [...document.pod, ...document.standaloneAds]) {
  switch (ad) {
    case VastInLine():
      for (final creative in ad.creatives) {
        print(creative.duration);
        print(creative.mediaFiles.map((file) => file.url));
      }
    case VastWrapper():
      print(ad.adTagUrl);
  }
}
```

What you get: inline ads and wrappers, ad pods, linear creatives, media files,
tracking events, click URLs and skip offsets.

## Bad input

`parseVast` throws `VastParseException` only when the text is not well formed
XML, or when the root element is not `VAST`.

Other problems do not stop the parse:

- Unknown elements, namespaces and extensions are ignored.
- A URL must be `http` or `https` with a host. `//host/path` is read as
  `https://host/path`. A bad URL is left out.
- URLs are kept as `String`, exactly as written, so macros such as
  `%%CACHEBUSTER%%` are not changed by the parser.
- A media file without a good URL is left out.
- A bad time or percentage becomes `null`. A `progress` event without a good
  offset is left out.
- An `Ad` with no `InLine` or `Wrapper` is left out. A wrapper with no good
  `VASTAdTagURI` is kept, and its `adTagUrl` is `null`.

## What is dropped

These parts of a VAST response are dropped, and you get no message about them:

- `AdVerifications` (Open Measurement, OMID)
- `ViewableImpression`
- `Icons` (AdChoices)
- `UniversalAdId`
- NonLinear and Companion creatives

VPAID and other interactive ads are not supported. If your ad contract needs
one of these, this package is not enough.
