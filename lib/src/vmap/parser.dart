import 'package:xml/xml.dart';

import '../vast/offset.dart';
import '../vast/parser.dart';
import '../xml_reading.dart';
import 'model.dart';

/// The input is not well formed XML, or its root element is not `VMAP`.
final class VmapParseException implements FormatException {
  /// Creates the exception.
  const VmapParseException(this.message, [this.source, this.offset]);

  @override
  final String message;

  @override
  final dynamic source;

  @override
  final int? offset;

  @override
  String toString() => 'VmapParseException: $message';
}

/// Parses a VMAP 1.0 document.
///
/// Any namespace prefix works. A break is left out if it has no usable
/// `timeOffset` or ad source; `CustomAdData` is not a usable source.
///
/// Throws [VmapParseException] if [xml] is not well formed XML or the root
/// element is not `VMAP`.
VmapDocument parseVmap(String xml) {
  final root = readRoot(
    xml,
    'VMAP',
    (message) => VmapParseException(message, xml),
  );
  return VmapDocument(
    version: root.attribute('version'),
    breaks: [for (final element in root._vmap('AdBreak')) ?_adBreak(element)],
  );
}

/// Returns `null` for a break that cannot be used.
AdBreak? _adBreak(XmlElement element) {
  final offset = _offset(element.attribute('timeOffset'));
  final source = _source(element._vmap('AdSource').firstOrNull);
  if (offset == null || source == null) return null;
  final repeatAfter = parseVastTime(element.attribute('repeatAfter'));
  return AdBreak(
    id: element.attribute('breakId'),
    offset: offset,
    source: source,
    breakTypes: [
      for (final type in (element.attribute('breakType') ?? '').split(','))
        if (type.trim().isNotEmpty) type.trim(),
    ],
    trackingEvents: [
      for (final events in element._vmap('TrackingEvents'))
        for (final entry in events._vmap('Tracking')) ?parseTracking(entry),
    ],
    repeatAfter: repeatAfter == Duration.zero ? null : repeatAfter,
  );
}

AdBreakOffset? _offset(String? text) {
  if (text == null) return null;
  if (text == 'start') return const AdBreakStart();
  if (text == 'end') return const AdBreakEnd();
  if (text.startsWith('#')) {
    final position = int.tryParse(text.substring(1));
    return position != null && position > 0 ? AdBreakPosition(position) : null;
  }
  return switch (parseVastOffset(text)) {
    VastTimeOffset(:final time) => AdBreakTime(time),
    VastPercentOffset(:final percent) => AdBreakPercentage(percent),
    null => null,
  };
}

AdSource? _source(XmlElement? element) {
  if (element == null) return null;
  final allowMultipleAds = parseBool(element.attribute('allowMultipleAds'));
  final followRedirects = parseBool(element.attribute('followRedirects'));
  // VASTAdData is the 1.0.1 name, VASTData the 1.0 one.
  final data =
      element._vmap('VASTAdData').firstOrNull ??
      element._vmap('VASTData').firstOrNull;
  // The VAST element has its own namespace, or none.
  final vast = data?.childNamed('VAST');
  if (vast != null) {
    return InlineVastSource(
      parseVastElement(vast),
      allowMultipleAds: allowMultipleAds,
      followRedirects: followRedirects,
    );
  }
  final tag = element._vmap('AdTagURI').firstOrNull;
  final url = webUrl(tag?.trimmedText);
  if (url == null) return null;
  return AdTagSource(
    url,
    templateType: tag!.attribute('templateType'),
    allowMultipleAds: allowMultipleAds,
    followRedirects: followRedirects,
  );
}

extension on XmlElement {
  /// The children called [name] in the namespace of this element, whatever
  /// prefix they use.
  Iterable<XmlElement> _vmap(String name) => childrenNamed(
    name,
  ).where((child) => child.name.namespaceUri == this.name.namespaceUri);
}
