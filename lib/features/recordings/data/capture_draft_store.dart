import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/security/owner_only_file.dart';
import '../domain/capture_draft.dart';

/// Keeps the unsaved capture draft on disk: `draft.json` plus `files/`, which
/// holds the draft's own copies of attached files.
///
/// The directory must not be the recordings directory. `findOrphans`, the
/// backup archive and sync all walk that one, and a draft file is not a
/// capture until SAVE copies it in as a segment.
class FileCaptureDraftStore {
  FileCaptureDraftStore(this._directoryProvider);

  final Future<Directory> Function() _directoryProvider;

  bool _restricted = false;

  /// Restricted to the owner once per store, like the recordings directory
  /// (#301): it holds the same kind of data — dictated context and copies of
  /// photos.
  Future<Directory> _directory() async {
    final Directory directory = await _directoryProvider();
    if (!await directory.exists()) await directory.create(recursive: true);
    if (!_restricted) {
      _restricted = true;
      await restrictDirectoryToOwner(directory.path);
    }
    return directory;
  }

  Future<File> _indexFile() async =>
      File(p.join((await _directory()).path, 'draft.json'));

  /// Never throws. No file is an empty draft; a file that cannot be read is
  /// set aside under a new name, never deleted, and answers an empty draft.
  /// A file item whose copy is gone is dropped, since there is nothing left
  /// to attach.
  Future<CaptureDraft> load() async {
    final File file;
    try {
      file = await _indexFile();
      if (!await file.exists()) return CaptureDraft.empty;
    } catch (_) {
      return CaptureDraft.empty;
    }
    try {
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('draft.json is not an object');
      }
      final CaptureDraft draft = CaptureDraft.fromJson(decoded);
      final List<CaptureDraftItem> present = <CaptureDraftItem>[
        for (final CaptureDraftItem item in draft.items)
          if (item.kind == CaptureDraftItemKind.text ||
              File(item.filePath!).existsSync())
            item,
      ];
      return draft.copyWith(items: present);
    } catch (_) {
      try {
        await file.rename(
          '${file.path}.unreadable-${DateTime.now().millisecondsSinceEpoch}',
        );
      } catch (_) {}
      return CaptureDraft.empty;
    }
  }

  /// Atomic: written to `.tmp`, then renamed over the old file.
  Future<void> save(CaptureDraft draft) async {
    final File file = await _indexFile();
    final File tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(draft.toJson()), flush: true);
    await tmp.rename(file.path);
  }

  /// Copy [source] into the draft directory as `<itemId><ext>` and verify the
  /// copy is non-empty. Throws [FileSystemException] when it is not.
  Future<File> importFile(String itemId, File source) async {
    if (!await source.exists() || await source.length() == 0) {
      throw FileSystemException(
        'Picked file is missing or empty.',
        source.path,
      );
    }
    final Directory files = Directory(
      p.join((await _directory()).path, 'files'),
    );
    if (!await files.exists()) await files.create(recursive: true);
    final String extension = p.extension(source.path).toLowerCase();
    final File destination = File(p.join(files.path, '$itemId$extension'));
    await source.copy(destination.path);
    final int length = await destination.exists()
        ? await destination.length()
        : 0;
    if (length == 0) {
      throw FileSystemException(
        'Attached file was not copied correctly.',
        destination.path,
      );
    }
    return destination;
  }

  /// Best effort: a copy that cannot be removed costs disk space, not data.
  Future<void> deleteFile(String path) async {
    try {
      final File file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}
