import '../beacons.dart';
import '../http_get.dart';
import 'macros.dart';
import 'model.dart';
import 'parser.dart';

/// Returns the body found at [url], and throws if it cannot be had.
///
/// It must enforce its own limits. The resolver stops waiting after its
/// timeout, but it cannot stop the request or limit the size of the body.
typedef VastFetcher = Future<String> Function(Uri url);

/// Why an ad, or a whole response, could not be used.
final class VastError {
  /// Creates an error.
  const VastError(this.code, this.message);

  /// The VAST error code: 100 XML parse error, 300 wrapper error, 301 timeout
  /// or unreachable URI, 302 wrapper limit, 303 no ads.
  final int code;

  /// A short description for logs.
  final String message;

  @override
  String toString() => 'VastError($code): $message';
}

/// An ad with its wrapper chain already followed.
final class ResolvedAd {
  /// Creates a resolved ad. The lists are copied and cannot be changed.
  ResolvedAd({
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

  ResolvedAd _at(int? sequence) => ResolvedAd(
    id: id,
    sequence: sequence,
    adSystem: adSystem,
    title: title,
    impressionUrls: impressionUrls,
    errorUrls: errorUrls,
    creatives: creatives,
  );

  /// The `id` attribute of the inline ad.
  final String? id;

  /// The position in the ad pod, or `null` outside it. An ad reached through
  /// a wrapper in a pod has the position of that wrapper.
  final int? sequence;

  /// The name of the ad server of the inline ad.
  final String? adSystem;

  /// The ad title.
  final String? title;

  /// URLs to call when the ad is shown: the wrappers' first, then the inline
  /// ad's.
  final List<String> impressionUrls;

  /// URLs to call when the ad fails, in the same order.
  final List<String> errorUrls;

  /// The linear creatives of the inline ad. Their tracking events and click
  /// tracking include those of every wrapper.
  final List<VastLinear> creatives;
}

/// What a [VastResolver] found.
final class VastResult {
  /// Creates a result. The lists are copied and cannot be changed.
  VastResult(List<ResolvedAd> ads, List<VastError> errors)
    : ads = List.unmodifiable(ads),
      errors = List.unmodifiable(errors);

  /// The usable ads: those of the pod in playing order, then the others.
  ///
  /// There is at most one pod. It is the pod of the first response, or else the
  /// first one found behind its wrappers, in document order. The ads of any
  /// other pod keep their playing order but have no sequence.
  final List<ResolvedAd> ads;

  /// What went wrong. It can be non-empty when [ads] is too.
  final List<VastError> errors;
}

/// Follows wrapper ads until it reaches the inline ads.
///
/// A response that cannot be used does not throw. It gives a [VastError], and
/// the error URLs of its wrapper chain are called.
final class VastResolver {
  /// Creates a resolver.
  ///
  /// The macros of wrapper tag URLs and error URLs are replaced, and one with
  /// no value here, such as `[CONTENTPLAYHEAD]`, becomes `-1`: see
  /// [replaceMacros].
  ///
  /// [fetch] reads a URL. The default is an HTTP GET where a status outside
  /// 2xx is a failure. It closes the connection after [timeout], or when the
  /// body passes [maxResponseBytes]. A [fetch] of your own must enforce its own
  /// limits: see [VastFetcher].
  ///
  /// Error URLs go to [onErrorUrl] if given. Otherwise each is requested with
  /// a GET that does not read the answer, at most 6 at the same time together
  /// with the default beacons of the trackers.
  ///
  /// Throws [ArgumentError] if [maxRequests] or [maxResponseBytes] is below 1.
  VastResolver({
    VastFetcher? fetch,
    this.maxWrapperDepth = 5,
    this.maxRequests = 50,
    this.maxResponseBytes = 5 * 1024 * 1024,
    this.timeout = const Duration(seconds: 5),
    this.onErrorUrl,
  }) : _customFetch = fetch {
    _checkPositive(maxRequests, 'maxRequests');
    _checkPositive(maxResponseBytes, 'maxResponseBytes');
  }

  final VastFetcher? _customFetch;

  /// The most wrappers followed to reach one ad.
  final int maxWrapperDepth;

  /// The most ad tags read by one call of [resolve], [resolveXml] or
  /// [resolveDocument], whatever the shape of the responses. The tag given to
  /// [resolve] counts as one, and error URLs do not count. A wrapper over the
  /// limit is not followed.
  final int maxRequests;

  /// The most bytes the default fetch reads of one response, after
  /// decompression. A longer response is given up with code 301. The default is
  /// 5 MB. It does not apply to a `fetch` of your own.
  final int maxResponseBytes;

  /// How long to wait for each request. It is not a limit on a whole call,
  /// which can take several times as long.
  final Duration timeout;

  /// Called with each error URL, its macros already replaced. One call of a
  /// `resolve` method gives the same URL, as written, only once for each code,
  /// and at most 100 error URLs in all. So a wrapper with several children that
  /// fail with the same code is told once.
  final BeaconSender? onErrorUrl;

  /// Reads the VAST response at [tag] and follows its wrappers.
  ///
  /// If [followWrappers] is false, a wrapper is not followed and gives code
  /// 302. If [allowMultipleAds] is false, only the first ad outside a pod is
  /// taken from each response, as for a wrapper that says so. `null` allows
  /// both. They are the `followRedirects` and `allowMultipleAds` of a VMAP
  /// `AdSource`.
  Future<VastResult> resolve(
    Uri tag, {
    bool? followWrappers,
    bool? allowMultipleAds,
  }) => _load(
    tag,
    const [],
    _Call(maxRequests - 1, followWrappers, allowMultipleAds),
  );

  /// Like [resolve], for a response you already have.
  Future<VastResult> resolveXml(
    String xml, {
    bool? followWrappers,
    bool? allowMultipleAds,
  }) => _response(
    xml,
    const [],
    _Call(maxRequests, followWrappers, allowMultipleAds),
  );

  /// Like [resolveXml], for a response that is already parsed, such as the
  /// one of an `InlineVastSource`.
  Future<VastResult> resolveDocument(
    VastDocument document, {
    bool? followWrappers,
    bool? allowMultipleAds,
  }) => _document(
    document,
    const [],
    _Call(maxRequests, followWrappers, allowMultipleAds),
  );

  /// [chain] holds the wrappers that led here, outermost first.
  Future<VastResult> _load(Uri url, List<VastWrapper> chain, _Call call) async {
    final String xml;
    try {
      final fetch = _customFetch;
      xml = fetch == null
          ? await httpFetch(url, timeout: timeout, maxBytes: maxResponseBytes)
          : await fetch(url).timeout(timeout);
    } catch (e) {
      return _fail(call, 301, 'Could not load $url: $e', _errorUrls(chain));
    }
    return _response(xml, chain, call);
  }

  Future<VastResult> _response(
    String xml,
    List<VastWrapper> chain,
    _Call call,
  ) async {
    // An ad server without an ad often answers HTTP 204 or nothing at all.
    if (xml.trim().isEmpty) {
      return _fail(call, 303, 'The response is empty', _errorUrls(chain));
    }
    final VastDocument document;
    try {
      document = parseVast(xml);
    } on VastParseException catch (e) {
      return _fail(call, 100, e.message, _errorUrls(chain));
    }
    return _document(document, chain, call);
  }

  Future<VastResult> _document(
    VastDocument document,
    List<VastWrapper> chain,
    _Call call,
  ) async {
    var pod = document.pod;
    var standalone = document.standaloneAds;
    if (call.allowMultipleAds == false ||
        chain.any((wrapper) => wrapper.allowMultipleAds == false)) {
      pod = const [];
      standalone = standalone.take(1).toList();
    }
    if (pod.isEmpty && standalone.isEmpty) {
      return _fail(call, 303, 'The response has no usable ad', [
        ..._errorUrls(chain),
        ...document.errorUrls,
      ]);
    }

    // All ads load together. Results are read in document order.
    final results = await Future.wait([
      for (final ad in [...pod, ...standalone]) _ad(ad, chain, call),
    ]);
    // The standalone results that have ads and are still to be placed.
    final unused = [
      for (final result in results.skip(pod.length))
        if (result.ads.isNotEmpty) result,
    ];
    final podAds = <ResolvedAd>[];
    for (final (index, ad) in pod.indexed) {
      var found = results[index].ads;
      // An empty slot may be filled by a standalone ad of the same response.
      final mayReplace = ad is VastWrapper && ad.fallbackOnNoAd == true;
      if (found.isEmpty && mayReplace && unused.isNotEmpty) {
        found = unused.removeAt(0).ads;
      }
      podAds.addAll(_inSlot(found, ad.sequence!));
    }
    final others = <ResolvedAd>[];
    for (final result in unused) {
      // Without a pod so far, the first one behind a wrapper becomes the pod.
      final takePod = podAds.isEmpty;
      for (final ad in result.ads) {
        if (takePod && ad.sequence != null) {
          podAds.add(ad);
        } else {
          others.add(ad._at(null));
        }
      }
    }
    return VastResult(
      [...podAds, ...others],
      [for (final result in results) ...result.errors],
    );
  }

  Future<VastResult> _ad(VastAd ad, List<VastWrapper> chain, _Call call) async {
    switch (ad) {
      case VastInLine():
        return VastResult([_merge(ad, chain)], const []);
      case VastWrapper():
        final next = [...chain, ad];
        final adTagUrl = ad.adTagUrl;
        // A wrapper made by hand can hold a URL that does not parse.
        final url = adTagUrl == null
            ? null
            : Uri.tryParse(replaceMacros(adTagUrl));
        if (url == null) {
          return _fail(
            call,
            300,
            'A wrapper has no usable VASTAdTagURI',
            _errorUrls(next),
          );
        }
        if (call.followWrappers == false ||
            chain.length >= maxWrapperDepth ||
            chain.any((w) => w.followAdditionalWrappers == false)) {
          return _fail(
            call,
            302,
            'Wrapper limit reached at $adTagUrl',
            _errorUrls(next),
          );
        }
        if (call.requestsLeft <= 0) {
          return _fail(
            call,
            302,
            'Request limit reached at $adTagUrl',
            _errorUrls(next),
          );
        }
        call.requestsLeft--;
        return _load(url, next, call);
    }
  }

  VastResult _fail(
    _Call call,
    int code,
    String message,
    List<String> errorUrls,
  ) {
    for (final url in errorUrls) {
      if (call.reported.length >= _maxErrorBeacons) break;
      // Keyed as written: replacing gives a new cache buster each time.
      if (call.reported.add((url, code))) {
        _report(replaceMacros(url, errorCode: code));
      }
    }
    return VastResult(const [], [VastError(code, message)]);
  }

  /// Reporting is best effort: it must not break resolving.
  void _report(String url) =>
      sendBeacon(url, onErrorUrl ?? (uri) => httpPing(uri, timeout));
}

/// The most error URLs sent by one call of a `resolve` method.
const _maxErrorBeacons = 100;

void _checkPositive(int value, String name) {
  if (value < 1) throw ArgumentError.value(value, name, 'must be 1 or more');
}

/// The options of one call of a `resolve` method, and what it has used up.
final class _Call {
  _Call(this.requestsLeft, this.followWrappers, this.allowMultipleAds);

  final bool? followWrappers;
  final bool? allowMultipleAds;

  int requestsLeft;

  /// The error URLs already sent, each with its code.
  final reported = <(String, int)>{};
}

List<String> _errorUrls(List<VastWrapper> chain) => [
  for (final wrapper in chain) ...wrapper.errorUrls,
];

/// The ads that take the pod position [sequence]: the pod they form, or else
/// the first of them.
Iterable<ResolvedAd> _inSlot(List<ResolvedAd> ads, int sequence) {
  final pod = ads.where((ad) => ad.sequence != null);
  return [for (final ad in pod.isEmpty ? ads.take(1) : pod) ad._at(sequence)];
}

ResolvedAd _merge(VastInLine ad, List<VastWrapper> chain) {
  final wrapped = [for (final wrapper in chain) ...wrapper.creatives];
  final tracking = [for (final linear in wrapped) ...linear.trackingEvents];
  final clicks = [for (final linear in wrapped) ...linear.clickTrackingUrls];
  return ResolvedAd(
    id: ad.id,
    sequence: ad.sequence,
    adSystem: ad.adSystem,
    title: ad.title,
    impressionUrls: [
      for (final wrapper in chain) ...wrapper.impressionUrls,
      ...ad.impressionUrls,
    ],
    errorUrls: [..._errorUrls(chain), ...ad.errorUrls],
    creatives: [
      for (final linear in ad.creatives)
        VastLinear(
          id: linear.id,
          adId: linear.adId,
          sequence: linear.sequence,
          duration: linear.duration,
          skipOffset: linear.skipOffset,
          mediaFiles: linear.mediaFiles,
          trackingEvents: [...tracking, ...linear.trackingEvents],
          clickThroughUrl: linear.clickThroughUrl,
          clickTrackingUrls: [...clicks, ...linear.clickTrackingUrls],
        ),
    ],
  );
}
