import 'dart:io';

import 'package:astraplay_vast/astraplay_vast.dart';
import 'package:test/test.dart';

VastDocument fixture(String name) =>
    parseVast(File('test/fixtures/$name').readAsStringSync());

VastLinear linearOf(VastDocument document) =>
    document.ads.single.creatives.single;

void main() {
  group('VAST 2.0 inline', () {
    test('reads the ad, trimming whitespace and CDATA', () {
      final document = fixture('vast2_inline.xml');
      expect(document.version, '2.0');
      final ad = document.ads.single as VastInLine;
      expect(ad.id, 'ad-20');
      expect(ad.sequence, isNull);
      expect(ad.adSystem, 'Test Server');
      expect(ad.title, 'Two point zero');
      expect(ad.impressionUrls, [
        'https://ads.example.com/impression',
        'https://other.example.com/impression',
      ]);
      expect(
        ad.errorUrls.single,
        'https://ads.example.com/error?code=[ERRORCODE]',
      );
    });

    test('keeps the linear creative and skips companion and non-linear', () {
      final linear = linearOf(fixture('vast2_inline.xml'));
      expect(linear.id, 'cr-1');
      expect(linear.adId, 'adid-1');
      expect(linear.sequence, 1);
      expect(linear.duration, const Duration(seconds: 30));
      expect(linear.skipOffset, isNull);
      expect(linear.trackingEvents.map((t) => t.event), ['start', 'complete']);
      expect(linear.clickThroughUrl, 'https://www.example.com/landing');
      expect(linear.clickTrackingUrls, [
        'https://ads.example.com/click',
        'https://other.example.com/click',
      ]);
    });

    test('reads media file attributes', () {
      final files = linearOf(fixture('vast2_inline.xml')).mediaFiles;
      final first = files.first;
      expect(first.url, 'https://cdn.example.com/ad-360.mp4');
      expect(first.delivery, 'progressive');
      expect(first.type, 'video/mp4');
      expect(first.bitrate, 500);
      expect(first.minBitrate, isNull);
      expect(first.maxBitrate, isNull);
      expect(first.width, 640);
      expect(first.height, 360);
      expect(first.codec, 'H.264');
      final second = files.last;
      expect(second.delivery, 'streaming');
      expect(second.minBitrate, 300);
      expect(second.maxBitrate, 3000);
      expect(second.bitrate, isNull);
      expect(second.codec, isNull);
    });
  });

  test('VAST 3.0: skipoffset as a time, milliseconds, adId', () {
    final document = fixture('vast3_inline.xml');
    expect(document.version, '3.0');
    final linear = linearOf(document);
    expect(linear.adId, 'adid-3');
    expect(linear.duration, const Duration(minutes: 1, milliseconds: 250));
    expect(
      linear.skipOffset,
      isA<VastTimeOffset>().having(
        (o) => o.time,
        'time',
        const Duration(seconds: 5, milliseconds: 500),
      ),
    );
    expect(linear.mediaFiles.single.height, 1080);
  });

  group('VAST 4.x inline', () {
    test('ignores unknown elements, namespaces and extensions', () {
      final document = fixture('vast4_inline.xml');
      expect(document.version, '4.2');
      final ad = document.ads.single as VastInLine;
      expect(ad.title, 'Four point two');
      expect(ad.impressionUrls, ['https://ads.example.com/impression']);
      final linear = linearOf(document);
      expect(linear.mediaFiles.map((f) => f.url), [
        'https://cdn.example.com/ad-720.mp4',
      ]);
    });

    test('reads skipoffset as a percentage', () {
      final linear = linearOf(fixture('vast4_inline.xml'));
      expect(
        linear.skipOffset,
        isA<VastPercentOffset>().having((o) => o.percent, 'percent', 25),
      );
      expect(
        linear.skipOffset!.resolve(linear.duration!),
        const Duration(seconds: 5),
      );
    });

    test('reads progress events with time and percentage offsets', () {
      final events = linearOf(fixture('vast4_inline.xml')).trackingEvents;
      expect(events.map((t) => t.event), ['progress', 'progress', 'midpoint']);
      const total = Duration(seconds: 20);
      expect(events[0].offset!.resolve(total), const Duration(seconds: 5));
      expect(events[1].offset!.resolve(total), const Duration(seconds: 16));
      expect(events[2].offset, isNull);
    });

    test('reads elements written with a namespace prefix', () {
      final document = parseVast(
        '<v:VAST xmlns:v="http://www.iab.com/VAST" version="4.0">'
        '<v:Ad id="p"><v:InLine><v:AdTitle>Prefixed</v:AdTitle></v:InLine>'
        '</v:Ad></v:VAST>',
      );
      expect(document.ads.single.title, 'Prefixed');
    });

    test('matches element names with the case of the spec', () {
      final document = parseVast('<VAST><ad><InLine/></ad></VAST>');
      expect(document.ads, isEmpty);
      expect(document.version, isNull);
    });
  });

  group('wrapper', () {
    test('reads the tag URI, attributes and its own tracking', () {
      final ad = fixture('wrapper.xml').ads.first as VastWrapper;
      expect(ad.adTagUrl, 'https://ads.example.com/vast?a=1&b=2');
      expect(ad.followAdditionalWrappers, isFalse);
      expect(ad.allowMultipleAds, isTrue);
      expect(ad.fallbackOnNoAd, isFalse);
      expect(ad.adSystem, 'Reseller');
      expect(ad.title, isNull);
      expect(ad.impressionUrls, hasLength(1));
      expect(ad.errorUrls, hasLength(1));
      final linear = ad.creatives.single;
      expect(linear.duration, isNull);
      expect(linear.mediaFiles, isEmpty);
      expect(linear.trackingEvents.single.event, 'start');
      expect(linear.clickTrackingUrls, hasLength(1));
    });

    test('leaves absent attributes null', () {
      final ad = fixture('wrapper.xml').ads.last as VastWrapper;
      expect(ad.followAdditionalWrappers, isNull);
      expect(ad.allowMultipleAds, isNull);
      expect(ad.fallbackOnNoAd, isNull);
    });
  });

  test('pod is ordered by sequence; the rest are standalone', () {
    final document = fixture('pod.xml');
    expect(document.ads.map((a) => a.id), [
      'third',
      'spare',
      'first',
      'second',
    ]);
    expect(document.pod.map((a) => a.id), ['first', 'second', 'third']);
    expect(document.standaloneAds.map((a) => a.id), ['spare']);
  });

  test('ads that share a sequence keep document order', () {
    final document = parseVast(
      '<VAST>'
      '${[
        for (final (id, sequence) in [('c', 2), ('a', 1), ('d', 2), ('b', 1)]) '<Ad id="$id" sequence="$sequence"><InLine/></Ad>',
      ].join()}'
      '</VAST>',
    );
    expect(document.pod.map((a) => a.id), ['a', 'b', 'c', 'd']);
  });

  test('many ads that share a sequence keep document order', () {
    // Dart sorts a short list in a stable way, and a longer one not.
    final ids = [for (var i = 0; i < 100; i++) '$i'];
    final document = parseVast(
      '<VAST>${[for (final id in ids) '<Ad id="$id" sequence="1"><InLine/></Ad>'].join()}</VAST>',
    );
    expect(document.pod.map((ad) => ad.id), ids);
  });

  test('clickThroughUrl is the first usable one', () {
    final document = parseVast(
      '<VAST><Ad><InLine><Creatives><Creative><Linear><VideoClicks>'
      '<ClickThrough/>'
      '<ClickThrough>/relative</ClickThrough>'
      '<ClickThrough>https://a.example.com/1</ClickThrough>'
      '<ClickThrough>https://a.example.com/2</ClickThrough>'
      '</VideoClicks></Linear></Creative></Creatives></InLine></Ad></VAST>',
    );
    expect(
      document.ads.single.creatives.single.clickThroughUrl,
      'https://a.example.com/1',
    );
  });

  test('a no-ad response keeps its error URL', () {
    final document = fixture('no_ad.xml');
    expect(document.ads, isEmpty);
    expect(document.pod, isEmpty);
    expect(
      document.errorUrls.single,
      'https://ads.example.com/noad?code=[ERRORCODE]',
    );
  });

  test('bad values are left out without failing the ad', () {
    final document = fixture('bad_values.xml');
    final ad = document.ads.last;
    expect(ad.id, 'kept');
    expect(ad.sequence, isNull);
    expect(ad.impressionUrls, ['https://ads.example.com/good']);
    final linear = ad.creatives.single;
    expect(linear.sequence, isNull);
    expect(linear.duration, isNull);
    expect(linear.skipOffset, isNull);
    expect(linear.trackingEvents.single.event, 'pause');
    expect(linear.clickThroughUrl, isNull);
    expect(linear.clickTrackingUrls, isEmpty);
    final file = linear.mediaFiles.single;
    expect(file.url, 'https://cdn.example.com/ok.mp4');
    expect(file.width, isNull);
    expect(file.height, isNull);
    expect(file.bitrate, isNull);
  });

  test('a wrapper without a usable tag URL is kept with a null URL', () {
    final ad = fixture('bad_values.xml').ads.first as VastWrapper;
    expect(ad.id, 'wrapper-without-uri');
    expect(ad.adTagUrl, isNull);
    final relative = parseVast(
      '<VAST><Ad><Wrapper><VASTAdTagURI>/vast.xml</VASTAdTagURI>'
      '</Wrapper></Ad><Ad><Wrapper/></Ad></VAST>',
    ).ads.cast<VastWrapper>();
    expect(relative.map((a) => a.adTagUrl), [null, null]);
  });

  group('URLs', () {
    List<String> impressions(List<String> urls) => parseVast(
      '<VAST><Ad><InLine>'
      '${[for (final url in urls) '<Impression><![CDATA[$url]]></Impression>'].join()}'
      '</InLine></Ad></VAST>',
    ).ads.single.impressionUrls;

    test('keep macros and escapes exactly as written', () {
      const urls = [
        'https://ads.example.com/i?cb=%%CACHEBUSTER%%',
        'https://ads.example.com/e?code=[ERRORCODE]&u=a%2fb',
        'HTTP://Ads.Example.com:80/x/../y',
      ];
      expect(impressions(urls), urls);
    });

    test('read a protocol-relative URL as https', () {
      expect(impressions(['//ads.example.com/i?cb=%%CACHEBUSTER%%']), [
        'https://ads.example.com/i?cb=%%CACHEBUSTER%%',
      ]);
    });

    test('must be http or https with a host', () {
      expect(
        impressions([
          'ftp://ads.example.com/i',
          'javascript://ads.example.com/i',
          'file:///etc/passwd',
          'https:///no-host',
          '//',
          'ads.example.com/i',
          'data:text/plain,x',
        ]),
        isEmpty,
      );
    });
  });

  test('accepts a byte order mark and blank lines before the declaration', () {
    final document = parseVast(
      '\uFEFF\n  <?xml version="1.0"?><VAST version="3.0"/>\n',
    );
    expect(document.version, '3.0');
  });

  test('the model lists cannot be changed', () {
    final document = fixture('vast2_inline.xml');
    final ad = document.ads.single;
    final linear = ad.creatives.single;
    final lists = <List<Object>>[
      document.ads,
      document.errorUrls,
      document.pod,
      document.standaloneAds,
      ad.impressionUrls,
      ad.errorUrls,
      ad.creatives,
      linear.mediaFiles,
      linear.trackingEvents,
      linear.clickTrackingUrls,
    ];
    for (final list in lists) {
      expect(list.clear, throwsUnsupportedError);
    }
  });

  group('input that is not VAST throws VastParseException', () {
    const inputs = {
      'empty string': '',
      'plain text': 'not xml at all',
      'JSON': '{"ads": []}',
      'unclosed element': '<VAST><Ad></VAST>',
      'truncated document': '<VAST version="4.0"><Ad>',
      'broken attribute': '<VAST version="4.0></VAST>',
      'two roots': '<VAST/><VAST/>',
      'text after the root': '<VAST/>trailing',
      'HTML page': '<html><body>404</body></html>',
      'VMAP root':
          '<vmap:VMAP xmlns:vmap="http://www.iab.net/videosuite/vmap"/>',
      'wrong case': '<vast/>',
    };
    for (final MapEntry(:key, :value) in inputs.entries) {
      test(key, () {
        expect(() => parseVast(value), throwsA(isA<VastParseException>()));
      });
    }

    test('the exception is a FormatException with a message', () {
      expect(
        () => parseVast('<html/>'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('VAST'),
          ),
        ),
      );
    });
  });
}
