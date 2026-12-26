import 'dart:io';

import 'package:astraplay_vast/astraplay_vast.dart';
import 'package:test/test.dart';

VmapDocument fixture(String name) =>
    parseVmap(File('test/fixtures/$name').readAsStringSync());

String vmap(String body, {String root = 'VMAP'}) => '<$root>$body</$root>';

const source =
    '<AdSource><AdTagURI>https://ads.example.com/a</AdTagURI></AdSource>';

void main() {
  test('reads the breaks in document order', () {
    final document = fixture('vmap_breaks.xml');
    expect(document.version, '1.0');
    expect(document.breaks.map((b) => b.id), ['pre', null, null, null, 'post']);
    expect(() => document.breaks.clear(), throwsUnsupportedError);
  });

  test('reads every kind of time offset', () {
    final offsets = fixture('vmap_breaks.xml').breaks.map((b) => b.offset);
    expect(offsets, [
      isA<AdBreakStart>(),
      isA<AdBreakTime>().having(
        (o) => o.time,
        'time',
        const Duration(minutes: 10, milliseconds: 500),
      ),
      isA<AdBreakPercentage>().having((o) => o.percent, 'percent', 50),
      isA<AdBreakPosition>().having((o) => o.position, 'position', 2),
      isA<AdBreakEnd>(),
    ]);
  });

  test('reads an ad tag as written, with its template type', () {
    final source = fixture('vmap_breaks.xml').breaks.first.source;
    expect(
      source,
      isA<AdTagSource>()
          .having(
            (s) => s.adTagUrl,
            'adTagUrl',
            'https://ads.example.com/pre?cb=[CACHEBUSTING]&x=%%CACHEBUSTER%%',
          )
          .having((s) => s.templateType, 'templateType', 'vast3'),
    );
  });

  test('reads inline VAST, also from the older VASTData element', () {
    final breaks = fixture('vmap_breaks.xml').breaks;
    final first = breaks[1].source as InlineVastSource;
    expect(first.document.version, '3.0');
    expect(first.document.ads.single.title, 'Inline');
    final second = breaks[2].source as InlineVastSource;
    expect(second.document.version, '2.0');
    expect(second.document.ads, isEmpty);
  });

  test('reads the flags of an ad source', () {
    final sources = fixture('vmap_breaks.xml').breaks.map((b) => b.source);
    expect(
      sources.take(3).map((s) => (s.allowMultipleAds, s.followRedirects)),
      [(false, true), (true, null), (null, null)],
    );
  });

  test('reads break types, repeatAfter and tracking events', () {
    final breaks = fixture('vmap_breaks.xml').breaks;
    expect(breaks[0].breakTypes, ['linear']);
    expect(breaks[1].breakTypes, ['linear', 'nonlinear']);
    expect(breaks[2].breakTypes, isEmpty);
    expect(breaks[0].repeatAfter, isNull);
    expect(breaks[1].repeatAfter, const Duration(minutes: 15));
    expect(breaks[0].trackingEvents.map((t) => (t.event, t.url)), [
      ('breakStart', 'https://ads.example.com/breakStart'),
      ('breakEnd', 'https://ads.example.com/breakEnd'),
    ]);
    expect(breaks[1].trackingEvents, isEmpty);
  });

  test('skips breaks it cannot use, with any prefix', () {
    final breaks = fixture('vmap_skipped.xml').breaks;
    expect(breaks.map((b) => b.id), ['kept']);
    expect(breaks.single.repeatAfter, isNull);
  });

  test('works without any namespace', () {
    final document = parseVmap(
      vmap('<AdBreak timeOffset="start">$source</AdBreak>'),
    );
    expect(document.breaks, hasLength(1));
    expect(document.version, isNull);
  });

  test('throws for bad XML and for another root', () {
    for (final xml in ['', '<VMAP>', '<VAST/>', '<VMAP/><VMAP/>']) {
      expect(
        () => parseVmap(xml),
        throwsA(isA<VmapParseException>()),
        reason: xml,
      );
    }
    expect(const VmapParseException('x').toString(), 'VmapParseException: x');
  });
}
