import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../data/capture_draft_store.dart';
import '../data/media_picker.dart';
import '../domain/capture_draft.dart';
import '../domain/capture_type.dart';

/// The material a user gathers for a capture before SAVE: notes, links and
/// files. Every change is written to disk, so closing or killing the app and
/// opening it again brings the draft back.
///
/// Holds no capture logic. `RecordingsController` reads [draft] at SAVE and
/// calls [removeItems] for whatever it turned into segments.
class CaptureDraftController extends ChangeNotifier {
  CaptureDraftController(
    this._store, {
    Duration textDebounce = const Duration(milliseconds: 400),
  }) : _textDebounce = textDebounce;

  final FileCaptureDraftStore _store;
  final Duration _textDebounce;

  CaptureDraft _draft = CaptureDraft.empty;
  CaptureDraft get draft => _draft;
  List<CaptureDraftItem> get items => _draft.items;

  bool _loaded = false;
  bool get isLoaded => _loaded;

  Timer? _textTimer;
  Future<void> _writes = Future<void>.value();
  bool _disposed = false;

  Future<void> load() async {
    _draft = await _store.load();
    _loaded = true;
    _notify();
  }

  /// The text field as typed. Written after a short pause rather than per
  /// keystroke; [flush] forces it out (app paused, SAVE).
  void setPendingText(String value) {
    if (value == _draft.pendingText) return;
    _draft = _draft.copyWith(pendingText: value);
    _textTimer?.cancel();
    _textTimer = Timer(_textDebounce, () => unawaited(_persist()));
  }

  /// Writes anything still waiting on the debounce, and waits for every write
  /// queued so far.
  Future<void> flush() {
    if (_textTimer?.isActive ?? false) {
      _textTimer!.cancel();
      return _persist();
    }
    return _writes;
  }

  /// Turns the text field into an item. A no-op for blank text.
  Future<void> commitPendingText() async {
    final String text = _draft.pendingText.trim();
    _textTimer?.cancel();
    if (text.isEmpty) {
      if (_draft.pendingText.isNotEmpty) {
        _draft = _draft.copyWith(pendingText: '');
        _notify();
        await _persist();
      }
      return;
    }
    _draft = _draft.copyWith(
      pendingText: '',
      items: <CaptureDraftItem>[..._draft.items, _textItem(text)],
    );
    _notify();
    await _persist();
  }

  Future<void> addText(String text) async {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _draft = _draft.copyWith(
      items: <CaptureDraftItem>[..._draft.items, _textItem(trimmed)],
    );
    _notify();
    await _persist();
  }

  /// Blank text removes the item, the way clearing a chip would.
  Future<void> updateText(String id, String text) async {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return removeItem(id);
    _draft = _draft.copyWith(
      items: <CaptureDraftItem>[
        for (final CaptureDraftItem item in _draft.items)
          if (item.id == id && item.kind == CaptureDraftItemKind.text)
            item.copyWith(text: trimmed)
          else
            item,
      ],
    );
    _notify();
    await _persist();
  }

  /// Copies each picked file into the draft directory. Returns the error of
  /// the files that could not be copied, or null when every one was added.
  Future<String?> addFiles(List<PickedMedia> picked) async {
    final List<String> failures = <String>[];
    final List<CaptureDraftItem> added = <CaptureDraftItem>[];
    for (final PickedMedia media in picked) {
      final String id = const Uuid().v4();
      try {
        final File copy = await _store.importFile(id, media.file);
        added.add(
          CaptureDraftItem(
            id: id,
            kind: CaptureDraftItemKind.file,
            createdAt: DateTime.now(),
            filePath: copy.path,
            fileName: p.basename(media.file.path),
            // An extension nothing processes still attaches, as a file —
            // the same fallback the clipboard path uses.
            type:
                typeForExtension(p.extension(media.file.path)) ??
                CaptureType.file,
            mimeType: media.mimeType,
          ),
        );
      } catch (exception) {
        failures.add('${p.basename(media.file.path)}: $exception');
      }
    }
    if (added.isNotEmpty) {
      _draft = _draft.copyWith(
        items: <CaptureDraftItem>[..._draft.items, ...added],
      );
      _notify();
      await _persist();
    }
    return failures.isEmpty ? null : failures.join('\n');
  }

  Future<void> removeItem(String id) => removeItems(<String>{id});

  /// Drops [ids] and deletes their file copies. Called by SAVE only after the
  /// segments made from them are persisted.
  Future<void> removeItems(Set<String> ids) async {
    if (ids.isEmpty) return;
    final List<CaptureDraftItem> removed = <CaptureDraftItem>[
      for (final CaptureDraftItem item in _draft.items)
        if (ids.contains(item.id)) item,
    ];
    _draft = _draft.copyWith(
      items: <CaptureDraftItem>[
        for (final CaptureDraftItem item in _draft.items)
          if (!ids.contains(item.id)) item,
      ],
    );
    _notify();
    await _persist();
    for (final CaptureDraftItem item in removed) {
      if (item.filePath != null) await _store.deleteFile(item.filePath!);
    }
  }

  /// Everything, files included. The user's explicit DISCARD DRAFT.
  Future<void> clear() async {
    final Set<String> ids = <String>{
      for (final CaptureDraftItem item in _draft.items) item.id,
    };
    _textTimer?.cancel();
    _draft = _draft.copyWith(pendingText: '', clearAudioId: true);
    if (ids.isEmpty) {
      _notify();
      await _persist();
      return;
    }
    await removeItems(ids);
  }

  /// Remembers which recording the draft is being gathered alongside, so a
  /// crash mid-take can still be joined to the recovered audio.
  Future<void> bindAudio(String? id) async {
    if (_draft.audioId == id) return;
    _draft = id == null
        ? _draft.copyWith(clearAudioId: true)
        : _draft.copyWith(audioId: id);
    _notify();
    await _persist();
  }

  CaptureDraftItem _textItem(String text) => CaptureDraftItem(
    id: const Uuid().v4(),
    kind: CaptureDraftItemKind.text,
    createdAt: DateTime.now(),
    text: text,
  );

  /// Serialised, so two quick edits can never land on disk in reverse order.
  /// A failed write is swallowed: the in-memory draft stays right, and the
  /// next change writes it again.
  Future<void> _persist() {
    final CaptureDraft snapshot = _draft;
    _writes = _writes.then((_) async {
      try {
        await _store.save(snapshot);
      } catch (exception) {
        debugPrint('Capture draft not saved: $exception');
      }
    });
    return _writes;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_textTimer?.isActive ?? false) {
      _textTimer!.cancel();
      unawaited(_persist());
    }
    super.dispose();
  }
}
