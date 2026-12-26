import 'package:astraplay_vast/astraplay_vast.dart';
import 'package:test/test.dart';

const _base = 'https://t.example.com';

AdBreak adBreak(List<(String, String)> tracking) => AdBreak(
  offset: const AdBreakStart(),
  source: const AdTagSource('https://ads.example.com/a'),
  trackingEvents: [
    for (final (event, path) in tracking)
      VastTracking(event: event, url: '$_base/$path'),
  ],
);

void main() {
  late List<String> sent;
  setUp(() => sent = []);

  AdBreakTracker tracker([List<(String, String)>? tracking]) => AdBreakTracker(
    adBreak(
      tracking ??
          [
            ('breakStart', 'start1'),
            ('breakEnd', 'end'),
            ('error', 'error'),
            ('breakStart', 'start2'),
          ],
    ),
    // Not a future: a BeaconSender may be synchronous.
    ping: (url) => sent.add('$url'.substring(_base.length + 1)),
    clock: () => DateTime.utc(2026, 1, 2, 3, 4, 5),
    contentPlayhead: () => const Duration(minutes: 10),
  );

  test('sends every URL of an event, each event once', () {
    final t = tracker()
      ..onBreakStart()
      ..onBreakStart();
    expect(sent, ['start1', 'start2']);
    t
      ..onError(400)
      ..onError(405)
      ..onBreakEnd()
      ..onBreakEnd();
    expect(sent, ['start1', 'start2', 'error', 'end']);
  });

  test('a break that never started has no end', () {
    tracker()
      ..onError(303)
      ..onBreakEnd();
    expect(sent, ['error']);
  });

  test('fills in the macros of VAST and of VMAP', () {
    tracker([
        ('breakStart', 's?t=[TIMESTAMP]&p=[CONTENTPLAYHEAD]&e=[ERROR_CODE]'),
        ('error', 'e?a=[ERROR_CODE]&b=[ERRORCODE]&m=[ERROR_MESSAGE]'),
      ])
      ..onBreakStart()
      ..onError(301, message: 'no answer & more');
    expect(sent, [
      's?t=2026-01-02T03%3A04%3A05.000Z&p=00%3A10%3A00.000&e=-1',
      'e?a=301&b=301&m=no%20answer%20%26%20more',
    ]);
  });

  test('a failing ping does not throw or stop the others', () async {
    var calls = 0;
    AdBreakTracker(
      adBreak([('breakStart', 'a'), ('breakStart', 'b')]),
      ping: (url) {
        if (calls++ == 0) throw StateError('sync');
        return Future.error(StateError('async'));
      },
    ).onBreakStart();
    await pumpEventQueue();
    expect(calls, 2);
  });
}
