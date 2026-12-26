@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:astraplay_vast/astraplay_vast.dart';
import 'package:astraplay_vast/src/http_get.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:test/test.dart';

/// A local server that never finishes an answer.
class EndlessServer {
  EndlessServer._(this._server, this._sendsBody) {
    _server.listen(_serve);
  }

  /// With [sendsBody] it sends headers and then data without end. Without it,
  /// it takes the request and stays silent.
  static Future<EndlessServer> start({required bool sendsBody}) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final endless = EndlessServer._(server, sendsBody);
    addTearDown(endless._stop);
    return endless;
  }

  final ServerSocket _server;
  final bool _sendsBody;
  final _sockets = <Socket>[];
  final _requested = Completer<void>();
  final _closed = Completer<void>();
  bool _stopped = false;

  Uri get url => Uri.parse('http://127.0.0.1:${_server.port}/x');

  /// Completes when the client has closed its connection.
  Future<void> get closed => _closed.future.timeout(
    const Duration(seconds: 3),
    onTimeout: () => fail('the connection is still open'),
  );

  Future<void> get requested => _requested.future;

  void _serve(Socket socket) {
    _sockets.add(socket);
    void close([Object? _]) {
      if (!_closed.isCompleted) _closed.complete();
    }

    socket.done.then(close, onError: close);
    socket.listen(
      (_) {
        if (_requested.isCompleted) return;
        _requested.complete();
        if (_sendsBody) socket.addStream(_answer()).then(close, onError: close);
      },
      onDone: close,
      onError: close,
    );
  }

  Stream<List<int>> _answer() async* {
    yield ascii.encode('HTTP/1.1 200 OK\r\nContent-Type: text/xml\r\n\r\n');
    final chunk = List.filled(64 * 1024, 32);
    while (!_stopped) {
      yield chunk;
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  Future<void> _stop() async {
    _stopped = true;
    for (final socket in _sockets) {
      socket.destroy();
    }
    await _server.close();
  }
}

List<int> codes(VastResult result) => [for (final e in result.errors) e.code];

AdTracker trackerFor(List<String> clicks) =>
    AdTracker(ResolvedAd(creatives: [VastLinear(clickTrackingUrls: clicks)]));

void main() {
  group('the default fetch closes the connection', () {
    for (final sendsBody in [true, false]) {
      test(
        'on timeout, ${sendsBody ? 'with an endless body' : 'with no '
                  'answer'}',
        () async {
          final server = await EndlessServer.start(sendsBody: sendsBody);
          final resolver = VastResolver(
            timeout: const Duration(milliseconds: 300),
            maxResponseBytes: 1 << 40,
          );
          expect(codes(await resolver.resolve(server.url)), [301]);
          await server.closed;
        },
      );
    }

    test('when the body passes maxResponseBytes', () async {
      final server = await EndlessServer.start(sendsBody: true);
      final resolver = VastResolver(
        timeout: const Duration(seconds: 20),
        maxResponseBytes: 200000,
      );
      final result = await resolver.resolve(server.url);
      expect(codes(result), [301]);
      expect(result.errors.single.message, contains('200000 bytes'));
      await server.closed;
    });

    test('when the body passes the default of 5 MB', () async {
      final server = await EndlessServer.start(sendsBody: true);
      final resolver = VastResolver(timeout: const Duration(seconds: 20));
      expect(codes(await resolver.resolve(server.url)), [301]);
      await server.closed;
    });
  });

  group('the default ping closes the connection', () {
    test('after the headers, without reading the body', () async {
      final server = await EndlessServer.start(sendsBody: true);
      final watch = Stopwatch()..start();
      trackerFor(['${server.url}']).onClick();
      await server.requested;
      await server.closed;
      // Well before its timeout of 5 seconds.
      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('on timeout', () async {
      final server = await EndlessServer.start(sendsBody: false);
      await httpPing(server.url, const Duration(milliseconds: 300));
      await server.closed;
    });
  });

  test('HTTP 204 is code 303', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      request.response.statusCode = HttpStatus.noContent;
      request.response.close();
    });
    final url = Uri.parse('http://127.0.0.1:${server.port}/x');
    expect(codes(await VastResolver().resolve(url)), [303]);
  });

  test('runWithClient sets the user agent, as doc/requests.md says', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final agents = <String?>[];
    server.listen((request) {
      agents.add(request.headers.value(HttpHeaders.userAgentHeader));
      request.response.close();
    });
    final url = Uri.parse('http://127.0.0.1:${server.port}/x');
    await http.runWithClient(() async {
      await VastResolver().resolve(url);
      await httpPing(url, const Duration(seconds: 5));
    }, () => IOClient(HttpClient()..userAgent = 'MyTvApp/1.0'));
    expect(agents, ['MyTvApp/1.0', 'MyTvApp/1.0']);
  });

  test('six default pings run at a time, and the rest follow', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final waiting = <HttpRequest>[];
    final paths = <String>[];
    server.listen((request) {
      paths.add(request.uri.path);
      waiting.add(request);
    });
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 300));

    final base = 'http://127.0.0.1:${server.port}';
    // The limit is shared by all trackers.
    trackerFor([for (var i = 0; i < 5; i++) '$base/a$i']).onClick();
    trackerFor([for (var i = 0; i < 5; i++) '$base/b$i']).onClick();
    await settle();
    expect(waiting, hasLength(6));

    await waiting.removeAt(0).response.close();
    await settle();
    expect(waiting, hasLength(6));
    expect(paths, hasLength(7));

    while (paths.length < 10 || waiting.isNotEmpty) {
      if (waiting.isNotEmpty) await waiting.removeAt(0).response.close();
      await settle();
    }
    expect(paths.toSet(), hasLength(10));
  });
}
