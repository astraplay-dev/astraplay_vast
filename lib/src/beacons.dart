import 'dart:async';
import 'dart:math';

import 'http_get.dart';
import 'vast/macros.dart';

/// Requests the beacon at [url], its macros already replaced.
///
/// Nothing waits for it, and what it throws is ignored.
typedef BeaconSender = FutureOr<void> Function(Uri url);

/// Gives [url] to [sender]. It never throws. A URL that does not parse is left
/// out. Not exported.
void sendBeacon(String url, BeaconSender sender) {
  final uri = Uri.tryParse(url);
  if (uri == null) return;
  // There is no error zone here: a callback could not await a future from
  // outside one.
  try {
    final Object? result = sender(uri);
    if (result is Future) result.ignore();
  } catch (_) {}
}

/// Fills in the macros of beacons and sends them, for the trackers. Not
/// exported.
final class Beacons {
  /// Creates a sender. `null` gives the default of each value.
  Beacons({
    BeaconSender? ping,
    DateTime Function()? clock,
    Random? random,
    this._contentPlayhead,
  }) : _ping = ping ?? _defaultPing,
       _clock = clock ?? DateTime.now,
       _random = random ?? Random();

  final BeaconSender _ping;
  final DateTime Function() _clock;
  final Random _random;
  final Duration? Function()? _contentPlayhead;

  /// Sends [urls] in order.
  void send(
    Iterable<String> urls, {
    int? errorCode,
    String? errorMessage,
    Duration? adPlayhead,
    String? assetUrl,
  }) {
    for (final url in urls) {
      sendBeacon(
        replaceMacros(
          url,
          errorCode: errorCode,
          errorMessage: errorMessage,
          contentPlayhead: usesContentPlayhead(url) ? _contentPosition() : null,
          adPlayhead: adPlayhead,
          assetUrl: assetUrl,
          timestamp: _clock(),
          random: _random,
        ),
        _ping,
      );
    }
  }

  /// A callback of the host that fails must not lose a beacon.
  Duration? _contentPosition() {
    try {
      return _contentPlayhead?.call();
    } catch (_) {
      return null;
    }
  }
}

Future<void> _defaultPing(Uri url) => httpPing(url, const Duration(seconds: 5));
