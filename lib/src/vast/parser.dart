import 'package:xml/xml.dart';

import '../xml_reading.dart';
import 'model.dart';
import 'offset.dart';

/// The input is not well formed XML, or its root element is not `VAST`.
final class VastParseException implements FormatException {
  /// Creates the exception.
  const VastParseException(this.message, [this.source, this.offset]);

  @override
  final String message;

  @override
  final dynamic source;

  @override
  final int? offset;

  @override
  String toString() => 'VastParseException: $message';
}

/// Parses a VAST 2.0, 3.0 or 4.x document.
///
/// Throws [VastParseException] if [xml] is not well formed XML or the root
/// element is not `VAST`. Bad values inside the document are left out.
VastDocument parseVast(String xml) => parseVastElement(
  readRoot(xml, 'VAST', (message) => VastParseException(message, xml)),
);

/// Reads a `VAST` element that is already parsed. Not exported.
VastDocument parseVastElement(XmlElement root) => VastDocument(
  version: root.attribute('version'),
  ads: [for (final element in root.childrenNamed('Ad')) ?_ad(element)],
  errorUrls: root._urls('Error'),
);

/// Returns `null` for an ad that cannot be used.
VastAd? _ad(XmlElement ad) {
  final inLine = ad.childNamed('InLine');
  final body = inLine ?? ad.childNamed('Wrapper');
  if (body == null) return null;

  final id = ad.attribute('id');
  final sequence = _positive(ad.attribute('sequence'));
  final adSystem = body.childText('AdSystem');
  final title = body.childText('AdTitle');
  final impressionUrls = body._urls('Impression');
  final errorUrls = body._urls('Error');
  final creatives = [
    for (final creative in body.grandchildren('Creatives', 'Creative'))
      ?_linear(creative),
  ];

  if (inLine != null) {
    return VastInLine(
      id: id,
      sequence: sequence,
      adSystem: adSystem,
      title: title,
      impressionUrls: impressionUrls,
      errorUrls: errorUrls,
      creatives: creatives,
    );
  }
  return VastWrapper(
    // Kept when null: the resolver reports the error to the wrapper.
    adTagUrl: webUrl(body.childText('VASTAdTagURI')),
    followAdditionalWrappers: parseBool(
      body.attribute('followAdditionalWrappers'),
    ),
    allowMultipleAds: parseBool(body.attribute('allowMultipleAds')),
    fallbackOnNoAd: parseBool(body.attribute('fallbackOnNoAd')),
    id: id,
    sequence: sequence,
    adSystem: adSystem,
    title: title,
    impressionUrls: impressionUrls,
    errorUrls: errorUrls,
    creatives: creatives,
  );
}

/// Returns `null` for a creative that is not linear.
VastLinear? _linear(XmlElement creative) {
  final linear = creative.childNamed('Linear');
  if (linear == null) return null;
  return VastLinear(
    id: creative.attribute('id'),
    // VAST 2.0 writes AdID.
    adId: creative.attribute('adId') ?? creative.attribute('AdID'),
    sequence: _positive(creative.attribute('sequence')),
    duration: parseVastTime(linear.childText('Duration')),
    skipOffset: parseVastOffset(linear.attribute('skipoffset')),
    mediaFiles: [
      for (final file in linear.grandchildren('MediaFiles', 'MediaFile'))
        ?_mediaFile(file),
    ],
    trackingEvents: [
      for (final entry in linear.grandchildren('TrackingEvents', 'Tracking'))
        ?parseTracking(entry),
    ],
    clickThroughUrl: linear
        .grandchildren('VideoClicks', 'ClickThrough')
        .map((element) => webUrl(element.trimmedText))
        .nonNulls
        .firstOrNull,
    clickTrackingUrls: [
      for (final click in linear.grandchildren('VideoClicks', 'ClickTracking'))
        ?webUrl(click.trimmedText),
    ],
  );
}

VastMediaFile? _mediaFile(XmlElement file) {
  final url = webUrl(file.trimmedText);
  if (url == null) return null;
  return VastMediaFile(
    url: url,
    delivery: file.attribute('delivery'),
    type: file.attribute('type'),
    bitrate: _positive(file.attribute('bitrate')),
    minBitrate: _positive(file.attribute('minBitrate')),
    maxBitrate: _positive(file.attribute('maxBitrate')),
    width: _positive(file.attribute('width')),
    height: _positive(file.attribute('height')),
    codec: file.attribute('codec'),
    apiFramework: file.attribute('apiFramework'),
  );
}

/// Returns `null` for a `Tracking` element that cannot be used. Not exported.
VastTracking? parseTracking(XmlElement entry) {
  final event = entry.attribute('event');
  final url = webUrl(entry.trimmedText);
  if (event == null || url == null) return null;
  final offset = parseVastOffset(entry.attribute('offset'));
  // A progress event means nothing without the time to send it.
  if (event == 'progress' && offset == null) return null;
  return VastTracking(event: event, url: url, offset: offset);
}

/// A whole number above zero, or `null`.
int? _positive(String? text) {
  final value = int.tryParse(text ?? '');
  return value != null && value > 0 ? value : null;
}

extension on XmlElement {
  List<String> _urls(String name) => [
    for (final child in childrenNamed(name)) ?webUrl(child.trimmedText),
  ];
}
