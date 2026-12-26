import 'dart:async';
import 'dart:convert';

import 'package:astraplay_vast/astraplay_vast.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const root = 'https://ads.example.com/root';

String vast(String body) => '<VAST version="4.2">$body</VAST>';

String error(String name) =>
    '<Error><![CDATA[https://$name.example.com/e?c=[ERRORCODE]]]></Error>';

String linear(String name) =>
    '<Creatives><Creative><Linear>'
    '<TrackingEvents><Tracking event="start">'
    'https://$name.example.com/start</Tracking></TrackingEvents>'
    '<VideoClicks><ClickTracking>https://$name.example.com/click'
    '</ClickTracking></VideoClicks>'
    '</Linear></Creative></Creatives>';

String inline(String name, {int? sequence}) =>
    '<Ad id="$name"${sequence == null ? '' : ' sequence="$sequence"'}><InLine>'
    '<AdTitle>$name</AdTitle>'
    '<Impression>https://$name.example.com/i</Impression>'
    '${error(name)}${linear(name)}</InLine></Ad>';

String wrapper(
  String name, {
  String? next,
  int? sequence,
  String attributes = '',
}) =>
    '<Ad id="$name"${sequence == null ? '' : ' sequence="$sequence"'}>'
    '<Wrapper $attributes>'
    '<VASTAdTagURI>${next ?? 'https://ads.example.com/$name'}</VASTAdTagURI>'
    '<Impression>https://$name.example.com/i</Impression>'
    '${error(name)}${linear(name)}</Wrapper></Ad>';

/// Answers from a map of path to XML, and records every request and beacon.
class Fake {
  Fake(this.pages, {this.maxWrapperDepth = 5});

  final Map<String, String> pages;
  final int maxWrapperDepth;
  final requests = <String>[];
  final beacons = <String>[];

  late final resolver = VastResolver(
    fetch: (url) async {
      requests.add('$url');
      return pages[url.path.substring(1)] ?? (throw StateError('404 $url'));
    },
    maxWrapperDepth: maxWrapperDepth,
    onErrorUrl: (url) => beacons.add('$url'),
  );

  Future<VastResult> resolve() => resolver.resolve(Uri.parse(root));
}

List<String?> ids(VastResult result) => [for (final ad in result.ads) ad.id];

List<int> codes(VastResult result) => [for (final e in result.errors) e.code];

String beacon(String name, int code) => 'https://$name.example.com/e?c=$code';

/// `w0` in the root points to `w1`, and so on; the last one points to `end`.
Map<String, String> chain(int wrappers) => {
  for (var i = 0; i < wrappers; i++)
    i == 0 ? 'root' : 'w${i - 1}': vast(
      wrapper('w$i', next: 'https://ads.example.com/w$i'),
    ),
  wrappers == 0 ? 'root' : 'w${wrappers - 1}': vast(inline('end')),
};

