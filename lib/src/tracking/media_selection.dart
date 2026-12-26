import '../vast/model.dart';

/// Picks the file to play: progressive MP4 or HLS, unless [types] says
/// otherwise. Types are compared without regard to letter case.
///
/// It gives the file with the largest picture, then the highest bitrate, among
/// those within [maxWidth], [maxHeight] and [maxBitrate] (in kbps). When none
/// is within all of them, it gives the lowest bitrate among those within
/// [maxWidth] and [maxHeight], and else the smallest picture. A width, height
/// or bitrate that the file does not state passes its limit, and does not make
/// a file preferred.
///
/// VPAID and JavaScript files are never picked. Returns `null` when there is no
/// playable file: report error 403 then.
VastMediaFile? selectMediaFile(
  List<VastMediaFile> files, {
  int maxWidth = 3840,
  int maxHeight = 2160,
  int? maxBitrate,
  List<String> types = const [
    'video/mp4',
    'application/x-mpegURL',
    'application/vnd.apple.mpegurl',
  ],
}) {
  final wanted = {for (final type in types) type.toLowerCase()};
  VastMediaFile? best;
  VastMediaFile? lightest;
  VastMediaFile? smallest;
  for (final file in files) {
    // Parameters such as `; codecs=` are not part of the type.
    final type = file.type?.split(';').first.trim().toLowerCase();
    if (type == null || !wanted.contains(type)) continue;
    if (type.contains('javascript')) continue;
    if (file.apiFramework?.toUpperCase() == 'VPAID') continue;

    final bitrate = _bitrate(file);
    final fitsSize =
        (file.width ?? 0) <= maxWidth && (file.height ?? 0) <= maxHeight;
    final fitsBitrate = maxBitrate == null || (bitrate ?? 0) <= maxBitrate;
    if (fitsSize && fitsBitrate) {
      if (best == null || _isBetter(file, best)) best = file;
    } else if (fitsSize) {
      if (lightest == null || _isLighter(file, lightest)) lightest = file;
    } else {
      if (smallest == null || _isSmaller(file, smallest)) smallest = file;
    }
  }
  return best ?? lightest ?? smallest;
}

int? _bitrate(VastMediaFile file) =>
    file.bitrate ?? file.maxBitrate ?? file.minBitrate;

int? _pixels(VastMediaFile file) {
  final width = file.width;
  final height = file.height;
  return width == null || height == null ? null : width * height;
}

bool _isBetter(VastMediaFile a, VastMediaFile b) {
  final pixels = (_pixels(a) ?? 0).compareTo(_pixels(b) ?? 0);
  if (pixels != 0) return pixels > 0;
  return (_bitrate(a) ?? 0) > (_bitrate(b) ?? 0);
}

// Larger than any real picture or bitrate, and exact also on the web.
const _unknown = 0x1FFFFFFFFFFFFF;

/// By bitrate, then picture.
bool _isLighter(VastMediaFile a, VastMediaFile b) {
  final bitrate = (_bitrate(a) ?? _unknown).compareTo(_bitrate(b) ?? _unknown);
  if (bitrate != 0) return bitrate < 0;
  return (_pixels(a) ?? _unknown) < (_pixels(b) ?? _unknown);
}

/// By picture, then bitrate.
bool _isSmaller(VastMediaFile a, VastMediaFile b) {
  final pixels = (_pixels(a) ?? _unknown).compareTo(_pixels(b) ?? _unknown);
  if (pixels != 0) return pixels < 0;
  return (_bitrate(a) ?? _unknown) < (_bitrate(b) ?? _unknown);
}
