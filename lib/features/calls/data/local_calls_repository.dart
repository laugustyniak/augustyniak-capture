import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../domain/call_chat.dart';
import '../domain/call_session.dart';
import '../domain/calls_repository.dart';

/// Read-only repository over `augustyniak-calls` storage:
/// - `transcripts.sqlite` (FTS5 index, opened `OpenMode.readOnly`)
/// - `~/Videos/calls/` (recorded & pending unindexed folders)
/// - `/mnt/hdd/data/raw/augustyniak-calls/live/` (saved live copilot sessions)
/// - `/mnt/readynas-data/calls/` (archived call folders)
/// - `transcripts.analyses.sqlite3` (read-only legacy prompt history)
class LocalCallsRepository implements CallsRepository {
  LocalCallsRepository({CallsLibraryConfig Function()? config})
    : _config = config ?? (() => const CallsLibraryConfig());

  final CallsLibraryConfig Function() _config;

  static const int _maxTextBytes = 2 << 20; // 2 MiB
  static const Set<String> _stagingDirs = <String>{'audio', 'transcripts'};
  static const Set<String> _audioExtensions = <String>{
    '.mp3',
    '.m4a',
    '.wav',
    '.ogg',
    '.opus',
    '.flac',
  };
  static const Set<String> _videoExtensions = <String>{
    '.mp4',
    '.mkv',
    '.webm',
    '.mov',
  };
  static const Set<String> _markdownExtensions = <String>{'.md', '.markdown'};
  static final RegExp _folderTime = RegExp(
    r'^(\d{4}-\d{2}-\d{2})[ _](\d{2})-(\d{2})-(\d{2})',
  );
  static const String _markStart = '\x02';
  static const String _markEnd = '\x03';

  /// Mirrors `augustyniak_calls.index.fold` so Latin small/capital L with
  /// stroke (U+0142 / U+0141) match FTS5 tokens.
  static String foldForSearch(String input) =>
      input.replaceAll('\u0142', 'l').replaceAll('\u0141', 'L');

  static String _quoteWords(String query) {
    final List<String> parts = <String>[];
    for (final String raw in query.trim().split(RegExp(r'\s+'))) {
      if (raw.isEmpty) continue;
      final bool prefix = raw.endsWith('*');
      final String token = raw.replaceAll(RegExp(r'\*+$'), '').replaceAll('"', '""');
      if (token.isEmpty) continue;
      parts.add('"$token"${prefix ? '*' : ''}');
    }
    return parts.join(' ');
  }

  @override
  Future<CallsLibrarySnapshot> listSessions({
    String query = '',
    DateTime? fromDate,
    DateTime? toDate,
    CallSessionSourceKind? kindFilter,
  }) async {
    final CallsLibraryConfig cfg = _config();
    final String cleanQuery = query.trim();
    final String? lowerDate = fromDate == null ? null : _isoDate(fromDate);
    final String? upperDate = toDate == null ? null : _isoDate(toDate);

    final Map<String, CallSessionSummary> byName =
        <String, CallSessionSummary>{};
    bool indexAvailable = false;
    String? indexWarning;

    final String dbPath = cfg.resolvedIndexDbPath;
    if (dbPath.isNotEmpty && File(dbPath).existsSync()) {
      try {
        final Database db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
        try {
          indexAvailable = true;
          if (cleanQuery.isNotEmpty) {
            _queryIndexFts(
              db,
              cleanQuery,
              lowerDate: lowerDate,
              upperDate: upperDate,
              byName: byName,
            );
          } else {
            _queryIndexAll(
              db,
              lowerDate: lowerDate,
              upperDate: upperDate,
              byName: byName,
            );
          }
        } finally {
          db.close();
        }
      } catch (error) {
        indexWarning = 'Could not read calls index: $error';
      }
    } else {
      indexWarning = 'Calls index not found at $dbPath.';
    }

    // Live copilot sessions live outside CALLS_DIR and may not be indexed.
    _scanLiveSessions(
      cfg.resolvedLiveDir,
      query: cleanQuery,
      lowerDate: lowerDate,
      upperDate: upperDate,
      byName: byName,
    );

    // Pending folders in CALLS_DIR (matches `web.py`'s `pending_calls`).
    _scanPendingFolders(
      cfg.resolvedCallsDir,
      query: cleanQuery,
      lowerDate: lowerDate,
      upperDate: upperDate,
      byName: byName,
    );

    List<CallSessionSummary> sessions = byName.values.toList();
    if (kindFilter != null) {
      sessions = sessions
          .where((CallSessionSummary s) => s.sourceKind == kindFilter)
          .toList();
    }

    sessions.sort((CallSessionSummary a, CallSessionSummary b) {
      final int dateCmp = (b.startedAtRaw ?? '').compareTo(a.startedAtRaw ?? '');
      if (dateCmp != 0) return dateCmp;
      return b.name.compareTo(a.name);
    });

    return CallsLibrarySnapshot(
      sessions: sessions,
      indexAvailable: indexAvailable,
      indexWarning: indexWarning,
    );
  }

