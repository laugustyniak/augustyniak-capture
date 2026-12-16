import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../../core/database/app_database.dart';
import '../../../core/security/owner_only_file.dart';
import '../domain/capture_category.dart';
import '../domain/capture_segment.dart';
import '../domain/capture_type.dart';
import '../domain/capture_type.dart' as policy;
import '../domain/recording.dart';

class IndexUnreadableException implements Exception {
  const IndexUnreadableException(this.path, this.cause, {this.backupPath});

  final String path;
  final Object cause;
  final String? backupPath;

  @override
  String toString() =>
      'Recordings index at $path is unreadable: $cause'
      '${backupPath == null ? '' : ' (kept a copy at $backupPath)'}';
}

/// Same seam shape as `ProjectsDirectoryProvider`, and for the same reason:
/// the default reaches `path_provider`, which needs a platform binding, so a
/// pure-Dart suite has no way to exercise the real load/save path against a
/// temp directory without it. The subclassing fakes in `test/support` stand in
/// for the *whole* repository; this lets a caller keep the real behaviour and
/// only move where it happens.
typedef RecordingsDirectoryProvider = Future<Directory> Function();

/// The one primitive [RecordingsRepository.trashArtifacts] cannot exercise on
/// a single filesystem: `rename` only refuses across mount points (`EXDEV`),
/// so a test hands in one that refuses, and the copy-then-delete fallback and
/// its rollback become reachable.
typedef RenameFile = Future<void> Function(File source, String target);
typedef ReplaceIndex = Future<void> Function(File temporary, String target);

class RecordingsRepository {
  RecordingsRepository({
    RecordingsDirectoryProvider? directoryProvider,
    RenameFile? renameFile,
    ReplaceIndex? replaceIndex,
  }) : _directoryProvider = directoryProvider ?? _defaultDirectory,
       _renameFile = renameFile ?? _rename,
       _replaceIndex = replaceIndex ?? _replace;

  final RecordingsDirectoryProvider _directoryProvider;
  final RenameFile _renameFile;
  final ReplaceIndex _replaceIndex;

  static Future<void> _rename(File source, String target) =>
      source.rename(target);

  static Future<void> _replace(File temporary, String target) async {
    await temporary.rename(target);
  }

  static Future<Directory> _defaultDirectory() async {
    final Directory appDirectory = await getApplicationDocumentsDirectory();
    return Directory(p.join(appDirectory.path, 'recordings'));
  }

  static String extensionFor(CaptureType type, {String? sourceMimeType}) =>
      policy.extensionFor(type, mimeType: sourceMimeType);

  int? _knownCount;

  void expectRowCount(int count) => _knownCount = count;

  List<String?> _artifactPaths(Recording recording) => <String?>[
    for (final CaptureSegment segment in recording.segments) segment.filePath,
    recording.thumbPath,
    p.join(p.dirname(recording.filePath), '${recording.id}.thumb.jpg'),
  ];

  Future<void> deleteArtifacts(Recording recording) async {
    for (final String? path in _artifactPaths(recording)) {
      if (path == null || path.isEmpty) continue;
      final File file = File(path);
      if (await file.exists()) await file.delete();
    }
  }

  /// How long a trashed file is kept before [pruneTrash] removes it (#304).
  static const Duration trashRetention = Duration(days: 30);

  /// Exactly 13 digits (epoch milliseconds): a hand-copied UUID-named file in
  /// `.trash` starts with hex digits and must not parse as an ancient stamp.
  static final RegExp _trashName = RegExp(r'^(held-)?(\d{13})-.+$');

  /// `<recordings>/.trash/`, created on first use.
  ///
  /// A *subdirectory*, deliberately: [findOrphans] lists the recordings
  /// directory without recursing, so a file moved in here is never re-adopted
  /// into the queue. A flat file in the recordings directory would be.
  Future<Directory> trashDirectory() async {
    final Directory directory = Directory(
      p.join((await recordingsDirectory()).path, '.trash'),
    );
    if (!await directory.exists()) {
      await directory.create(recursive: true);
      await restrictDirectoryToOwner(directory.path);
    }
    return directory;
  }

