import 'offset.dart';

/// A parsed VAST response.
///
/// Every URL in this model is the trimmed text of the document, so that macros
/// such as `[ERRORCODE]` and `%%CACHEBUSTER%%` stay as written. Each one is
/// `http` or `https` with a host; `//host/path` is given as `https:`.
final class VastDocument {
  /// Creates a document. The lists are copied and cannot be changed.
  VastDocument({
    this.version,
    List<VastAd> ads = const [],
    List<String> errorUrls = const [],
  }) : ads = List.unmodifiable(ads),
       errorUrls = List.unmodifiable(errorUrls);

  /// The `version` attribute of the root element, if it has one.
  final String? version;

  /// All ads, in document order.
  final List<VastAd> ads;

  /// URLs to call when the response has no ad.
  final List<String> errorUrls;

  /// The ads of the ad pod: those with a sequence number, in playing order.
  List<VastAd> get pod {
    final indexed = [
      for (final (index, ad) in ads.indexed)
        if (ad.sequence != null) (ad.sequence!, index, ad),
    ];
    // The index keeps document order when two ads share a sequence number.
    indexed.sort(
      (a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2),
    );
    return List.unmodifiable([for (final entry in indexed) entry.$3]);
  }

  /// The ads without a sequence number, in document order.
  List<VastAd> get standaloneAds =>
      List.unmodifiable(ads.where((ad) => ad.sequence == null));
}

/// One `Ad` element: either a [VastInLine] or a [VastWrapper].
sealed class VastAd {
  VastAd({
    this.id,
    this.sequence,
    this.adSystem,
    this.title,
    List<String> impressionUrls = const [],
    List<String> errorUrls = const [],
    List<VastLinear> creatives = const [],
  }) : impressionUrls = List.unmodifiable(impressionUrls),
       errorUrls = List.unmodifiable(errorUrls),
       creatives = List.unmodifiable(creatives);

  /// The `id` attribute of the ad.
  final String? id;

  /// The position in an ad pod, starting at 1, or `null` outside a pod.
  final int? sequence;

  /// The name of the ad server.
  final String? adSystem;

  /// The ad title.
  final String? title;

  /// URLs to call when the ad is shown.
  final List<String> impressionUrls;

  /// URLs to call when the ad fails.
  final List<String> errorUrls;

  /// The linear creatives. Other kinds of creative are not kept.
  final List<VastLinear> creatives;
}

/// An ad that carries its own media.
final class VastInLine extends VastAd {
  /// Creates an inline ad.
  VastInLine({
    super.id,
    super.sequence,
    super.adSystem,
    super.title,
    super.impressionUrls,
    super.errorUrls,
    super.creatives,
  });
}

/// An ad that points to another VAST response.
final class VastWrapper extends VastAd {
  /// Creates a wrapper ad.
  VastWrapper({
    required this.adTagUrl,
    this.followAdditionalWrappers,
    this.allowMultipleAds,
    this.fallbackOnNoAd,
    super.id,
    super.sequence,
    super.adSystem,
    super.title,
    super.impressionUrls,
    super.errorUrls,
    super.creatives,
  });

  /// Where the next VAST response is. `null` if the wrapper has no usable
  /// `VASTAdTagURI`.
  final String? adTagUrl;

  /// Whether wrappers in the next response may be followed. `null` if the
  /// attribute is absent.
  final bool? followAdditionalWrappers;

  /// Whether the next response may hold more than one ad. `null` if the
  /// attribute is absent.
  final bool? allowMultipleAds;

  /// Whether another ad may be used when the next response has none. `null` if
  /// the attribute is absent.
  final bool? fallbackOnNoAd;
}

/// A video creative that plays before, during or after the content.
final class VastLinear {
  /// Creates a linear creative. The lists are copied and cannot be changed.
  VastLinear({
    this.id,
    this.adId,
    this.sequence,
    this.duration,
    this.skipOffset,
    List<VastMediaFile> mediaFiles = const [],
    List<VastTracking> trackingEvents = const [],
    this.clickThroughUrl,
    List<String> clickTrackingUrls = const [],
  }) : mediaFiles = List.unmodifiable(mediaFiles),
       trackingEvents = List.unmodifiable(trackingEvents),
       clickTrackingUrls = List.unmodifiable(clickTrackingUrls);

  /// The `id` attribute of the `Creative` element.
  final String? id;

  /// The `adId` attribute of the `Creative` element (`AdID` in VAST 2.0).
  final String? adId;

  /// The preferred order of the creative within its ad.
  final int? sequence;

  /// The length of the video. Wrappers usually do not give one.
  final Duration? duration;

  /// When the viewer may skip. `null` means the ad cannot be skipped.
  final VastOffset? skipOffset;

  /// The video files to choose from.
  final List<VastMediaFile> mediaFiles;

  /// URLs to call during playback.
  final List<VastTracking> trackingEvents;

  /// The page to open when the viewer selects the ad.
  final String? clickThroughUrl;

  /// URLs to call when the viewer selects the ad.
  final List<String> clickTrackingUrls;
}

/// One `MediaFile` element.
final class VastMediaFile {
  /// Creates a media file.
  const VastMediaFile({
    required this.url,
    this.delivery,
    this.type,
    this.bitrate,
    this.minBitrate,
    this.maxBitrate,
    this.width,
    this.height,
    this.codec,
    this.apiFramework,
  });

  /// Where the file is.
  final String url;

  /// `progressive` or `streaming`.
  final String? delivery;

  /// The MIME type, for example `video/mp4`.
  final String? type;

  /// The average bitrate in kbps.
  final int? bitrate;

  /// The lowest bitrate of a streaming file, in kbps.
  final int? minBitrate;

  /// The highest bitrate of a streaming file, in kbps.
  final int? maxBitrate;

  /// The width in pixels.
  final int? width;

  /// The height in pixels.
  final int? height;

  /// The codec, for example `H.264`.
  final String? codec;

  /// The API the file needs, for example `VPAID`. Such a file is a program,
  /// not only a video.
  final String? apiFramework;
}

/// One `Tracking` element: a URL to call when an event happens.
final class VastTracking {
  /// Creates a tracking entry.
  const VastTracking({required this.event, required this.url, this.offset});

  /// The event name as written in the document, for example `midpoint`.
  final String event;

  /// The URL to call.
  final String url;

  /// When to call the URL. Always set for `progress` events.
  final VastOffset? offset;
}
