// Plays the ad breaks of a video with an AdSession. There is no real player:
// the fake one below moves a clock, and prints what it is told to do. The
// beacons are printed instead of requested.
import 'dart:async';

import 'package:astraplay_vast/astraplay_vast.dart';

const _vmap = '''
<vmap:VMAP xmlns:vmap="http://www.iab.net/videosuite/vmap" version="1.0">
  <vmap:AdBreak timeOffset="start" breakType="linear" breakId="pre">
    <vmap:AdSource>
      <vmap:VASTAdData>
        <VAST version="4.2">
          <Ad id="example">
            <InLine>
              <AdSystem>Example</AdSystem>
              <AdTitle>Example ad</AdTitle>
              <Impression><![CDATA[https://ads.example.com/impression?cb=[CACHEBUSTING]]]></Impression>
              <Creatives>
                <Creative>
                  <Linear skipoffset="00:00:02">
                    <Duration>00:00:04</Duration>
                    <TrackingEvents>
                      <Tracking event="start">https://ads.example.com/start</Tracking>
                      <Tracking event="midpoint">https://ads.example.com/50</Tracking>
                      <Tracking event="complete">https://ads.example.com/100</Tracking>
                    </TrackingEvents>
                    <MediaFiles>
                      <MediaFile delivery="progressive" type="video/mp4"
                          width="1280" height="720">
                        <![CDATA[https://cdn.example.com/ad.mp4]]>
                      </MediaFile>
                    </MediaFiles>
                  </Linear>
                </Creative>
              </Creatives>
            </InLine>
          </Ad>
        </VAST>
      </vmap:VASTAdData>
    </vmap:AdSource>
  </vmap:AdBreak>
</vmap:VMAP>
''';

Future<void> main() async {
  final session = AdSession(
    host: PrintingHost(),
    breaks: parseVmap(_vmap).breaks,
    ping: (url) => print('  beacon: $url'),
    onError: (error, _) => print('  error: $error'),
  );
  session.states.listen((state) {
    print(switch (state) {
      NoAd() => 'screen: the content',
      AdLoading() => 'screen: loading',
      AdPlaying(:final number, :final count, :final position, :final canSkip) =>
        'screen: ad $number of $count at ${position.inSeconds}s, '
            'can skip: $canSkip',
    });
  });

  // The screen is loading while start() and contentEnded() look for ads.
  if (await session.start()) print('The content starts');
  session.contentDuration = const Duration(minutes: 1);
  session.contentPosition(const Duration(seconds: 1));
  if (await session.contentEnded()) print('The video is over');
  await session.dispose();
}

/// Your app pauses and resumes its own player here.
final class PrintingHost extends AdPlayerHost {
  @override
  Future<void> pauseContent() async => print('player: pause the content');

  @override
  Future<void> resumeContent() async => print('player: resume the content');

  @override
  Future<AdPlayback> loadAd(Uri url, VastMediaFile file) async {
    print('player: load $url');
    return ClockPlayback(const Duration(seconds: 4));
  }
}

/// An ad that is only a clock. Yours has a video player.
final class ClockPlayback extends AdPlayback {
  ClockPlayback(this.duration);

  @override
  final Duration duration;

  Timer? _timer;
  Duration _position = Duration.zero;

  @override
  Future<void> play() async {
    _timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      _position += const Duration(seconds: 1);
      reportPosition(_position);
      if (_position >= duration) reportEnded();
    });
  }

  @override
  Future<void> pause() async {
    _timer?.cancel();
    _timer = null;
  }

  @override
  Future<void> dispose() => pause();
}