  /// Move every artifact [deleteArtifacts] would remove into [trashDirectory],
  /// renaming it to `<ms>-<name>` — or `held-<ms>-<name>` when [held], which
  /// [pruneTrash] never touches until [releaseHeldTrash] confirms it. A source
  /// that is already gone is skipped, as in [deleteArtifacts]. Returns how many
  /// files moved.
  ///
  /// All or nothing: every move goes through [_moveFile], which falls back to
  /// copy-then-delete when `rename` refuses (a source on another filesystem
  /// raises `EXDEV`), and if an artifact still cannot move, those already moved
  /// are put back through the same primitive and the error is rethrown. The
  /// row is kept on a throw, so it must never point at files that are already
  /// in `.trash`; and a tombstone that cannot be applied would otherwise be
  /// retried by every sync run for ever.
  ///
  /// Two captures trashed in the same millisecond with the same basename would
  /// collide; the name is a file id, so that needs the same file twice in one
  /// millisecond, and is accepted.
  Future<int> trashArtifacts(
    Recording recording, {
    required bool held,
    DateTime? now,
  }) async {
    final int stamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final String prefix = held ? 'held-$stamp-' : '$stamp-';
    final List<(String, String)> moved = <(String, String)>[];
    Directory? trash;
    try {
      for (final String? path in _artifactPaths(recording)) {
        if (path == null || path.isEmpty) continue;
        final File file = File(path);
        if (!await file.exists()) continue;
        trash ??= await trashDirectory();
        final String target = p.join(trash.path, '$prefix${p.basename(path)}');
        await _moveFile(path, target);
        moved.add((path, target));
      }
    } catch (_) {
      for (final (String from, String to) in moved.reversed) {
        try {
          await _moveFile(to, from);
        } catch (_) {
          // Best effort: a file that will not go back is still in `.trash`.
        }
      }
      rethrow;
    }
    return moved.length;
  }

  /// `rename`, or copy-then-delete when the two paths are on different
  /// filesystems. The bytes end up in exactly one place whichever way it
  /// ends: a copy that fails, or whose source then refuses to delete, is
  /// removed from [to] before the error leaves, so neither a torn file nor a
  /// second copy survives for the next attempt to stack another one on.
  Future<void> _moveFile(String from, String to) async {
    final File source = File(from);
    try {
      await _renameFile(source, to);
      return;
    } on FileSystemException {
      // Fall through to the copy.
    }
    try {
      await source.copy(to);
      await source.delete();
    } catch (_) {
      final File target = File(to);
      if (await target.exists()) await target.delete();
      rethrow;
    }
  }

  Future<List<File>> _trashFiles() async {
    final Directory trash = Directory(
      p.join((await recordingsDirectory()).path, '.trash'),
    );
    if (!await trash.exists()) return <File>[];
    return <File>[
      await for (final FileSystemEntity e in trash.list())
        if (e is File) e,
    ];
  }

  /// Delete trash entries older than [trashRetention]. Held entries and names
  /// that do not parse are left alone. Returns how many were removed.
  Future<int> pruneTrash({DateTime? now}) async {
    final int cutoff = (now ?? DateTime.now())
        .subtract(trashRetention)
        .millisecondsSinceEpoch;
    int removed = 0;
    for (final File file in await _trashFiles()) {
      final RegExpMatch? match = _trashName.firstMatch(p.basename(file.path));
      if (match == null || match.group(1) != null) continue;
      final int? stamp = int.tryParse(match.group(2)!);
      if (stamp == null || stamp >= cutoff) continue;
      await file.delete();
      removed++;
    }
    return removed;
  }

