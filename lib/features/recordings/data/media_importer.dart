import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/capture_segment.dart';
import '../domain/capture_type.dart';
import '../domain/recording.dart';
import 'recordings_repository.dart';

/// Copies an externally-picked file into the app's recordings directory as an
/// item's source artifact.
///
/// This is the verify-then-persist half of `stopRecording`, extracted so it is
/// pure-Dart testable (no plugins): copy the picked file to `<id>.<ext>`,
/// verify it landed with length > 0, and return the item with status `saved`.
/// The caller indexes only after this returns, so a copy failure never produces
/// a dangling index entry — and, like every other capture path, a later
/// processing failure never deletes the source.
class MediaImporter {
  const MediaImporter(this._repository);

  final RecordingsRepository _repository;

  Future<Recording> importFile({
    required String id,
    required CaptureType type,
    required File source,
    required DateTime createdAt,
    String? mimeType,
  }) async {
    if (!await source.exists() || await source.length() == 0) {
      throw FileSystemException(
        'Picked file is missing or empty.',
        source.path,
      );
    }

    final String extension = _extension(type, source.path, mimeType);
    final File destination = await _repository.createSourceFile(id, extension);
    final int sizeBytes = await _copyVerified(
      source,
      destination,
      'Imported file was not persisted correctly.',
    );

    return Recording(
      id: id,
      filePath: destination.path,
      createdAt: createdAt,
      durationMs: 0,
      sizeBytes: sizeBytes,
      status: RecordingStatus.saved,
      type: type,
      sourceMimeType: mimeType,
      title: type == CaptureType.file ? p.basename(source.path) : null,
    );
  }

  /// Copy a picked file in as a further segment of an existing capture.
  ///
  /// Same verify-then-return contract as [importFile]: the caller only touches
  /// the parent row after this returns, so a copy that fails costs nothing that
  /// already existed.
  Future<CaptureSegment> importSegment({
    required String parentId,
    required int index,
    required CaptureType type,
    required File source,
    required DateTime createdAt,
    String? mimeType,
  }) async {
    if (!await source.exists() || await source.length() == 0) {
      throw FileSystemException(
        'Picked file is missing or empty.',
        source.path,
      );
    }

    final String extension = _extension(type, source.path, mimeType);
    final File destination = await _repository.createSegmentFile(
      parentId,
      index,
      extension,
    );
    final int sizeBytes = await _copyVerified(
      source,
      destination,
      'Imported fragment was not persisted correctly.',
    );

    return CaptureSegment(
      index: index,
      filePath: destination.path,
      type: type,
      sourceMimeType: mimeType,
      createdAt: createdAt,
      sizeBytes: sizeBytes,
    );
  }

  static String _extension(CaptureType type, String path, String? mimeType) {
    if (type == CaptureType.file) {
      final String extension = p
          .extension(path)
          .replaceFirst('.', '')
          .toLowerCase();
      if (RegExp(r'^[a-z0-9]{1,16}$').hasMatch(extension)) return extension;
    }
    return RecordingsRepository.extensionFor(type, sourceMimeType: mimeType);
  }

  static Future<int> _copyVerified(
    File source,
    File destination,
    String failureMessage,
  ) async {
    try {
      await source.copy(destination.path);
      // The same `length()` that proves the copy landed is the size the card
      // reports, so the number on screen is measured, never estimated.
      final int sizeBytes = await destination.exists()
          ? await destination.length()
          : 0;
      if (sizeBytes == 0) {
        throw FileSystemException(failureMessage, destination.path);
      }
      return sizeBytes;
    } catch (_) {
      // A torn destination has no row yet and would be recovered as a capture
      // on restart. Remove only our copy; the selected source is immutable.
      try {
        if (await destination.exists()) await destination.delete();
      } catch (_) {}
      rethrow;
    }
  }
}
