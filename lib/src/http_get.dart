/// The default HTTP requests. Not exported.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// The body found at [url]. Throws if the status is not 2xx, if the body has
/// more than [maxBytes] bytes, or if it is not complete within [timeout].
Future<String> httpFetch(
  Uri url, {
  required Duration timeout,
  required int maxBytes,
}) => _get(url, timeout, (response) async {
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw http.ClientException('HTTP ${response.statusCode}', url);
  }
  final body = BytesBuilder(copy: false);
  await for (final chunk in response.stream) {
    if (body.length + chunk.length > maxBytes) {
      throw http.ClientException('The body is over $maxBytes bytes', url);
    }
    body.add(chunk);
  }
  final bytes = body.takeBytes();
  // VAST is normally UTF-8, often without saying so in the headers.
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return http.Response.bytes(
      bytes,
      response.statusCode,
      headers: response.headers,
    ).body;
  }
});

/// How many pings may run at the same time.
const _maxPings = 6;

int _runningPings = 0;
final _waitingPings = Queue<Completer<void>>();

/// A GET of [url] whose answer does not matter: the body is not read. It never
/// throws.
///
/// At most 6 run at the same time, counted over the whole isolate. The others
/// wait for their turn, in order, and [timeout] starts with that turn.
Future<void> httpPing(Uri url, Duration timeout) async {
  if (_runningPings < _maxPings) {
    _runningPings++;
  } else {
    final turn = Completer<void>();
    _waitingPings.add(turn);
    await turn.future;
  }
  try {
    await _get(url, timeout, (_) async {});
  } catch (_) {
  } finally {
    // The place goes to the next one, or becomes free.
    if (_waitingPings.isEmpty) {
      _runningPings--;
    } else {
      _waitingPings.removeFirst().complete();
    }
  }
}

/// Sends a GET and gives the answer to [read]. However it ends, also after
/// [timeout], what is left of the request is aborted.
///
/// `Future.timeout` alone would let the download go on.
Future<T> _get<T>(
  Uri url,
  Duration timeout,
  Future<T> Function(http.StreamedResponse response) read,
) async {
  final client = http.Client();
  final abort = Completer<void>();
  Future<T> run() async => read(
    await client.send(
      http.AbortableRequest('GET', url, abortTrigger: abort.future),
    ),
  );
  try {
    return await run().timeout(timeout);
  } finally {
    abort.complete();
    client.close();
  }
}
