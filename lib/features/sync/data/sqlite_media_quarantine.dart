import 'package:sqlite3/sqlite3.dart';

import '../domain/media_sync.dart';

/// [MediaQuarantine] over the device-local `media_quarantine` table that
/// `AppDatabase` creates. Never synced and not part of the backup archive.
class SqliteMediaQuarantine implements MediaQuarantine {
  SqliteMediaQuarantine(this._db);

  final Database _db;

  @override
  bool contains(
    String objectKey, {
    required String contentHash,
    required String keyFingerprint,
  }) => _db.select(
    'SELECT 1 FROM media_quarantine '
    'WHERE object_key = ? AND content_hash = ? AND key_fingerprint = ?',
    <Object>[objectKey, contentHash, keyFingerprint],
  ).isNotEmpty;

  @override
  void add(
    String objectKey, {
    required String contentHash,
    required String keyFingerprint,
  }) => _db.execute(
    'INSERT OR REPLACE INTO media_quarantine '
    '(object_key, content_hash, key_fingerprint, quarantined_at) '
    'VALUES (?, ?, ?, ?)',
    <Object>[
      objectKey,
      contentHash,
      keyFingerprint,
      DateTime.now().toUtc().toIso8601String(),
    ],
  );

  @override
  void remove(String objectKey) => _db.execute(
    'DELETE FROM media_quarantine WHERE object_key = ?',
    <Object>[objectKey],
  );

  @override
  int clear() {
    _db.execute('DELETE FROM media_quarantine');
    return _db.updatedRows;
  }
}
