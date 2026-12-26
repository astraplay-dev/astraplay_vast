# Requests

**Your own `fetch`, `ping` and `onErrorUrl` must enforce their own limits.** The
resolver stops waiting for `fetch` after `timeout`, but it cannot stop your
download. `maxResponseBytes` and the limit of 6 pings are for the defaults only.

**User agent.** On a device, the default requests have the `User-Agent` of
`dart:io`, such as `Dart/3.12 (dart:io)`. Some ad servers use this header to
choose or refuse ads. To set your own and keep the limits, run your player code
like this. Return a new client each time, because it is closed after one request.

```dart
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

void main() => http.runWithClient(
  startPlayer,
  () => IOClient(HttpClient()..userAgent = 'MyTvApp/1.0'),
);
```

It holds for requests that start in that zone. A callback that reaches you from
outside it uses the default client again. In a browser, the browser sets the
header.

**Web.** A browser lets the resolver read an ad tag only if the ad server allows
your site with CORS headers. Beacons are sent without that, but their answer
cannot be read, and it is not needed. An `https` page cannot request `http` URLs.

**Private addresses.** Ad tags, wrappers, redirects and beacons can point to any
host, also to `localhost` and to devices in the home network. The package does
not filter them. If that matters to you, check the address in your own `fetch`,
`ping` and `onErrorUrl`, and check each redirect too.
