import 'capture_type.dart';

/// What one draft item is: typed text (a note or a pasted URL, kept verbatim)
/// or a copy of a file the user attached.
enum CaptureDraftItemKind {
  text,
  file;

  /// Degrades to [text], the rule every persisted enum here follows.
  static CaptureDraftItemKind fromName(String? name) {
    for (final CaptureDraftItemKind kind in values) {
      if (kind.name == name) return kind;
    }
    return text;
  }
}

/// One piece of material added to a capture before SAVE.
///
/// A file item points at a copy inside the draft directory, never at the
/// picked path: a picker hands out temporary paths on mobile, and the draft
/// has to outlive the process that picked them.
class CaptureDraftItem {
  const CaptureDraftItem({
    required this.id,
    required this.kind,
    required this.createdAt,
    this.text,
    this.filePath,
    this.fileName,
    this.type,
    this.mimeType,
  });

  final String id;
  final CaptureDraftItemKind kind;
  final DateTime createdAt;

  /// The body of a [CaptureDraftItemKind.text] item.
  final String? text;

  /// The draft-owned copy of a [CaptureDraftItemKind.file] item.
  final String? filePath;

  /// The name the file had when it was picked, for display only.
  final String? fileName;

  /// The capture type the file will be processed as once it becomes a segment.
  final CaptureType? type;
  final String? mimeType;

  bool get isUrl => kind == CaptureDraftItemKind.text && looksLikeUrl(text);

  CaptureDraftItem copyWith({String? text}) => CaptureDraftItem(
    id: id,
    kind: kind,
    createdAt: createdAt,
    text: text ?? this.text,
    filePath: filePath,
    fileName: fileName,
    type: type,
    mimeType: mimeType,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'kind': kind.name,
    'createdAt': createdAt.toIso8601String(),
    if (text != null) 'text': text,
    if (filePath != null) 'filePath': filePath,
    if (fileName != null) 'fileName': fileName,
    if (type != null) 'type': type!.name,
    if (mimeType != null) 'mimeType': mimeType,
  };

  /// Null for an entry that cannot be used: no id, a text item with no text,
  /// or a file item with no path. Dropped one at a time by the caller.
  static CaptureDraftItem? tryFromJson(Map<String, dynamic> json) {
    final Object? id = json['id'];
    if (id is! String || id.isEmpty) return null;
    final CaptureDraftItemKind kind = CaptureDraftItemKind.fromName(
      json['kind'] as String?,
    );
    final String? text = json['text'] is String ? json['text'] as String : null;
    final String? filePath = json['filePath'] is String
        ? json['filePath'] as String
        : null;
    if (kind == CaptureDraftItemKind.text && (text == null || text.isEmpty)) {
      return null;
    }
    if (kind == CaptureDraftItemKind.file && filePath == null) return null;
    final DateTime createdAt =
        DateTime.tryParse(json['createdAt'] as String? ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0);
    return CaptureDraftItem(
      id: id,
      kind: kind,
      createdAt: createdAt,
      text: text,
      filePath: filePath,
      fileName: json['fileName'] is String ? json['fileName'] as String : null,
      type: kind == CaptureDraftItemKind.file
          ? CaptureType.fromName(json['type'] as String?)
          : null,
      mimeType: json['mimeType'] is String ? json['mimeType'] as String : null,
    );
  }
}

/// Material gathered for a capture that has not been saved yet.
///
/// [pendingText] is the text field as the user left it, so an unsent line
/// survives a restart too. [audioId] is the id of the recording the draft was
/// gathered alongside: after a crash `recoverOrphans` re-adopts that audio
/// under the same id, which is how SAVE finds it again.
class CaptureDraft {
  const CaptureDraft({
    this.items = const <CaptureDraftItem>[],
    this.pendingText = '',
    this.audioId,
  });

  static const CaptureDraft empty = CaptureDraft();

  final List<CaptureDraftItem> items;
  final String pendingText;
  final String? audioId;

  bool get isEmpty => items.isEmpty && pendingText.trim().isEmpty;

  CaptureDraft copyWith({
    List<CaptureDraftItem>? items,
    String? pendingText,
    String? audioId,
    bool clearAudioId = false,
  }) => CaptureDraft(
    items: items ?? this.items,
    pendingText: pendingText ?? this.pendingText,
    audioId: clearAudioId ? null : (audioId ?? this.audioId),
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': 1,
    'items': <Map<String, dynamic>>[
      for (final CaptureDraftItem item in items) item.toJson(),
    ],
    'pendingText': pendingText,
    if (audioId != null) 'audioId': audioId,
  };

  factory CaptureDraft.fromJson(Map<String, dynamic> json) {
    final List<CaptureDraftItem> items = <CaptureDraftItem>[];
    final Object? raw = json['items'];
    if (raw is List) {
      for (final Object? entry in raw) {
        if (entry is! Map<String, dynamic>) continue;
        try {
          final CaptureDraftItem? item = CaptureDraftItem.tryFromJson(entry);
          if (item != null) items.add(item);
        } catch (_) {
          // One unreadable item must not cost the rest of the draft.
        }
      }
    }
    return CaptureDraft(
      items: items,
      pendingText: json['pendingText'] is String
          ? json['pendingText'] as String
          : '',
      audioId: json['audioId'] is String ? json['audioId'] as String : null,
    );
  }
}

/// True when [value], trimmed, is a single http(s) URL and nothing else. Only
/// used to label an item; the URL is stored and sent verbatim either way.
bool looksLikeUrl(String? value) {
  if (value == null) return false;
  final String trimmed = value.trim();
  if (trimmed.contains(RegExp(r'\s'))) return false;
  final Uri? uri = Uri.tryParse(trimmed);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}