  /// How many `held-*` entries wait for the user's confirmation.
  Future<int> heldTrashCount() async => (await _trashFiles())
      .where((File f) => p.basename(f.path).startsWith('held-'))
      .length;

  /// Confirm held deletes: `held-<ms>-<name>` becomes `<now>-<name>`, so the
  /// retention clock starts at confirmation. Returns how many were released.
  Future<int> releaseHeldTrash({DateTime? now}) async {
    final int stamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
    int released = 0;
    for (final File file in await _trashFiles()) {
      final RegExpMatch? match = _trashName.firstMatch(p.basename(file.path));
      if (match == null || match.group(1) == null) continue;
      final String base = p.basename(file.path).substring(
        'held-${match.group(2)}-'.length,
      );
      await file.rename(p.join(p.dirname(file.path), '$stamp-$base'));
      released++;
    }
    return released;
  }

  bool _directoryRestricted = false;

  /// The directory, created on first use and restricted to the owner once per
  /// repository. The index, every source file, the posters and the `.jsonl`
  /// logs live in it, and every one of them was readable by every account on
  /// a shared desktop while only the tokens were locked down (#301).
  Future<Directory> recordingsDirectory() async {
    final Directory directory = await _directoryProvider();
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    if (!_directoryRestricted) {
      _directoryRestricted = true;
      await restrictDirectoryToOwner(directory.path);
    }
    return directory;
  }

  /// `<id>.<ext>` for the first segment, `<id>-<n>.<ext>` for every later one.
  ///
  /// Segment 0 keeps the plain name deliberately: it is what every row already
  /// on disk points at, and what `findOrphans` recovers a capture by.
  Future<File> createSegmentFile(String id, int index, String extension) {
    return createSourceFile(index == 0 ? id : '$id-$index', extension);
  }

  Future<File> createSourceFile(String id, String extension) async {
    final Directory directory = await recordingsDirectory();
    return File(p.join(directory.path, '$id.$extension'));
  }

  Future<File> createAudioFile(String id) => createSourceFile(id, 'm4a');

  Future<List<Recording>> loadAll() async {
    if (!await _isDatabaseStale()) {
      final List<Recording>? fromDatabase = await _loadFromDatabase();
      if (fromDatabase != null) return fromDatabase;
    }

    final File index = await _indexFile();
    if (await index.exists()) {
      final String raw;
      final dynamic decoded;
      try {
        raw = await index.readAsString();
        if (raw.trim().isEmpty) {
          _knownCount = 0;
          return <Recording>[];
        }
        decoded = jsonDecode(raw);
      } catch (exception) {
        throw IndexUnreadableException(
          index.path,
          exception,
          backupPath: await _preserve(index, 'corrupt'),
        );
      }

      if (decoded is! List<dynamic>) {
        throw IndexUnreadableException(
          index.path,
          'expected a JSON list, got ${decoded.runtimeType}',
          backupPath: await _preserve(index, 'corrupt'),
        );
      }

      final List<Recording> recordings = <Recording>[];
      bool droppedARow = false;
      for (final dynamic item in decoded) {
        try {
          recordings.add(Recording.fromJson(item as Map<String, dynamic>));
        } catch (_) {
          droppedARow = true;
        }
      }
      if (droppedARow) {
        await _preserve(index, 'partial');
      }

      recordings.sort(
        (Recording a, Recording b) => b.createdAt.compareTo(a.createdAt),
      );
      _knownCount = recordings.length;
      return recordings;
    }

    return <Recording>[];
  }

