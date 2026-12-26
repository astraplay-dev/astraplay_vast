/// XML reading shared by the VAST and VMAP parsers. Not exported.
library;

import 'package:xml/xml.dart';

/// The root element of [xml], which must be called [name].
///
/// Throws what [error] makes of a message if [xml] is not well formed or its
/// root is something else.
XmlElement readRoot(
  String xml,
  String name,
  FormatException Function(String message) error,
) {
  final XmlDocument document;
  try {
    // trim() also removes a byte order mark.
    document = XmlDocument.parse(xml.trim());
  } on XmlException catch (e) {
    throw error('Malformed XML: ${e.message}');
  }
  // The XML parser lets through text and extra elements around the root.
  final elements = document.childElements.toList();
  final hasText = document.children.whereType<XmlText>().any(
    (node) => node.value.trim().isNotEmpty,
  );
  if (elements.length != 1 || hasText) {
    throw error('Malformed XML: expected one root element');
  }
  final root = elements.single;
  if (root.name.local != name) {
    throw error('The root element is "${root.name.local}", not "$name"');
  }
  return root;
}

/// [text] if it is an `http` or `https` URL with a host, or `null`.
///
/// The text itself is returned, because [Uri] rewrites macros and escapes.
/// `//host/path` gets `https:` in front.
String? webUrl(String? text) {
  if (text == null) return null;
  final url = text.startsWith('//') ? 'https:$text' : text;
  final uri = Uri.tryParse(url);
  final isWeb = uri != null && (uri.isScheme('http') || uri.isScheme('https'));
  return isWeb && uri.host.isNotEmpty ? url : null;
}

/// `true` or `1`, `false` or `0`, in any case. Anything else is `null`.
bool? parseBool(String? text) => switch (text?.toLowerCase()) {
  'true' || '1' => true,
  'false' || '0' => false,
  _ => null,
};

/// Lookups by local name, so namespaces and prefixes do not matter.
extension XmlReading on XmlElement {
  /// The child elements called [name].
  Iterable<XmlElement> childrenNamed(String name) =>
      childElements.where((child) => child.name.local == name);

  /// The first child element called [name].
  XmlElement? childNamed(String name) => childrenNamed(name).firstOrNull;

  /// The elements called [name] inside the children called [parent].
  Iterable<XmlElement> grandchildren(String parent, String name) =>
      childrenNamed(parent).expand((element) => element.childrenNamed(name));

  /// The text and CDATA inside, trimmed. `null` if empty. (`XmlNode` has its
  /// own `text`, which would hide an extension member of that name.)
  String? get trimmedText => _nonEmpty(innerText);

  /// The [trimmedText] of the first child called [name].
  String? childText(String name) => childNamed(name)?.trimmedText;

  /// The trimmed attribute, or `null` if absent or empty.
  String? attribute(String name) => _nonEmpty(getAttribute(name));
}

String? _nonEmpty(String? text) {
  final trimmed = text?.trim() ?? '';
  return trimmed.isEmpty ? null : trimmed;
}
