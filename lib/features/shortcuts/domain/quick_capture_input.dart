/// What the quick-capture panel typed, reduced to the body of one text capture.
enum QuickCaptureKind { text, link }

class QuickCaptureInput {
  const QuickCaptureInput._(this.kind, this.body);

  final QuickCaptureKind kind;

  /// The text persisted through `RecordingsController.addTextNote`.
  final String body;

  /// Null when [text] is whitespace-only: there is nothing to capture.
  ///
  /// A link is a trimmed input that is exactly one `http(s)://` URL. It is
  /// stored as the bare URL, or as `[name](url)` when [name] is non-blank
  /// (`\`, `[` and `]` in the name are backslash-escaped, and a URL holding
  /// `(` or `)` is written as `<url>`). The input is kept verbatim, so a
  /// trailing `.` stays part of the URL: one whitespace-free token is a link,
  /// with no guessing about sentence punctuation.
  /// A URL with any text around it is plain text, and [name] is ignored.
  static QuickCaptureInput? parse(String text, String? name) {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    if (!isLink(trimmed)) {
      return QuickCaptureInput._(QuickCaptureKind.text, trimmed);
    }
    // Line breaks would split the markdown link across lines.
    final String label = (name ?? '')
        .trim()
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAllMapped(RegExp(r'[\\\[\]]'), (Match m) => '\\${m[0]}');
    if (label.isEmpty) {
      return QuickCaptureInput._(QuickCaptureKind.link, trimmed);
    }
    // CommonMark: parentheses would end a bare destination early, so they need
    // the angle-bracket form.
    final String destination = trimmed.contains(RegExp(r'[()]'))
        ? '<$trimmed>'
        : trimmed;
    return QuickCaptureInput._(QuickCaptureKind.link, '[$label]($destination)');
  }

  /// Whether the trimmed [text] is a single http(s) URL, and so earns a Name.
  static bool isLink(String text) {
    final String trimmed = text.trim();
    if (trimmed.isEmpty || RegExp(r'\s').hasMatch(trimmed)) return false;
    final Uri? uri = Uri.tryParse(trimmed);
    return uri != null &&
        uri.hasAuthority &&
        uri.host.isNotEmpty &&
        (uri.scheme == 'http' || uri.scheme == 'https');
  }
}
