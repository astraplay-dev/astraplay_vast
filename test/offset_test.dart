import 'package:astraplay_vast/src/vast/offset.dart';
import 'package:test/test.dart';

void main() {
  test('a time offset does not depend on the total', () {
    const offset = VastTimeOffset(Duration(seconds: 7));
    expect(offset.resolve(Duration.zero), const Duration(seconds: 7));
  });

  test('a percentage offset is a share of the total', () {
    const offset = VastPercentOffset(12.5);
    expect(
      offset.resolve(const Duration(seconds: 30)),
      const Duration(milliseconds: 3750),
    );
  });

  test('reads times', () {
    expect(
      parseVastTime(' 01:02:03.040 '),
      const Duration(hours: 1, minutes: 2, seconds: 3, milliseconds: 40),
    );
    expect(parseVastTime('0:00:05.5'), const Duration(milliseconds: 5500));
  });

  test('reads up to four digits of hours', () {
    expect(parseVastTime('9999:00:00'), const Duration(hours: 9999));
  });

  test('rejects values that are not times', () {
    for (final text in [
      null,
      '',
      '30',
      '00:30',
      '00:60:00',
      '00:00:60',
      '-00:00:01',
      '00:00:01.0000',
      '99999999999999999999:00:00',
      // Would overflow a Duration.
      '9999999999:00:00',
      '10000:00:00',
    ]) {
      expect(parseVastTime(text), isNull, reason: '$text');
    }
  });

  test('reads percentages from 0 to 100', () {
    expect(
      parseVastOffset('0%'),
      isA<VastPercentOffset>().having((o) => o.percent, 'percent', 0),
    );
    expect(
      parseVastOffset(' 100% '),
      isA<VastPercentOffset>().having((o) => o.percent, 'percent', 100),
    );
    expect(parseVastOffset('101%'), isNull);
    expect(parseVastOffset('-5%'), isNull);
    expect(parseVastOffset('%'), isNull);
    expect(parseVastOffset(null), isNull);
  });
}