  void _queryIndexAll(
    Database db, {
    String? lowerDate,
    String? upperDate,
    required Map<String, CallSessionSummary> byName,
  }) {
    final ResultSet rows = db.select(
      'SELECT name, title, started_at, duration_s, language, kind, path '
      'FROM sources ORDER BY started_at DESC, name DESC',
    );
    for (final Row row in rows) {
      final String name = (row['name'] as String?) ?? '';
      if (name.isEmpty) continue;
      final String? startedRaw = row['started_at'] as String?;
      if (!_dateInRange(startedRaw, lowerDate, upperDate)) continue;
      final String path = (row['path'] as String?) ?? '';
      final String kindRaw = (row['kind'] as String?) ?? 'call';
      final CallSessionSourceKind kind = _sourceKindFor(kindRaw, path);
      final Directory? folder = _findFolder(path, name);
      byName[name] = CallSessionSummary(
        name: name,
        title: row['title'] as String?,
        startedAt: _parseDate(startedRaw),
        startedAtRaw: startedRaw,
        durationSeconds: (row['duration_s'] as num?)?.toDouble(),
        language: row['language'] as String?,
        sourceKind: kind,
        folderPath: folder?.path ?? path,
        hasAudio: folder != null && _hasPlayableAudio(folder),
      );
    }
  }

  void _queryIndexFts(
    Database db,
    String query, {
    String? lowerDate,
    String? upperDate,
    required Map<String, CallSessionSummary> byName,
  }) {
    const String sql = '''
      SELECT src.name, src.title, src.started_at, src.duration_s, src.language,
             src.kind, src.path, seg.start_s,
             snippet(segments_fts, 0, ?, ?, '…', 24) AS snippet
      FROM segments_fts
      JOIN segments seg ON seg.id = segments_fts.rowid
      JOIN sources src ON src.id = seg.source_id
      WHERE segments_fts MATCH ?
      ORDER BY bm25(segments_fts), seg.id
      LIMIT 200
    ''';
    final String folded = foldForSearch(query);
    ResultSet rows;
    try {
      rows = db.select(sql, <Object?>[_markStart, _markEnd, folded]);
    } on SqliteException {
      final String quoted = _quoteWords(folded);
      if (quoted.isEmpty) return;
      try {
        rows = db.select(sql, <Object?>[_markStart, _markEnd, quoted]);
      } on SqliteException {
        return;
      }
    }

    for (final Row row in rows) {
      final String name = (row['name'] as String?) ?? '';
      if (name.isEmpty || byName.containsKey(name)) continue;
      final String? startedRaw = row['started_at'] as String?;
      if (!_dateInRange(startedRaw, lowerDate, upperDate)) continue;
      final String path = (row['path'] as String?) ?? '';
      final String kindRaw = (row['kind'] as String?) ?? 'call';
      final CallSessionSourceKind kind = _sourceKindFor(kindRaw, path);
      final Directory? folder = _findFolder(path, name);
      final String rawSnippet = (row['snippet'] as String?) ?? '';
      byName[name] = CallSessionSummary(
        name: name,
        title: row['title'] as String?,
        startedAt: _parseDate(startedRaw),
        startedAtRaw: startedRaw,
        durationSeconds: (row['duration_s'] as num?)?.toDouble(),
        language: row['language'] as String?,
        sourceKind: kind,
        folderPath: folder?.path ?? path,
        hasAudio: folder != null && _hasPlayableAudio(folder),
        snippet: rawSnippet.replaceAll(_markStart, '').replaceAll(_markEnd, ''),
        matchedTimestampSeconds: (row['start_s'] as num?)?.toDouble(),
      );
    }
  }