  /// The `recordings` table's answer, or null when it has none to give — no
  /// rows yet, or a read that threw. Both mean the same thing to [loadAll]:
  /// ask the JSON index instead.
  Future<List<Recording>?> _loadFromDatabase() async {
    try {
      final AppDatabase db = await AppDatabase.getInstance();
      await db.migrateFromLegacyJsonIfNeeded();

      final ResultSet results = db.rawDb.select('''
        SELECT id, file_path, duration_ms, type, status, category, title, summary,
               tags_json, created_at, is_processed_by_user, project_id, failure_reason, json_payload
        FROM recordings
        ORDER BY created_at DESC;
      ''');

      if (results.isNotEmpty) {
        final List<Recording> recordings = <Recording>[];
        final Set<String> degraded = <String>{};
        for (final Row row in results) {
          final String? jsonPayload = row['json_payload'] as String?;
          if (jsonPayload != null && jsonPayload.isNotEmpty) {
            try {
              recordings.add(
                Recording.fromJson(
                  jsonDecode(jsonPayload) as Map<String, dynamic>,
                ),
              );
              continue;
            } catch (_) {}
          }
          degraded.add(row['id'] as String);
          final dynamic rawTags = jsonDecode(
            row['tags_json'] as String? ?? '[]',
          );
          final List<String> tags = rawTags is List<dynamic>
              ? rawTags.map((dynamic e) => e.toString()).toList()
              : <String>[];

          final String rawStatus = (row['status'] as String? ?? 'completed');
          RecordingStatus status = RecordingStatus.completed;
          for (final RecordingStatus s in RecordingStatus.values) {
            if (s.name == rawStatus) {
              status = s;
              break;
            }
          }

          recordings.add(
            Recording(
              id: row['id'] as String,
              filePath: row['file_path'] as String,
              durationMs: row['duration_ms'] as int,
              type: CaptureType.fromName(row['type'] as String?),
              status: status,
              category: row['category'] != null
                  ? CaptureCategory.fromName(row['category'] as String)
                  : null,
              title: row['title'] as String?,
              summary: row['summary'] as String?,
              tags: tags,
              createdAt: DateTime.fromMillisecondsSinceEpoch(
                row['created_at'] as int,
              ),
              isProcessedByUser: (row['is_processed_by_user'] as int) == 1,
              projectId: row['project_id'] as String?,
              error: row['failure_reason'] as String?,
            ),
          );
        }
        // The columns are a subset chosen for querying and for the sync
        // protocol — `transcript` is not among them — so a row rebuilt from
        // them is missing the capture's own text. Left as it is, the very next
        // save would write that emptied row over the JSON index, which is the
        // one place the text survives. Preferring the index row costs a file
        // read in a case that should never happen.
        if (degraded.isNotEmpty) {
          final Map<String, Recording> indexed = await _indexRowsById();
          for (int i = 0; i < recordings.length; i++) {
            final Recording? fromIndex = indexed[recordings[i].id];
            if (degraded.contains(recordings[i].id) && fromIndex != null) {
              recordings[i] = fromIndex;
            }
          }
        }

        _knownCount = recordings.length;
        return recordings;
      }
    } catch (_) {}
    return null;
  }

  /// The JSON index keyed by id, or empty when it cannot be read.
  ///
  /// Deliberately silent, unlike [loadAll]'s own read of the same file: this is
  /// a repair for rows the database answered badly, so a missing index leaves
  /// those rows degraded rather than taking the whole load down with it.
  Future<Map<String, Recording>> _indexRowsById() async {
    try {
      final File index = await _indexFile();
      if (!await index.exists()) return <String, Recording>{};
      final dynamic decoded = jsonDecode(await index.readAsString());
      if (decoded is! List<dynamic>) return <String, Recording>{};

      final Map<String, Recording> rows = <String, Recording>{};
      for (final dynamic item in decoded) {
        try {
          final Recording recording = Recording.fromJson(
            item as Map<String, dynamic>,
          );
          rows[recording.id] = recording;
        } catch (_) {}
      }
      return rows;
    } catch (_) {
      return <String, Recording>{};
    }
  }

