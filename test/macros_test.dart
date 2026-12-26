import 'dart:math';

import 'package:astraplay_vast/astraplay_vast.dart';
import 'package:test/test.dart';

/// Always gives [value].
class FixedRandom implements Random {
  FixedRandom(this.value);

  final int value;

  @override
  int nextInt(int max) => value;

  @override
  bool nextBool() => false;

  @override
  double nextDouble() => 0;
}

String replace(String url) => replaceMacros(
  url,
  errorCode: 405,
  contentPlayhead: const Duration(hours: 1, minutes: 2, seconds: 3),
  adPlayhead: const Duration(seconds: 4, milliseconds: 56),
  assetUrl: 'https://cdn.example.com/a b.mp4?x=1&y=%20',
  timestamp: DateTime.utc(2026, 1, 2, 3, 4, 5, 6, 7),
  random: FixedRandom(42),
);

void main() {
  const values = {
    'ERRORCODE': '405',
    'CACHEBUSTING': '00000042',
    'TIMESTAMP': '2026-01-02T03%3A04%3A05.006Z',
    'CONTENTPLAYHEAD': '01%3A02%3A03.000',
    'ADPLAYHEAD': '00%3A00%3A04.056',
    'ASSETURI': 'https%3A%2F%2Fcdn.example.com%2Fa%20b.mp4%3Fx%3D1%26y%3D%2520',
  };

  for (final MapEntry(key: name, value: value) in values.entries) {
    test('[$name] is replaced, plain and percent-encoded', () {
      for (final macro in ['[$name]', '%5B$name%5D', '%5b$name%5d']) {
        expect(
          replace('https://t.example.com/?a=$macro&b=$macro'),
          'https://t.example.com/?a=$value&b=$value',
        );
      }
    });
  }

  test('the error macros of VMAP', () {
    const url = 'https://a.example.com/e?c=[ERROR_CODE]&m=%5BERROR_MESSAGE%5D';
    expect(
      replaceMacros(url, errorCode: 1007, errorMessage: 'a&b'),
      'https://a.example.com/e?c=1007&m=a%26b',
    );
    expect(replaceMacros(url), 'https://a.example.com/e?c=-1&m=-1');
  });

  test('unknown and unpaired macros stay as written', () {
    const url =
        'https://t.example.com/?a=[OTHER]&b=%5BOTHER%5D&c=%%lower%%'
        '&d=[ERRORCODE%5D';
    expect(replace(url), url);
  });

  test('a known macro without a value is -1', () {
    expect(
      replaceMacros(
        'e=[ERRORCODE]&c=%5BCONTENTPLAYHEAD%5D&a=[ADPLAYHEAD]&u=[ASSETURI]',
      ),
      'e=-1&c=-1&a=-1&u=-1',
    );
  });

  test('the percent signs of a %%NAME%% macro are encoded', () {
    final url = replaceMacros(
      'https://t.example.com/?a=%%CACHEBUSTER%%&b=%%CA_1%%%%DE%%&c=%20',
    );
    expect(
      url,
      'https://t.example.com/?a=%25%25CACHEBUSTER%25%25'
      '&b=%25%25CA_1%25%25%25%25DE%25%25&c=%20',
    );
    expect(replaceMacros(url), url);
    expect(Uri.parse(url).queryParameters, {
      'a': '%%CACHEBUSTER%%',
      'b': '%%CA_1%%%%DE%%',
      'c': ' ',
    });
  });

  test('cache buster and timestamp have defaults', () {
    final result = replaceMacros('[CACHEBUSTING] [TIMESTAMP]');
    expect(result, matches(r'^\d{8} \d{4}-\d\d-\d\dT.*Z$'));
  });

  test('a replaced value is not replaced again', () {
    expect(
      replaceMacros('[ASSETURI]', assetUrl: '[CACHEBUSTING]'),
      '%5BCACHEBUSTING%5D',
    );
  });

  test('a local time is given in UTC', () {
    final local = DateTime.utc(2026, 5, 6, 7).toLocal();
    expect(
      replaceMacros('[TIMESTAMP]', timestamp: local),
      '2026-05-06T07%3A00%3A00.000Z',
    );
  });
}
