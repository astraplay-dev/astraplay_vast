import 'dart:math';

/// A bracketed name, plain or percent-encoded.
final _macro = RegExp(r'\[([A-Z_]+)\]|%5B([A-Z_]+)%5D', caseSensitive: false);

final _contentPlayheadMacro = RegExp(
  r'\[CONTENTPLAYHEAD\]|%5BCONTENTPLAYHEAD%5D',
  caseSensitive: false,
);

/// A `%%NAME%%` macro of another vendor.
final _vendorMacro = RegExp(r'%%([A-Z0-9_]+)%%');

final _random = Random();

/// Whether [url] asks for the content playhead. Not exported.
bool usesContentPlayhead(String url) => _contentPlayheadMacro.hasMatch(url);

/// [url] made ready for a request: its VAST macros replaced, both `[NAME]` and
/// `%5BNAME%5D`, in any letter case. Each value is percent-encoded for use in a
/// query.
///
/// - `[CACHEBUSTING]`: 8 random digits, from [random].
/// - `[TIMESTAMP]`: [timestamp], or else now, in ISO 8601 as UTC.
/// - `[ERRORCODE]`, and `[ERROR_CODE]` as VMAP writes it: [errorCode].
/// - `[ERROR_MESSAGE]`, a macro of VMAP: [errorMessage].
/// - `[CONTENTPLAYHEAD]` and `[ADPLAYHEAD]`: [contentPlayhead] and
///   [adPlayhead] as `HH:MM:SS.mmm`.
/// - `[ASSETURI]`: [assetUrl], the URL of the media file.
///
/// One of these without a value is `-1`, which VAST reads as unknown. Any
/// other macro stays as written.
///
/// The percent signs of a `%%NAME%%` macro (capitals, digits and `_`) are
/// written as `%25`, so that the server gets the macro as written. [Uri.parse]
/// would damage it otherwise. To fill such a macro yourself, do it before this
/// call.
String replaceMacros(
  String url, {
  int? errorCode,
  String? errorMessage,
  Duration? contentPlayhead,
  Duration? adPlayhead,
  String? assetUrl,
  DateTime? timestamp,
  Random? random,
}) {
  // One value for the whole URL.
  String? cacheBuster;
  final replaced = url.replaceAllMapped(_macro, (match) {
    final name = (match[1] ?? match[2]!).toUpperCase();
    final String? value;
    switch (name) {
      case 'CACHEBUSTING':
        value = cacheBuster ??= _cacheBuster(random ?? _random);
      case 'TIMESTAMP':
        value = _timestamp(timestamp ?? DateTime.now());
      case 'ERRORCODE' || 'ERROR_CODE':
        value = errorCode?.toString();
      case 'ERROR_MESSAGE':
        value = errorMessage;
      case 'CONTENTPLAYHEAD':
        value = _playhead(contentPlayhead);
      case 'ADPLAYHEAD':
        value = _playhead(adPlayhead);
      case 'ASSETURI':
        value = assetUrl;
      default:
        return match[0]!;
    }
    return Uri.encodeComponent(value ?? '-1');
  });
  return replaced.replaceAllMapped(
    _vendorMacro,
    (match) => '%25%25${match[1]}%25%25',
  );
}

String _cacheBuster(Random random) =>
    '${random.nextInt(100000000)}'.padLeft(8, '0');

/// Milliseconds are enough, and UTC gives the value a time zone.
String _timestamp(DateTime time) => DateTime.fromMillisecondsSinceEpoch(
  time.millisecondsSinceEpoch,
  isUtc: true,
).toIso8601String();

String? _playhead(Duration? time) {
  if (time == null) return null;
  final ms = time.isNegative ? 0 : time.inMilliseconds;
  String pad(int value, [int width = 2]) => '$value'.padLeft(width, '0');
  return '${pad(ms ~/ 3600000)}:${pad(ms ~/ 60000 % 60)}:'
      '${pad(ms ~/ 1000 % 60)}.${pad(ms % 1000, 3)}';
}