  /// Serialized per recordings directory.
  ///
  /// `saveAll` stages the **whole** index in one `<dir>/recordings.json.tmp`
  /// before renaming it into place, so two writers overlapping tear that file
  /// and the rename then publishes the torn bytes *as* the index — precisely
  /// the failure the durability rules exist to prevent, and one the atomic
  /// rename cannot see because each half of the write is individually fine.
  ///
  /// Keyed by directory rather than held per instance: the `.tmp` path is a
  /// property of the directory, not of the object. The shell hands one
  /// repository to both the controller and the backup archive today, but a
  /// second instance built for the same directory still has to queue behind the
  /// first. `RecordingsController._saveInFlight` remains as the controller's
  /// own ordering guarantee; this is the floor underneath every caller.
  static final Map<String, Future<void>> _directoryWrites =
      <String, Future<void>>{};

  static Future<T> _serialized<T>(
    String key,
    Future<T> Function() action,
  ) async {
    while (_directoryWrites[key] != null) {
      await _directoryWrites[key];
    }
    final Completer<void> gate = Completer<void>();
    _directoryWrites[key] = gate.future;
    try {
      return await action();
    } finally {
      _directoryWrites.remove(key);
      gate.complete();
    }
  }

  Future<void> saveAll(List<Recording> recordings) async {
    final Directory directory = await recordingsDirectory();
    return _serialized(directory.path, () => _writeAll(recordings));
  }

  /// Read, merge and write back without letting go of the write gate.
  ///
  /// The backup import is the caller this exists for: it has to merge into the
  /// index it is about to write over. Loading first and saving later leaves a
  /// window in which the pipeline indexes a new capture, and the merged list —
  /// built from the older snapshot — silently drops it. The source file would
  /// survive as an orphan `recoverOrphans()` re-adopts; its transcript, which
  /// only ever lived in the index, would not.
  ///
  /// [merge] receives the freshly loaded index and returns the list to write.
  /// A throw from it leaves the index untouched, and an unreadable index throws
  /// out of here before [merge] is ever called.
  Future<void> updateAll(
    Future<List<Recording>> Function(List<Recording> current) merge,
  ) async {
    final Directory directory = await recordingsDirectory();
    return _serialized(directory.path, () async {
      final List<Recording> current = await loadAll();
      await _writeAll(await merge(current));
    });
  }

  Future<void> _writeAll(List<Recording> recordings) async {
    final File index = await _indexFile();
    final int? previous = _knownCount;
    if (previous != null &&
        recordings.length < previous &&
        await index.exists()) {
      await _preserve(index, 'shrank');
    }

    final String payload = const JsonEncoder.withIndent(
      '  ',
    ).convert(recordings.map((Recording item) => item.toJson()).toList());

    final File temporary = File('${index.path}.tmp');
    // Distrust SQLite before publishing JSON. If the process dies between the
    // two durable stores, the next load reads the new JSON rather than the old
    // database. Failure to create this marker refuses the save: without it a
    // crash could silently roll the library back on the next launch.
    await _markDatabaseStale(true, required: true);
    await temporary.writeAsString(payload, flush: true);
    await _replaceIndex(temporary, index.path);
    _knownCount = recordings.length;

    bool databaseWritten = false;
    try {
      final AppDatabase db = await AppDatabase.getInstance();
      db.rawDb.execute('BEGIN TRANSACTION;');
      try {
        db.rawDb.execute('DELETE FROM recordings;');
        final PreparedStatement stmt = db.rawDb.prepare('''
          INSERT INTO recordings
          (id, file_path, duration_ms, type, status, category, title, summary, tags_json, created_at, is_processed_by_user, project_id, failure_reason, json_payload)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        ''');
        for (final Recording r in recordings) {
          stmt.execute(<Object?>[
            r.id,
            r.filePath,
            r.durationMs,
            r.type.name,
            r.status.name,
            r.category?.name,
            r.title,
            r.summary,
            jsonEncode(r.tags),
            r.createdAt.millisecondsSinceEpoch,
            r.isProcessedByUser ? 1 : 0,
            r.projectId,
            r.error,
            jsonEncode(r.toJson()),
          ]);
        }
        stmt.close();
        db.rawDb.execute('COMMIT;');
        databaseWritten = true;
      } catch (_) {
        db.rawDb.execute('ROLLBACK;');
      }
    } catch (_) {}
    await _markDatabaseStale(!databaseWritten);
  }

