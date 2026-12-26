import 'package:astraplay_vast/astraplay_vast.dart';
import 'package:test/test.dart';

VastMediaFile file(
  String name, {
  String? type = 'video/mp4',
  int? width = 1280,
  int? height = 720,
  int? bitrate,
  int? maxBitrate,
  String? apiFramework,
}) => VastMediaFile(
  url: 'https://cdn.example.com/$name',
  type: type,
  width: width,
  height: height,
  bitrate: bitrate,
  maxBitrate: maxBitrate,
  apiFramework: apiFramework,
);

String? pick(
  List<VastMediaFile> files, {
  int maxWidth = 3840,
  int maxHeight = 2160,
  int? maxBitrate,
}) => selectMediaFile(
  files,
  maxWidth: maxWidth,
  maxHeight: maxHeight,
  maxBitrate: maxBitrate,
)?.url.split('/').last;

void main() {
  final ladder = [
    file('360', width: 640, height: 360, bitrate: 800),
    file('1080-low', width: 1920, height: 1080, bitrate: 3000),
    file('1080-high', width: 1920, height: 1080, bitrate: 6000),
    file('720', bitrate: 2000),
    file('8k', width: 7680, height: 4320, bitrate: 40000),
  ];

  test('the best resolution, then bitrate, under the caps', () {
    expect(pick(ladder), '1080-high');
    expect(pick(ladder, maxBitrate: 3000), '1080-low');
    expect(pick(ladder, maxWidth: 1280, maxHeight: 720), '720');
    expect(pick(ladder, maxHeight: 1000), '720');
  });

  test('the smallest playable one when none is under the caps', () {
    expect(pick(ladder, maxBitrate: 100), '360');
    expect(pick(ladder, maxWidth: 100), '360');
  });

  test('over the bitrate cap, the lowest bitrate within the size', () {
    final files = [
      file('720', bitrate: 4000),
      file('1080', width: 1920, height: 1080, bitrate: 1500),
    ];
    expect(pick(files, maxBitrate: 1000), '1080');
    // A file over the size caps comes after those within them.
    expect(pick(files, maxBitrate: 1000, maxHeight: 720), '720');
  });

  test('over the bitrate cap with equal bitrates, the smallest size', () {
    final files = [
      file('1080', width: 1920, height: 1080, bitrate: 1500),
      file('720', bitrate: 1500),
    ];
    expect(pick(files, maxBitrate: 1000), '720');
  });

  test('a file with only a width or only a height', () {
    final wide = file('wide', width: 5000, height: null);
    final tall = file('tall', width: null, height: 3000);
    final low = file('360', width: 640, height: 360);
    // The side that is stated counts against its cap.
    expect(pick([wide, low]), '360');
    expect(pick([tall, low]), '360');
    expect(pick([file('w', width: 640, height: null), low]), '360');
    expect(pick([file('h', width: null, height: 360)]), 'h');
    // With no full size, it is not taken for the smallest.
    expect(pick([wide, low], maxWidth: 100), '360');
    expect(pick([tall], maxWidth: 100, maxHeight: 100), 'tall');
  });

  test('a file of unknown size is not taken for the smallest', () {
    final files = [
      file('unknown', width: null, height: null, bitrate: 9000),
      file('360', width: 640, height: 360, bitrate: 800),
    ];
    expect(pick(files, maxBitrate: 100), '360');
    expect(pick(files), '360');
    expect(pick([files.first]), 'unknown');
  });

  test('HLS is playable, whatever the case of the type', () {
    for (final type in [
      'application/x-mpegURL',
      'APPLICATION/X-MPEGURL',
      'application/vnd.apple.mpegurl',
      'Video/MP4',
      ' video/mp4; codecs="avc1.4d401f" ',
    ]) {
      expect(pick([file('a', type: type)]), 'a', reason: type);
    }
  });

  test('a streaming maxBitrate counts against the cap', () {
    final files = [
      file('hls', type: 'application/x-mpegURL', maxBitrate: 8000),
      file('low', width: 640, height: 360, bitrate: 800),
    ];
    expect(pick(files), 'hls');
    expect(pick(files, maxBitrate: 5000), 'low');
  });

  test('VPAID and JavaScript are never selected', () {
    final files = [
      file('vpaid', apiFramework: 'VPAID'),
      file('vpaid-lower', apiFramework: 'vpaid'),
      file('js', type: 'application/javascript'),
      file('x-js', type: 'application/x-javascript'),
    ];
    expect(pick(files), isNull);
    expect(
      selectMediaFile(files, types: ['application/javascript', 'video/mp4']),
      isNull,
    );
  });

  test('null when there is nothing playable', () {
    expect(pick([]), isNull);
    expect(
      pick([file('a', type: 'video/webm'), file('b', type: null)]),
      isNull,
    );
  });

  test('types can be changed', () {
    final files = [file('a'), file('b', type: 'video/webm')];
    expect(selectMediaFile(files, types: ['video/WebM'])?.url, endsWith('/b'));
  });

  test('equal files: the first one', () {
    expect(pick([file('a'), file('b')]), 'a');
  });

  test('parseVast reads apiFramework', () {
    final document = parseVast(
      '<VAST><Ad><InLine><Creatives><Creative><Linear><MediaFiles>'
      '<MediaFile apiFramework="VPAID" type="video/mp4">'
      'https://cdn.example.com/a</MediaFile>'
      '</MediaFiles></Linear></Creative></Creatives></InLine></Ad></VAST>',
    );
    final files = document.ads.single.creatives.single.mediaFiles;
    expect(files.single.apiFramework, 'VPAID');
  });
}