  void _scanLiveSessions(
    String liveDirPath, {
    required String query,
    String? lowerDate,
    String? upperDate,
    required Map<String, CallSessionSummary> byName,
  }) {
    if (liveDirPath.isEmpty) return;
    final Directory dir = Directory(liveDirPath);
    if (!dir.existsSync()) return;
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      return;
    }

    final String lowerQuery = foldForSearch(query.toLowerCase());
    for (final FileSystemEntity entity in entries) {
      if (entity is! Directory) continue;
      final String name = p.basename(entity.path);
      if (name.startsWith('.') || _isSymlink(entity.path)) continue;

      final Map<String, dynamic> sessionJson = _readJsonMap(
        File(p.join(entity.path, 'session.json')),
      );
      final Map<String, dynamic> transcriptJson = _readJsonMap(
        File(p.join(entity.path, 'transcript.json')),
      );
      final Map<String, dynamic> boardJson = _readJsonMap(
        File(p.join(entity.path, 'board.json')),
      );

      final bool looksLikeSession =
          sessionJson.isNotEmpty ||
          transcriptJson.isNotEmpty ||
          boardJson.isNotEmpty ||
          File(p.join(entity.path, 'me.wav')).existsSync() ||
          File(p.join(entity.path, 'them.wav')).existsSync();
      if (!looksLikeSession) continue;

      final String? startedRaw =
          (sessionJson['started_at'] as String?) ?? _startedAtFromName(name);
      if (!_dateInRange(startedRaw, lowerDate, upperDate)) continue;

      if (lowerQuery.isNotEmpty) {
        final String haystack = foldForSearch(
          '$name ${sessionJson['context'] ?? ''} ${transcriptJson['text'] ?? ''} ${boardJson['summary'] ?? ''}'
              .toLowerCase(),
        );
        if (!haystack.contains(lowerQuery)) continue;
      }

      // If the live session is already indexed, enrich it as liveSession.
      final CallSessionSummary? existing = byName[name];
      byName[name] = CallSessionSummary(
        name: name,
        title: existing?.title ??
            _nonEmpty(sessionJson['context'] as String?) ??
            _nonEmpty(sessionJson['name'] as String?),
        startedAt: _parseDate(startedRaw) ?? existing?.startedAt,
        startedAtRaw: startedRaw ?? existing?.startedAtRaw,
        durationSeconds:
            existing?.durationSeconds ??
            (transcriptJson['duration'] as num?)?.toDouble(),
        language:
            existing?.language ?? _nonEmpty(transcriptJson['language'] as String?) ??
            _nonEmpty(sessionJson['language'] as String?),
        sourceKind: CallSessionSourceKind.liveSession,
        folderPath: entity.path,
        hasAudio: _hasPlayableAudio(entity),
        snippet: existing?.snippet ?? _nonEmpty(boardJson['summary'] as String?),
        matchedTimestampSeconds: existing?.matchedTimestampSeconds,
      );
    }
  }

  void _scanPendingFolders(
    String callsDirPath, {
    required String query,
    String? lowerDate,
    String? upperDate,
    required Map<String, CallSessionSummary> byName,
  }) {
    if (callsDirPath.isEmpty) return;
    final Directory dir = Directory(callsDirPath);
    if (!dir.existsSync()) return;
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      return;
    }

    // Directories first so a folder wins over a loose recording with same stem.
    entries.sort((FileSystemEntity a, FileSystemEntity b) {
      final bool aDir = a is Directory;
      final bool bDir = b is Directory;
      if (aDir == bDir) return a.path.compareTo(b.path);
      return aDir ? -1 : 1;
    });

    final String lowerQuery = foldForSearch(query.toLowerCase());
    for (final FileSystemEntity entity in entries) {
      final String base = p.basename(entity.path);
      if (base.startsWith('.') || _stagingDirs.contains(base)) continue;
      if (_isSymlink(entity.path)) continue;

      final bool isFolder = entity is Directory;
      if (!isFolder && !(entity is File && _isMediaFile(base))) continue;

      final String name = isFolder ? base : p.basenameWithoutExtension(base);
      if (byName.containsKey(name)) continue;

      if (isFolder && !_folderHasCallArtifacts(entity)) continue;

      String? startedRaw = _startedAtFromName(name);
      if (startedRaw == null) {
        try {
          startedRaw = entity.statSync().modified.toIso8601String();
        } on FileSystemException {
          startedRaw = null;
        }
      }
      if (!_dateInRange(startedRaw, lowerDate, upperDate)) continue;

      if (lowerQuery.isNotEmpty &&
          !foldForSearch(name.toLowerCase()).contains(lowerQuery)) {
        continue;
      }

      byName[name] = CallSessionSummary(
        name: name,
        startedAt: _parseDate(startedRaw),
        startedAtRaw: startedRaw,
        sourceKind: CallSessionSourceKind.pendingFolder,
        folderPath: entity.path,
        hasAudio: isFolder
            ? _hasPlayableAudio(entity)
            : _audioExtensions.contains(p.extension(base).toLowerCase()),
      );
    }
  }

  @override
  Future<CallSessionDetail?> loadSession(String name) async {
    final CallsLibraryConfig cfg = _config();
    String? indexedPath;
    String? title;
    String? startedRaw;
    double? durationS;
    String? language;
    String? indexSummary;
    String kindRaw = 'call';
    final List<CallSegment> segments = <CallSegment>[];

    final String dbPath = cfg.resolvedIndexDbPath;
    if (dbPath.isNotEmpty && File(dbPath).existsSync()) {
      try {
        final Database db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
        try {
          db.execute('BEGIN');
          final ResultSet rows = db.select(
            'SELECT id, path, title, started_at, duration_s, language, kind, summary '
            'FROM sources WHERE name = ? LIMIT 1',
            <Object?>[name],
          );
          if (rows.isNotEmpty) {
            final Row src = rows.first;
            final int sourceId = src['id'] as int;
            indexedPath = src['path'] as String?;
            title = src['title'] as String?;
            startedRaw = src['started_at'] as String?;
            durationS = (src['duration_s'] as num?)?.toDouble();
            language = src['language'] as String?;
            kindRaw = (src['kind'] as String?) ?? 'call';
            indexSummary = src['summary'] as String?;

            final ResultSet segRows = db.select(
              'SELECT id, start_s, end_s, speaker, text FROM segments '
              'WHERE source_id = ? ORDER BY start_s, id',
              <Object?>[sourceId],
            );
            for (final Row seg in segRows) {
              segments.add(
                CallSegment(
                  id: seg['id'] as int,
                  startSeconds: (seg['start_s'] as num?)?.toDouble() ?? 0.0,
                  endSeconds: (seg['end_s'] as num?)?.toDouble(),
                  speaker: seg['speaker'] as String?,
                  text: (seg['text'] as String?) ?? '',
                ),
              );
            }
          }
        } finally {
          db.close();
        }
      } catch (_) {
        // Fall through to filesystem discovery.
      }
    }

    final Directory? folder = _findFolder(indexedPath, name);
    String? looseMediaPath;
    if (folder == null && indexedPath != null && File(indexedPath).existsSync()) {
      looseMediaPath = indexedPath;
    } else if (folder == null) {
      final Directory callsRoot = Directory(cfg.resolvedCallsDir);
      if (callsRoot.existsSync()) {
        try {
          for (final FileSystemEntity entity in callsRoot.listSync(
            followLinks: false,
          )) {
            if (entity is File &&
                !_isSymlink(entity.path) &&
                _isMediaFile(p.basename(entity.path)) &&
                p.basenameWithoutExtension(entity.path) == name) {
              looseMediaPath = entity.path;
              break;
            }
          }
        } on FileSystemException {
          // Ignore unreadable directory.
        }
      }
    }

    if (indexedPath == null && folder == null && looseMediaPath == null) {
      return null;
    }

    final bool isLive =
        folder != null &&
        (File(p.join(folder.path, 'board.json')).existsSync() ||
            File(p.join(folder.path, 'session.json')).existsSync() ||
            p.isWithin(cfg.resolvedLiveDir, folder.path));

    // Read transcript.json when SQLite had no segments (live or pending folder).
    String? plainTranscript;
    if (folder != null && segments.isEmpty) {
      final Map<String, dynamic> transcriptJson = _readJsonMap(
        File(p.join(folder.path, 'transcript.json')),
      );
      durationS ??= (transcriptJson['duration'] as num?)?.toDouble();
      language ??= _nonEmpty(transcriptJson['language'] as String?);
      final dynamic rawSegs = transcriptJson['segments'];
      if (rawSegs is List<dynamic>) {
        int id = 1;
        for (final dynamic item in rawSegs) {
          if (item is! Map) continue;
          final String text = (item['text'] as String?)?.trim() ?? '';
          if (text.isEmpty) continue;
          segments.add(
            CallSegment(
              id: id++,
              startSeconds: (item['start'] as num?)?.toDouble() ?? 0.0,
              endSeconds: (item['end'] as num?)?.toDouble(),
              speaker: _nonEmpty(item['speaker'] as String?),
              text: text,
            ),
          );
        }
      }
      if (segments.isEmpty) {
        plainTranscript = _readBoundedText(
          File(p.join(folder.path, 'transcript.txt')),
        );
        if ((plainTranscript ?? '').trim().isEmpty) {
          plainTranscript = _nonEmpty(transcriptJson['text'] as String?);
        }
      }
    }

    if (folder != null && startedRaw == null) {
      final Map<String, dynamic> sessionJson = _readJsonMap(
        File(p.join(folder.path, 'session.json')),
      );
      startedRaw =
          _nonEmpty(sessionJson['started_at'] as String?) ??
          _startedAtFromName(name);
      title ??=
          _nonEmpty(sessionJson['context'] as String?) ??
          _nonEmpty(sessionJson['name'] as String?);
      language ??= _nonEmpty(sessionJson['language'] as String?);
    }

    final List<CallAudioTrack> audioTracks = <CallAudioTrack>[];
    String? videoPath;
    if (folder != null) {
      audioTracks.addAll(_discoverAudioTracks(folder));
      if (audioTracks.isEmpty) {
        videoPath = _discoverVideoFile(folder);
      }
    } else if (looseMediaPath != null) {
      final String ext = p.extension(looseMediaPath).toLowerCase();
      if (_audioExtensions.contains(ext)) {
        audioTracks.add(CallAudioTrack(label: 'Audio', filePath: looseMediaPath));
      } else if (_videoExtensions.contains(ext)) {
        videoPath = looseMediaPath;
      }
    }

    final CallInsights insights = folder != null
        ? _loadInsights(folder, fallbackSummary: indexSummary)
        : (indexSummary != null && indexSummary.trim().isNotEmpty
              ? CallInsights(tldr: indexSummary.trim())
              : CallInsights.empty);

    title ??= _nonEmpty(insights.title);

    final CallSessionSourceKind sourceKind = isLive
        ? CallSessionSourceKind.liveSession
        : (indexedPath == null
              ? CallSessionSourceKind.pendingFolder
              : _sourceKindFor(kindRaw, folder?.path ?? indexedPath));

    return CallSessionDetail(
      summary: CallSessionSummary(
        name: name,
        title: title,
        startedAt: _parseDate(startedRaw),
        startedAtRaw: startedRaw,
        durationSeconds: durationS,
        language: language,
        sourceKind: sourceKind,
        mode: CallSessionMode.saved,
        folderPath: folder?.path ?? looseMediaPath ?? indexedPath ?? name,
        hasAudio: audioTracks.isNotEmpty,
      ),
      segments: segments,
      plainTranscript: plainTranscript,
      insights: insights,
      audioTracks: audioTracks,
      videoPath: videoPath,
    );
  }

  @override
  Future<String?> readMarkdownDocument(
    String folderPath,
    String relativePath,
  ) async {
    if (folderPath.isEmpty || relativePath.isEmpty) return null;
    if (p.isAbsolute(relativePath)) return null;
    final List<String> parts = p.split(relativePath);
    if (parts.any((String part) => part == '..' || part.startsWith('.'))) {
      return null;
    }
    final Directory folder = Directory(folderPath);
    if (!folder.existsSync() || _isSymlink(folder.path)) return null;

    final String candidatePath = p.join(folderPath, relativePath);
    final File file = File(candidatePath);
    if (!file.existsSync() || _isSymlink(file.path)) return null;
    if (!_markdownExtensions.contains(p.extension(file.path).toLowerCase())) {
      return null;
    }

    try {
      final String rootReal = folder.resolveSymbolicLinksSync();
      final String fileReal = file.resolveSymbolicLinksSync();
      if (!p.isWithin(rootReal, fileReal)) return null;
      return _readBoundedText(File(fileReal));
    } on FileSystemException {
      return null;
    }
  }

  @override
  List<CallChatMessage> loadLegacyAnalyses(String sessionName) {
    final CallsLibraryConfig cfg = _config();
    final String path = cfg.resolvedLegacyAnalysesDbPath;
    if (path.isEmpty || !File(path).existsSync()) return const <CallChatMessage>[];
    try {
      final Database db = sqlite3.open(path, mode: OpenMode.readOnly);
      try {
        final ResultSet rows = db.select(
          'SELECT id, created_at, model, prompt, result FROM analyses '
          'WHERE call_name = ? ORDER BY id ASC',
          <Object?>[sessionName],
        );
        final List<CallChatMessage> messages = <CallChatMessage>[];
        for (final Row row in rows) {
          final int id = row['id'] as int;
          final DateTime createdAt =
              _parseDate(row['created_at'] as String?) ?? DateTime.now();
          final String model = (row['model'] as String?) ?? '';
          final String prompt = (row['prompt'] as String?) ?? '';
          final String result = (row['result'] as String?) ?? '';
          messages.add(
            CallChatMessage(
              id: 'legacy-u-$id',
              sessionName: sessionName,
              role: CallChatRole.user,
              content: prompt,
              createdAt: createdAt,
              isLegacyAnalysis: true,
            ),
          );
          messages.add(
            CallChatMessage(
              id: 'legacy-a-$id',
              sessionName: sessionName,
              role: CallChatRole.assistant,
              content: result,
              createdAt: createdAt.add(const Duration(milliseconds: 1)),
              model: _nonEmpty(model),
              isLegacyAnalysis: true,
            ),
          );
        }
        return messages;
      } finally {
        db.close();
      }
    } catch (_) {
      return const <CallChatMessage>[];
    }
  }

  Directory? _findFolder(String? indexedPath, String name) {
    if (indexedPath != null && indexedPath.isNotEmpty) {
      final Directory direct = Directory(indexedPath);
      if (direct.existsSync() && !_isSymlink(direct.path)) return direct;
    }
    final CallsLibraryConfig cfg = _config();
    for (final String root in <String>[
      cfg.resolvedCallsDir,
      cfg.resolvedLiveDir,
      cfg.resolvedArchiveDir,
    ]) {
      if (root.isEmpty) continue;
      final Directory candidate = Directory(p.join(root, name));
      if (candidate.existsSync() && !_isSymlink(candidate.path)) {
        return candidate;
      }
    }
    return null;
  }

  bool _folderHasCallArtifacts(Directory dir) {
    try {
      for (final FileSystemEntity item in dir.listSync(followLinks: false)) {
        final String base = p.basename(item.path);
        if (base == 'failed' ||
            base == 'transcript.json' ||
            base == 'transcript.txt' ||
            _isMediaFile(base)) {
          return true;
        }
      }
    } on FileSystemException {
      return false;
    }
    return false;
  }

  bool _hasPlayableAudio(Directory folder) =>
      _discoverAudioTracks(folder).isNotEmpty;

  List<CallAudioTrack> _discoverAudioTracks(Directory folder) {
    List<FileSystemEntity> entries;
    try {
      entries = folder.listSync(followLinks: false);
    } on FileSystemException {
      return const <CallAudioTrack>[];
    }
    final List<File> files = entries
        .whereType<File>()
        .where(
          (File f) =>
              !_isSymlink(f.path) &&
              _audioExtensions.contains(p.extension(f.path).toLowerCase()),
        )
        .toList();
    if (files.isEmpty) return const <CallAudioTrack>[];

    // Live copilot dual-channel tracks.
    final File? meWav = files
        .where((File f) => p.basename(f.path).toLowerCase() == 'me.wav')
        .firstOrNull;
    final File? themWav = files
        .where((File f) => p.basename(f.path).toLowerCase() == 'them.wav')
        .firstOrNull;
    final File? audioMp3 = files
        .where((File f) => p.basename(f.path).toLowerCase() == 'audio.mp3')
        .firstOrNull;

    final List<CallAudioTrack> tracks = <CallAudioTrack>[];
    if (audioMp3 != null) {
      tracks.add(CallAudioTrack(label: 'Audio', filePath: audioMp3.path));
    }
    if (themWav != null) {
      tracks.add(CallAudioTrack(label: 'Them (output)', filePath: themWav.path));
    }
    if (meWav != null) {
      tracks.add(CallAudioTrack(label: 'Me (mic)', filePath: meWav.path));
    }
    if (tracks.isNotEmpty) return tracks;

    files.sort(
      (File a, File b) => p
          .basename(a.path)
          .toLowerCase()
          .compareTo(p.basename(b.path).toLowerCase()),
    );
    return <CallAudioTrack>[
      for (final File f in files)
        CallAudioTrack(label: p.basename(f.path), filePath: f.path),
    ];
  }

  String? _discoverVideoFile(Directory folder) {
    try {
      final List<File> files = folder
          .listSync(followLinks: false)
          .whereType<File>()
          .where(
            (File f) =>
                !_isSymlink(f.path) &&
                _videoExtensions.contains(p.extension(f.path).toLowerCase()),
          )
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
      return files.isEmpty ? null : files.first.path;
    } on FileSystemException {
      return null;
    }
  }

  CallInsights _loadInsights(Directory folder, {String? fallbackSummary}) {
    final Map<String, dynamic> summaryJson = _readJsonMap(
      File(p.join(folder.path, 'summary.json')),
    );
    final Map<String, dynamic> boardJson = _readJsonMap(
      File(p.join(folder.path, 'board.json')),
    );
    final List<String> docs = _listMarkdownDocuments(folder);

    final String? summaryMd = docs.contains('summary.md')
        ? _readBoundedText(File(p.join(folder.path, 'summary.md')))?.trim()
        : null;

    final List<CallActionItem> actionItems = <CallActionItem>[];
    final dynamic rawActions = summaryJson['action_items'];
    if (rawActions is List<dynamic>) {
      for (final dynamic item in rawActions) {
        if (item is! Map) continue;
        final String title = (item['title'] as String?)?.trim() ?? '';
        if (title.isEmpty) continue;
        actionItems.add(
          CallActionItem(
            title: title,
            description: _nonEmpty(item['description'] as String?),
            assignee: _nonEmpty(item['assignee'] as String?),
            priority: _nonEmpty(item['priority'] as String?),
            dueDate: _nonEmpty(item['due_date'] as String?),
            doneWhen: _nonEmpty(item['done_when'] as String?),
            sourceText: _nonEmpty(item['source_text'] as String?),
          ),
        );
      }
    }

    final List<CallSummarySnapshot> rollingSummaries = <CallSummarySnapshot>[];
    final dynamic rawRolling = boardJson['summaries'];
    if (rawRolling is List<dynamic>) {
      for (final dynamic item in rawRolling) {
        if (item is! Map) continue;
        final String text = (item['summary'] as String?)?.trim() ?? '';
        if (text.isEmpty) continue;
        rollingSummaries.add(
          CallSummarySnapshot(
            timestampSeconds: (item['t'] as num?)?.toDouble() ?? 0.0,
            summary: text,
          ),
        );
      }
    }

    final List<String> decisions = _dedupeStrings(<String>[
      ..._stringList(summaryJson['key_decisions']),
      ..._stringList(boardJson['decisions']),
    ]);
    final List<String> questions = _dedupeStrings(<String>[
      ..._stringList(summaryJson['open_questions']),
      ..._stringList(boardJson['questions']),
    ]);

    return CallInsights(
      title: _nonEmpty(summaryJson['title'] as String?),
      tldr:
          _nonEmpty(summaryJson['tldr'] as String?) ??
          _nonEmpty(boardJson['summary'] as String?) ??
          _nonEmpty(fallbackSummary),
      summaryMarkdown:
          _nonEmpty(summaryJson['summary'] as String?) ?? _nonEmpty(summaryMd),
      nextBestAction: _nonEmpty(boardJson['next_best_action'] as String?),
      nextBestActions: _stringList(boardJson['next_best_actions']),
      rollingSummaries: rollingSummaries,
      participants: _stringList(summaryJson['participants']),
      keyTopics: _stringList(summaryJson['key_topics']),
      keyDecisions: decisions,
      openQuestions: questions,
      actionItems: actionItems,
      tasks: _stringList(boardJson['tasks']),
      markdownDocuments: docs,
    );
  }

  List<String> _listMarkdownDocuments(Directory folder) {
    final List<String> docs = <String>[];
    void walk(Directory current) {
      List<FileSystemEntity> items;
      try {
        items = current.listSync(followLinks: false);
      } on FileSystemException {
        return;
      }
      for (final FileSystemEntity item in items) {
        final String base = p.basename(item.path);
        if (base.startsWith('.') || _isSymlink(item.path)) continue;
        if (item is Directory) {
          walk(item);
        } else if (item is File &&
            _markdownExtensions.contains(p.extension(base).toLowerCase())) {
          docs.add(p.relative(item.path, from: folder.path).replaceAll(r'\', '/'));
        }
      }
    }

    walk(folder);
    docs.sort((String a, String b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return docs;
  }

  static CallSessionSourceKind _sourceKindFor(String kindRaw, String path) {
    if (kindRaw == 'call') return CallSessionSourceKind.recordedCall;
    if (path.contains('/live/')) return CallSessionSourceKind.liveSession;
    return CallSessionSourceKind.otherMedia;
  }

  static bool _isMediaFile(String filename) {
    final String ext = p.extension(filename).toLowerCase();
    return _audioExtensions.contains(ext) || _videoExtensions.contains(ext);
  }

  static bool _isSymlink(String path) {
    try {
      return FileSystemEntity.typeSync(path, followLinks: false) ==
          FileSystemEntityType.link;
    } on FileSystemException {
      return true;
    }
  }

  static Map<String, dynamic> _readJsonMap(File file) {
    final String? raw = _readBoundedText(file);
    if (raw == null || raw.trim().isEmpty) return const <String, dynamic>{};
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } on FormatException {
      // Degrade cleanly on malformed JSON.
    }
    return const <String, dynamic>{};
  }

  static String? _readBoundedText(File file) {
    if (!file.existsSync() || _isSymlink(file.path)) return null;
    try {
      final RandomAccessFile raf = file.openSync();
      try {
        final int length = raf.lengthSync();
        final int toRead = length > _maxTextBytes ? _maxTextBytes : length;
        final List<int> bytes = raf.readSync(toRead);
        return utf8.decode(bytes, allowMalformed: true);
      } finally {
        raf.closeSync();
      }
    } on FileSystemException {
      return null;
    }
  }

  static String? _startedAtFromName(String name) {
    final RegExpMatch? m = _folderTime.firstMatch(name);
    if (m == null) return null;
    return '${m[1]}T${m[2]}:${m[3]}:${m[4]}';
  }

  static DateTime? _parseDate(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    return DateTime.tryParse(raw.trim());
  }

  static String _isoDate(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  static bool _dateInRange(
    String? startedRaw,
    String? lowerDate,
    String? upperDate,
  ) {
    if (lowerDate == null && upperDate == null) return true;
    final String day = (startedRaw ?? '').length >= 10
        ? startedRaw!.substring(0, 10)
        : '';
    if (lowerDate != null && (day.isEmpty || day.compareTo(lowerDate) < 0)) {
      return false;
    }
    if (upperDate != null && (day.isEmpty || day.compareTo(upperDate) > 0)) {
      return false;
    }
    return true;
  }

  static List<String> _stringList(dynamic value) {
    if (value is! List<dynamic>) return const <String>[];
    final List<String> result = <String>[];
    for (final dynamic item in value) {
      if (item is String && item.trim().isNotEmpty) {
        result.add(item.trim());
      }
    }
    return result;
  }

  static List<String> _dedupeStrings(List<String> input) {
    final Set<String> seen = <String>{};
    final List<String> out = <String>[];
    for (final String item in input) {
      final String key = item.trim().toLowerCase();
      if (key.isEmpty || !seen.add(key)) continue;
      out.add(item.trim());
    }
    return out;
  }

  static String? _nonEmpty(String? raw) {
    final String trimmed = (raw ?? '').trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