  Future<List<Recording>> findOrphans(List<Recording> indexed) async {
    final Directory directory = await recordingsDirectory();
    // Matched by file name, not by id. `basenameWithoutExtension` of an
    // appended fragment is `<id>-1`, which no row is ever keyed on, so an
    // id-based comparison re-adopts every fragment as a separate capture on
    // the next launch — silently, and one launch after the append.
    final Set<String> claimed = <String>{
      for (final Recording item in indexed)
        for (final CaptureSegment segment in item.segments)
          p.basename(segment.filePath),
    };

    final List<Recording> orphans = <Recording>[];
    await for (final FileSystemEntity entity in directory.list()) {
      if (entity is! File) continue;
      final String name = p.basename(entity.path);
      if (name.endsWith('.thumb.jpg')) continue;
      if (claimed.contains(name)) continue;

      final CaptureType? type = typeForExtension(p.extension(name)) ??
          (RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
                  .hasMatch(p.basenameWithoutExtension(name))
              ? CaptureType.file
              : null);
      if (type == null) continue;

      final FileStat stat = await entity.stat();
      if (stat.size == 0) continue;
      // A live take's WAV opens with its 44-byte header: one that never got a
      // chunk is as empty as a zero-length file.
      if (type == CaptureType.audioUpload &&
          name.toLowerCase().endsWith('.wav') &&
          stat.size <= 44) {
        continue;
      }

      orphans.add(
        Recording(
          id: p.basenameWithoutExtension(name),
          filePath: entity.path,
          createdAt: stat.modified,
          durationMs: 0,
          sizeBytes: stat.size,
          status: RecordingStatus.saved,
          type: type,
        ),
      );
    }

    orphans.sort(
      (Recording a, Recording b) => b.createdAt.compareTo(a.createdAt),
    );
    return orphans;
  }

  Future<String?> _preserve(File file, String reason) async {
    try {
      final String stamp = DateTime.now().toIso8601String().replaceAll(
        RegExp(r'[:.]'),
        '-',
      );
      final String destination = p.join(
        p.dirname(file.path),
        '${p.basenameWithoutExtension(file.path)}.$reason-$stamp.json',
      );
      await file.copy(destination);
      return destination;
    } catch (_) {
      return null;
    }
  }

  Future<File> _indexFile() async {
    final Directory directory = await recordingsDirectory();
    return File(p.join(directory.path, 'recordings.json'));
  }

  /// Marks the `recordings` table as no longer speaking for the index.
  ///
  /// It lives beside the JSON index rather than inside the database for the
  /// obvious reason: the database is the half that just proved it cannot be
  /// written. Its extension is unknown to [typeForExtension], so the orphan
  /// scan steps over it exactly as it steps over the backups.
  ///
  /// Clearing it is the job of the next save that commits, which rewrites the
  /// whole table — so a database that recovers is trusted again without anyone
  /// having to intervene.
  Future<void> _markDatabaseStale(bool stale, {bool required = false}) async {
    try {
      final File marker = await _staleMarkerFile();
      if (stale) {
        if (!await marker.exists()) {
          await marker.writeAsString('', flush: true);
        }
      } else if (await marker.exists()) {
        await marker.delete();
      }
    } catch (_) {
      if (required) rethrow;
    }
  }

  Future<bool> _isDatabaseStale() async {
    try {
      return await (await _staleMarkerFile()).exists();
    } catch (_) {
      return false;
    }
  }

  Future<File> _staleMarkerFile() async {
    final Directory directory = await recordingsDirectory();
    return File(p.join(directory.path, 'recordings.db-stale'));
  }
}