void main() {
  test('an inline ad is returned as it is', () async {
    final fake = Fake({'root': vast(inline('a', sequence: 2))});
    final result = await fake.resolve();
    final ad = result.ads.single;
    expect(ad.id, 'a');
    expect(ad.sequence, 2);
    expect(ad.title, 'a');
    expect(ad.impressionUrls, ['https://a.example.com/i']);
    expect(result.errors, isEmpty);
    expect(fake.requests, [root]);
    expect(fake.beacons, isEmpty);
  });

  test('a chain merges impressions, errors, clicks and tracking', () async {
    final fake = Fake({
      'root': vast(wrapper('outer', next: 'https://ads.example.com/two')),
      'two': vast(wrapper('middle', next: 'https://ads.example.com/three')),
      'three': vast(inline('end')),
    });
    final result = await fake.resolve();
    const names = ['outer', 'middle', 'end'];
    final ad = result.ads.single;
    expect(ad.id, 'end');
    expect(ad.title, 'end');
    expect(ad.impressionUrls, [
      for (final n in names) 'https://$n.example.com/i',
    ]);
    expect(ad.errorUrls, [
      for (final n in names) 'https://$n.example.com/e?c=[ERRORCODE]',
    ]);
    final creative = ad.creatives.single;
    expect(creative.trackingEvents.map((t) => t.url), [
      for (final n in names) 'https://$n.example.com/start',
    ]);
    expect(creative.clickTrackingUrls, [
      for (final n in names) 'https://$n.example.com/click',
    ]);
    expect(result.errors, isEmpty);
    expect(fake.beacons, isEmpty);
  });

  test('resolveXml starts from a response already in hand', () async {
    final fake = Fake({'w': vast(inline('end'))});
    final result = await fake.resolver.resolveXml(vast(wrapper('w')));
    expect(ids(result), ['end']);
    expect(fake.requests, ['https://ads.example.com/w']);
  });

  group('wrapper depth', () {
    test('five wrappers are followed by default', () async {
      final result = await Fake(chain(5)).resolve();
      expect(ids(result), ['end']);
    });

    test('a sixth wrapper is code 302 and is not followed', () async {
      final fake = Fake(chain(6));
      final result = await fake.resolve();
      expect(result.ads, isEmpty);
      expect(codes(result), [302]);
      expect(fake.requests, hasLength(6));
      expect(fake.beacons, [for (var i = 0; i < 6; i++) beacon('w$i', 302)]);
    });

    test('the limit can be changed', () async {
      final result = await Fake(chain(2), maxWrapperDepth: 1).resolve();
      expect(codes(result), [302]);
    });

    test('a loop ends at the limit', () async {
      final fake = Fake({'root': vast(wrapper('loop', next: root))});
      final result = await fake.resolve();
      expect(result.ads, isEmpty);
      expect(codes(result), [302]);
      expect(fake.requests, hasLength(6));
    });
  });

  group('failures', () {
    test('an unreachable wrapper URI is code 301', () async {
      final fake = Fake({'root': vast(wrapper('gone'))});
      final result = await fake.resolve();
      expect(result.ads, isEmpty);
      expect(codes(result), [301]);
      expect(result.errors.single.message, isNotEmpty);
      expect(fake.beacons, [beacon('gone', 301)]);
    });

    test('a slow wrapper URI times out with code 301', () async {
      final beacons = <Uri>[];
      final resolver = VastResolver(
        fetch: (url) => Completer<String>().future,
        timeout: const Duration(milliseconds: 20),
        onErrorUrl: beacons.add,
      );
      final result = await resolver.resolveXml(vast(wrapper('slow')));
      expect(codes(result), [301]);
      expect(beacons.map((u) => '$u'), [beacon('slow', 301)]);
    });

    test('an unreachable tag is code 301', () async {
      final fake = Fake({});
      final result = await fake.resolve();
      expect(codes(result), [301]);
      expect(fake.beacons, isEmpty);
    });

    test('a tag that is not VAST is code 100', () async {
      final result = await Fake({'root': '<html/>'}).resolve();
      expect(result.ads, isEmpty);
      expect(codes(result), [100]);
    });

    test('a wrapper response that is not VAST is code 100', () async {
      final fake = Fake({'root': vast(wrapper('w')), 'w': 'not xml'});
      expect(codes(await fake.resolve()), [100]);
      expect(fake.beacons, [beacon('w', 100)]);
    });

    test('a blank response is code 303', () async {
      for (final blank in ['', ' \r\n ', '\uFEFF']) {
        final fake = Fake({'root': vast(wrapper('w')), 'w': blank});
        expect(codes(await fake.resolve()), [303]);
        expect(fake.beacons, [beacon('w', 303)]);
        expect(codes(await fake.resolver.resolveXml(blank)), [303]);
      }
    });

    test('no ads after wrappers is code 303 on the whole chain', () async {
      final fake = Fake({
        'root': vast(wrapper('outer', next: 'https://ads.example.com/two')),
        'two': vast(wrapper('inner', next: 'https://ads.example.com/none')),
        'none': vast(error('empty')),
      });
      final result = await fake.resolve();
      expect(result.ads, isEmpty);
      expect(codes(result), [303]);
      expect(fake.beacons, [
        beacon('outer', 303),
        beacon('inner', 303),
        beacon('empty', 303),
      ]);
    });

    test('an empty response calls its own error URL with 303', () async {
      final fake = Fake({'root': vast(error('empty'))});
      final result = await fake.resolve();
      expect(result.ads, isEmpty);
      expect(codes(result), [303]);
      expect(fake.beacons, [beacon('empty', 303)]);
    });

    test('a wrapper without a tag URL is code 300', () async {
      final fake = Fake({'root': vast(wrapper('bad', next: '/relative'))});
      final result = await fake.resolve();
      expect(codes(result), [300]);
      expect(fake.beacons, [beacon('bad', 300)]);
      expect(fake.requests, [root]);
    });

    test('one bad ad in a pod does not lose the others', () async {
      final fake = Fake({
        'root': vast(
          '${inline('third', sequence: 3)}${wrapper('gone', sequence: 2)}'
          '${inline('first', sequence: 1)}',
        ),
      });
      final result = await fake.resolve();
      expect(ids(result), ['first', 'third']);
      expect(codes(result), [301]);
      expect(fake.beacons, [beacon('gone', 301)]);
    });

    test('an onErrorUrl that throws does not break resolve', () async {
      final resolver = VastResolver(
        fetch: (url) async => throw StateError('offline'),
        onErrorUrl: (url) => throw StateError('callback'),
      );
      final result = await resolver.resolveXml(vast(wrapper('w')));
      expect(codes(result), [301]);
    });
  });

  group('onErrorUrl and error zones', () {
    test('a callback can await a future from outside the call', () async {
      final outside = Completer<void>();
      final caught = Completer<Object>();
      final resolver = VastResolver(
        onErrorUrl: (url) async {
          try {
            await outside.future;
          } catch (e) {
            caught.complete(e);
          }
        },
      );
      await resolver.resolveXml(vast(error('empty')));
      outside.completeError('late');
      expect(await caught.future.timeout(const Duration(seconds: 1)), 'late');
    });
  });

  group('maxRequests', () {
    test('below 1 is rejected', () {
      expect(() => VastResolver(maxRequests: 0), throwsArgumentError);
      expect(() => VastResolver(maxRequests: -1), throwsArgumentError);
    });
  });

  test('maxResponseBytes below 1 is rejected', () {
    expect(() => VastResolver(maxResponseBytes: 0), throwsArgumentError);
  });

  test('maxResponseBytes is the size that is still read', () async {
    final body = vast(inline('a'));
    for (final (limit, expected) in [
      (body.length, <int>[]),
      (body.length - 1, [301]),
    ]) {
      final result = await http.runWithClient(
        () => VastResolver(maxResponseBytes: limit).resolve(Uri.parse(root)),
        () => MockClient((_) async => http.Response(body, 200)),
      );
      expect(codes(result), expected);
    }
  });

  group('resolveDocument', () {
    test('follows the wrappers of a parsed document', () async {
      final fake = Fake({'w': vast(inline('end'))});
      final result = await fake.resolver.resolveDocument(
        parseVast(vast(wrapper('w'))),
      );
      expect(ids(result), ['end']);
      expect(result.ads.single.impressionUrls, [
        'https://w.example.com/i',
        'https://end.example.com/i',
      ]);
      expect(fake.requests, ['https://ads.example.com/w']);
    });

    test('a document without ads calls its error URLs', () async {
      final fake = Fake({});
      final result = await fake.resolver.resolveDocument(
        parseVast(vast(error('empty'))),
      );
      expect(codes(result), [303]);
      expect(fake.beacons, [beacon('empty', 303)]);
    });

    test('a hand made wrapper with a broken tag URL does not throw', () async {
      final fake = Fake({});
      final result = await fake.resolver.resolveDocument(
        VastDocument(ads: [VastWrapper(adTagUrl: 'http://[')]),
      );
      expect(codes(result), [300]);
      expect(fake.requests, isEmpty);
    });
  });

  group('macros', () {
    test('are filled in error and wrapper tag URLs', () async {
      final fake = Fake({
        'root': vast(
          wrapper(
            'w',
            next:
                'https://ads.example.com/next?cb=[CACHEBUSTING]'
                '&c=%5BCONTENTPLAYHEAD%5D',
          ),
        ),
        'next': vast(
          '<Error>https://e.example.com/e?c=%5Berrorcode%5D'
          '&cb=[CACHEBUSTING]&t=[TIMESTAMP]</Error>',
        ),
      });
      await fake.resolve();
      expect(fake.requests.last, matches(r'next\?cb=\d{8}&c=-1$'));
      expect(
        fake.beacons.last,
        matches(r'^https://e\.example\.com/e\?c=303&cb=\d{8}&t=\d{4}-[^\[]*Z$'),
      );
    });

    test('%%NAME%% macros reach the servers as written', () async {
      final fake = Fake({
        'root': vast(
          wrapper('w', next: 'https://ads.example.com/next?a=%%CACHE%%'),
        ),
        'next': vast('<Error>https://e.example.com/e?a=%%CACHE%%</Error>'),
      });
      await fake.resolve();
      for (final url in [fake.requests.last, fake.beacons.last]) {
        expect(Uri.parse(url).queryParameters['a'], '%%CACHE%%');
      }
    });

    test('a cache buster does not send one error URL twice', () async {
      const failing =
          '<Ad><Wrapper><VASTAdTagURI>/relative</VASTAdTagURI>'
          '<Error>https://same.example.com/e?cb=[CACHEBUSTING]</Error>'
          '</Wrapper></Ad>';
      final fake = Fake({'root': vast('$failing$failing')});
      await fake.resolve();
      expect(fake.beacons, hasLength(1));
    });
  });

  group('order', () {
    test('pod first in playing order, then standalone ads', () async {
      final fake = Fake({
        'root': vast(
          '${inline('spare')}${inline('b', sequence: 2)}'
          '${wrapper('w', sequence: 1)}',
        ),
        'w': vast(inline('a')),
      });
      final result = await fake.resolve();
      expect(ids(result), ['a', 'b', 'spare']);
      expect(result.ads.map((a) => a.sequence), [1, 2, null]);
    });

    test('a pod slot takes the pod the wrapper returns', () async {
      final fake = Fake({
        'root': vast(wrapper('w', sequence: 2)),
        'w': vast(
          '${inline('y', sequence: 2)}${inline('extra')}'
          '${inline('x', sequence: 1)}',
        ),
      });
      final result = await fake.resolve();
      expect(ids(result), ['x', 'y']);
      expect(result.ads.map((a) => a.sequence), [2, 2]);
    });

    test('a pod slot takes one ad when the wrapper returns no pod', () async {
      final fake = Fake({
        'root': vast(wrapper('w', sequence: 1)),
        'w': vast('${inline('x')}${inline('y')}'),
      });
      expect(ids(await fake.resolve()), ['x']);
    });

    test('a standalone wrapper keeps every ad it leads to', () async {
      final fake = Fake({
        'root': vast(wrapper('w')),
        'w': vast('${inline('x', sequence: 1)}${inline('y')}'),
      });
      final result = await fake.resolve();
      expect(ids(result), ['x', 'y']);
      expect(result.ads.map((a) => a.sequence), [1, null]);
    });
  });

  group('followAdditionalWrappers="false"', () {
    const attributes = 'followAdditionalWrappers="false"';

    test('an inline response is still used', () async {
      final fake = Fake({
        'root': vast(wrapper('w', attributes: attributes)),
        'w': vast(inline('end')),
      });
      expect(ids(await fake.resolve()), ['end']);
    });

    test('a further wrapper is not followed', () async {
      final fake = Fake({
        'root': vast(wrapper('w', attributes: attributes)),
        'w': vast('${wrapper('more')}${inline('end')}'),
      });
      final result = await fake.resolve();
      expect(ids(result), ['end']);
      expect(codes(result), [302]);
      expect(fake.requests, [root, 'https://ads.example.com/w']);
      expect(fake.beacons, [beacon('w', 302), beacon('more', 302)]);
    });
  });

  group('allowMultipleAds="false"', () {
    const attributes = 'allowMultipleAds="false"';

    test('keeps only the first standalone ad', () async {
      final fake = Fake({
        'root': vast(wrapper('w', attributes: attributes)),
        'w': vast('${inline('p', sequence: 1)}${inline('x')}${inline('y')}'),
      });
      final result = await fake.resolve();
      expect(ids(result), ['x']);
      expect(result.errors, isEmpty);
    });

    test('a response with only a pod has no usable ad', () async {
      final fake = Fake({
        'root': vast(wrapper('w', attributes: attributes)),
        'w': vast(inline('p', sequence: 1)),
      });
      expect(codes(await fake.resolve()), [303]);
    });

    test('still holds further down the chain', () async {
      final fake = Fake({
        'root': vast(wrapper('w', attributes: attributes)),
        'w': vast(wrapper('more', attributes: 'allowMultipleAds="true"')),
        'more': vast('${inline('x')}${inline('y')}'),
      });
      expect(ids(await fake.resolve()), ['x']);
    });

    test('true or absent keeps them all', () async {
      final fake = Fake({
        'root': vast(wrapper('w', attributes: 'allowMultipleAds="true"')),
        'w': vast('${inline('x')}${inline('y')}'),
      });
      expect(ids(await fake.resolve()), ['x', 'y']);
    });
  });

  group('the flags of an ad source', () {
    test('followWrappers: false reports a wrapper with 302', () async {
      final xml = vast('${wrapper('w')}${inline('a')}');
      final fake = Fake({'root': xml, 'w': vast(inline('end'))});
      final resolver = fake.resolver;
      for (final result in [
        await resolver.resolve(Uri.parse(root), followWrappers: false),
        await resolver.resolveXml(xml, followWrappers: false),
        await resolver.resolveDocument(parseVast(xml), followWrappers: false),
      ]) {
        expect(ids(result), ['a']);
        expect(codes(result), [302]);
      }
      expect(fake.requests, [root]);
      expect(fake.beacons, List.filled(3, beacon('w', 302)));
    });

    test('allowMultipleAds: false takes the first ad outside a pod', () async {
      final xml = vast(
        '${inline('pod', sequence: 1)}${inline('a')}${inline('b')}',
      );
      final resolver = Fake({'root': xml}).resolver;
      for (final result in [
        await resolver.resolve(Uri.parse(root), allowMultipleAds: false),
        await resolver.resolveXml(xml, allowMultipleAds: false),
        await resolver.resolveDocument(parseVast(xml), allowMultipleAds: false),
      ]) {
        expect(ids(result), ['a']);
        expect(result.errors, isEmpty);
      }
    });

    test('allowMultipleAds: false also holds behind a wrapper', () async {
      final fake = Fake({'w': vast('${inline('a')}${inline('b')}')});
      final result = await fake.resolver.resolveXml(
        vast(wrapper('w', attributes: 'allowMultipleAds="true"')),
        allowMultipleAds: false,
      );
      expect(ids(result), ['a']);
    });

    test('null allows both, as an absent attribute does', () async {
      final fake = Fake({'w': vast('${inline('a')}${inline('b')}')});
      final result = await fake.resolver.resolveXml(
        vast(wrapper('w')),
        followWrappers: null,
        allowMultipleAds: null,
      );
      expect(ids(result), ['a', 'b']);
    });
  });

  group('fallbackOnNoAd', () {
    String pod(String attributes) => vast(
      '${wrapper('gone', sequence: 1, attributes: attributes)}'
      '${inline('b', sequence: 2)}'
      '${wrapper('dead')}${inline('spare')}${inline('other')}',
    );

    test('true fills the pod slot with a standalone ad', () async {
      final fake = Fake({'root': pod('fallbackOnNoAd="true"')});
      final result = await fake.resolve();
      // "dead" is tried first and fails too; it is reported once.
      expect(ids(result), ['spare', 'b', 'other']);
      expect(result.ads.map((a) => a.sequence), [1, 2, null]);
      expect(codes(result), [301, 301]);
      expect(fake.beacons, [beacon('gone', 301), beacon('dead', 301)]);
      expect(fake.requests, [
        root,
        'https://ads.example.com/gone',
        'https://ads.example.com/dead',
      ]);
    });

    for (final attributes in ['fallbackOnNoAd="false"', '']) {
      test('"$attributes" leaves the slot empty', () async {
        final result = await Fake({'root': pod(attributes)}).resolve();
        expect(ids(result), ['b', 'spare', 'other']);
        expect(codes(result), [301, 301]);
      });
    }
  });

  group('limits', () {
    final loop = vast(
      [
        for (var i = 1; i <= 4; i++) wrapper('w$i', next: root, sequence: i),
      ].join(),
    );
    final once = [for (var i = 1; i <= 4; i++) beacon('w$i', 302)];

    test('a self-pointing pod stops at 50 requests', () async {
      final fake = Fake({'root': loop});
      final result = await fake.resolve();
      expect(result.ads, isEmpty);
      expect(fake.requests, hasLength(50));
      // 50 responses of 4 wrappers, of which 49 were followed.
      expect(codes(result), List.filled(151, 302));
      expect(fake.beacons, unorderedEquals(once));
    });

    test('resolveXml may fetch 50 wrapper URIs', () async {
      final fake = Fake({'root': loop});
      final result = await fake.resolver.resolveXml(loop);
      expect(fake.requests, hasLength(50));
      expect(codes(result), List.filled(154, 302));
      expect(fake.beacons, unorderedEquals(once));
    });

    test('maxRequests can be changed and counts the tag', () async {
      final requests = <String>[];
      final resolver = VastResolver(
        fetch: (url) async {
          requests.add('$url');
          return vast(wrapper('w'));
        },
        maxRequests: 1,
        onErrorUrl: (url) {},
      );
      final result = await resolver.resolve(Uri.parse(root));
      expect(codes(result), [302]);
      expect(requests, [root]);
    });

    test('an error URL is sent once for each code in a call', () async {
      String failing(String name, String next) =>
          '<Ad><Wrapper><VASTAdTagURI>$next</VASTAdTagURI>'
          '<Error>https://same.example.com/e</Error></Wrapper></Ad>';
      final fake = Fake({
        'root': vast(
          '${failing('a', 'https://ads.example.com/a')}'
          '${failing('b', 'https://ads.example.com/b')}'
          '${failing('c', '/relative')}',
        ),
      });
      final result = await fake.resolve();
      expect(codes(result)..sort(), [300, 301, 301]);
      expect(fake.beacons, List.filled(2, 'https://same.example.com/e'));

      // The next call starts again.
      await fake.resolve();
      expect(fake.beacons, hasLength(4));
    });

    test('one call sends at most 100 error URLs', () async {
      final fake = Fake({
        'root': vast([for (var i = 0; i < 150; i++) error('e$i')].join()),
      });
      for (final total in [100, 200]) {
        expect(codes(await fake.resolve()), [303]);
        expect(fake.beacons, hasLength(total));
      }
      expect(fake.beacons.take(100), [
        for (var i = 0; i < 100; i++) beacon('e$i', 303),
      ]);
    });
  });

  group('one pod', () {
    List<String> order(VastResult result) => [
      for (final ad in result.ads) '${ad.id}:${ad.sequence}',
    ];

    test('the root pod wins over a pod behind a wrapper', () async {
      final fake = Fake({
        'root': vast(
          '${inline('pod', sequence: 1)}${inline('solo')}${wrapper('w')}',
        ),
        'w': vast(inline('p1', sequence: 1)),
      });
      expect(order(await fake.resolve()), ['pod:1', 'solo:null', 'p1:null']);
    });

    test('of two wrapped pods, only the first stays a pod', () async {
      final fake = Fake({
        'root': vast('${inline('solo')}${wrapper('a')}${wrapper('b')}'),
        'a': vast('${inline('a2', sequence: 2)}${inline('a1', sequence: 1)}'),
        'b': vast('${inline('b2', sequence: 2)}${inline('b1', sequence: 1)}'),
      });
      expect(order(await fake.resolve()), [
        'a1:1',
        'a2:2',
        'solo:null',
        'b1:null',
        'b2:null',
      ]);
    });

    test('a single wrapped pod keeps its sequence and goes first', () async {
      final fake = Fake({
        'root': vast('${inline('solo')}${wrapper('w')}'),
        'w': vast('${inline('y', sequence: 2)}${inline('x', sequence: 1)}'),
      });
      expect(order(await fake.resolve()), ['x:1', 'y:2', 'solo:null']);
    });
  });

  group('parallel loading', () {
    test('pod and standalone ads load together, in any order', () async {
      final pages = <String, Completer<String>>{};
      final resolver = VastResolver(
        fetch: (url) => (pages[url.path] = Completer<String>()).future,
      );
      final result = resolver.resolveXml(
        vast(
          '${wrapper('a', sequence: 1)}${wrapper('b', sequence: 2)}'
          '${wrapper('c')}${wrapper('d')}',
        ),
      );
      await pumpEventQueue();
      expect(pages.keys, ['/a', '/b', '/c', '/d']);
      for (final name in ['d', 'c', 'b', 'a']) {
        pages['/$name']!.complete(vast(inline('end-$name')));
        await pumpEventQueue();
      }
      expect(ids(await result), ['end-a', 'end-b', 'end-c', 'end-d']);
    });

    test('an async onErrorUrl that fails is harmless', () async {
      var called = 0;
      final resolver = VastResolver(
        onErrorUrl: (url) async {
          called++;
          throw StateError('callback');
        },
      );
      final result = await resolver.resolveXml(vast(error('empty')));
      await pumpEventQueue();
      expect(codes(result), [303]);
      expect(called, 1);
    });
  });

  group('default HTTP', () {
    Future<T> withClient<T>(
      Future<T> Function() body,
      Future<http.Response> Function(http.Request) handler,
    ) => http.runWithClient(body, () => MockClient(handler));

    test('reads the body as UTF-8 and pings error URLs', () async {
      final requests = <String>[];
      final result = await withClient(
        () => VastResolver().resolve(Uri.parse(root)),
        (request) async {
          requests.add('${request.url}');
          return switch (request.url.path) {
            '/root' => http.Response.bytes(
              utf8.encode(vast('${inline('café')}${wrapper('gone')}')),
              200,
              headers: {'content-type': 'text/xml'},
            ),
            _ => http.Response('', 404),
          };
        },
      );
      await pumpEventQueue();
      expect(result.ads.single.title, 'café');
      expect(codes(result), [301]);
      expect(requests, [
        root,
        'https://ads.example.com/gone',
        beacon('gone', 301),
      ]);
    });

    test('a body that is not UTF-8 uses the charset of the response', () async {
      final result = await withClient(
        () => VastResolver().resolve(Uri.parse(root)),
        (request) async => http.Response.bytes(
          latin1.encode(vast(inline('café'))),
          200,
          headers: {'content-type': 'text/xml; charset=iso-8859-1'},
        ),
      );
      expect(result.ads.single.title, 'café');
    });

    test('a status that is not 2xx is a failure', () async {
      final result = await withClient(
        () => VastResolver().resolve(Uri.parse(root)),
        (request) async => http.Response(vast(inline('a')), 500),
      );
      expect(result.ads, isEmpty);
      expect(codes(result), [301]);
    });

    test('a failing error ping is ignored', () async {
      final result = await withClient(() async {
        final result = await VastResolver().resolveXml(vast(error('empty')));
        await pumpEventQueue();
        return result;
      }, (request) async => throw http.ClientException('offline'));
      expect(codes(result), [303]);
    });
  });
}
