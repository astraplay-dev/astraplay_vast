import '../vast/model.dart';

/// A parsed VMAP ad schedule.
final class VmapDocument {
  /// Creates a document. The list is copied and cannot be changed.
  VmapDocument({this.version, List<AdBreak> breaks = const []})
    : breaks = List.unmodifiable(breaks);

  /// The `version` attribute of the root element, if it has one.
  final String? version;

  /// The usable ad breaks, in document order.
  final List<AdBreak> breaks;
}

/// One `AdBreak` element: where ads play and where they come from.
final class AdBreak {
  /// Creates an ad break. The lists are copied and cannot be changed.
  AdBreak({
    required this.offset,
    required this.source,
    this.id,
    List<String> breakTypes = const [],
    List<VastTracking> trackingEvents = const [],
    this.repeatAfter,
  }) : breakTypes = List.unmodifiable(breakTypes),
       trackingEvents = List.unmodifiable(trackingEvents);

  /// Creates a break before the content with the ads of one ad tag, for an app
  /// that has no VMAP schedule.
  AdBreak.preRoll(String adTagUrl)
    : this(offset: const AdBreakStart(), source: AdTagSource(adTagUrl));

  /// The `breakId` attribute.
  final String? id;

  /// Where in the content the break is.
  final AdBreakOffset offset;

  /// The values of `breakType`, for example `linear` or `display`. Empty if
  /// the attribute is missing, which `AdBreakScheduler` reads as `linear`.
  final List<String> breakTypes;

  /// Where the ads of the break are.
  final AdSource source;

  /// URLs to call for the break, for the events `breakStart`, `breakEnd` and
  /// `error`. `AdBreakTracker` sends them.
  final List<VastTracking> trackingEvents;

  /// How long after the break it happens again, and again after that.
  /// `AdBreakScheduler` ignores a value under 1 second.
  final Duration? repeatAfter;
}

/// Where the ads of a break are: an [AdTagSource] or an [InlineVastSource].
sealed class AdSource {
  const AdSource({this.allowMultipleAds, this.followRedirects});

  /// Whether more than one ad of the response may be used. `null` if the
  /// attribute is absent. Give it to the `resolve` methods of `VastResolver`.
  final bool? allowMultipleAds;

  /// Whether wrappers in the response may be followed. `null` if the attribute
  /// is absent. Give it to the `resolve` methods of `VastResolver`, as
  /// `followWrappers`.
  final bool? followRedirects;
}

/// Ads to be read from a URL.
final class AdTagSource extends AdSource {
  /// Creates an ad tag source.
  const AdTagSource(
    this.adTagUrl, {
    this.templateType,
    super.allowMultipleAds,
    super.followRedirects,
  });

  /// The `AdTagURI`, as written in the document.
  final String adTagUrl;

  /// The kind of response at [adTagUrl], for example `vast3`.
  final String? templateType;
}

/// A VAST response written inside the VMAP document.
final class InlineVastSource extends AdSource {
  /// Creates an inline source.
  const InlineVastSource(
    this.document, {
    super.allowMultipleAds,
    super.followRedirects,
  });

  /// The VAST document. It may hold wrappers.
  final VastDocument document;
}

/// The `timeOffset` of a break.
sealed class AdBreakOffset {
  const AdBreakOffset();
}

/// `start`: before the content.
final class AdBreakStart extends AdBreakOffset {
  /// Creates a start offset.
  const AdBreakStart();
}

/// `end`: after the content.
final class AdBreakEnd extends AdBreakOffset {
  /// Creates an end offset.
  const AdBreakEnd();
}

/// A time in the content, written `HH:MM:SS` or `HH:MM:SS.mmm`.
final class AdBreakTime extends AdBreakOffset {
  /// Creates a time offset.
  const AdBreakTime(this.time);

  /// The time from the start of the content.
  final Duration time;
}

/// A share of the content, written `n%`.
final class AdBreakPercentage extends AdBreakOffset {
  /// Creates a percentage offset.
  const AdBreakPercentage(this.percent);

  /// The share of the content duration, from 0 to 100.
  final double percent;
}

/// `#n`: the n-th break opportunity marked in the content itself.
final class AdBreakPosition extends AdBreakOffset {
  /// Creates a position offset.
  const AdBreakPosition(this.position);

  /// The number of the cue point, starting at 1.
  final int position;
}
