import 'dart:convert';
import 'dart:io';

import 'package:augustyniak_capture/features/calls/data/local_calls_repository.dart';
import 'package:augustyniak_capture/features/calls/domain/call_chat.dart';
import 'package:augustyniak_capture/features/calls/domain/call_session.dart';
import 'package:augustyniak_capture/features/calls/domain/calls_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory tempDir;
  late Directory callsDir;
  late Directory liveDir;
  late Directory archiveDir;
  late File indexFile;
  late File analysesFile;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('calls_repo_test_');
    callsDir = Directory(p.join(tempDir.path, 'calls'))..createSync();
    liveDir = Directory(p.join(tempDir.path, 'live'))..createSync();
    archiveDir = Directory(p.join(tempDir.path, 'archive'))..createSync();
    indexFile = File(p.join(tempDir.path, 'transcripts.sqlite'));
    analysesFile = File(p.join(tempDir.path, 'transcripts.analyses.sqlite3'));
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  CallsLibraryConfig config() => CallsLibraryConfig(
    indexDbPath: indexFile.path,
    callsDir: callsDir.path,
    liveDir: liveDir.path,
    archiveDir: archiveDir.path,
  );

  void seedIndex({
    required Directory recordedFolder,
    required String recordedName,
  }) {
    final Database db = sqlite3.open(indexFile.path);
    try {
      db.execute('''
        CREATE TABLE sources(
          id INTEGER PRIMARY KEY, path TEXT UNIQUE, name TEXT, kind TEXT, title TEXT,
          started_at TEXT, duration_s REAL, language TEXT, url TEXT,
          participants TEXT, summary TEXT, transcript_mtime REAL);
        CREATE TABLE segments(
          id INTEGER PRIMARY KEY, source_id INTEGER REFERENCES sources ON DELETE CASCADE,
          start_s REAL, end_s REAL, speaker TEXT, text TEXT);
        CREATE VIRTUAL TABLE segments_fts USING fts5(
          text, speaker, content='segments', content_rowid='id',
          tokenize='unicode61 remove_diacritics 2');
      ''');
      db.execute(
        '''
        INSERT INTO sources (id, path, name, kind, title, started_at, duration_s, language, summary)
        VALUES (1, ?, ?, 'call', 'Weekly Product Sync', '2026-12-30T10:00:00', 185.0, 'pl', 'Index TLDR')
        ''',
        <Object?>[recordedFolder.path, recordedName],
      );
      db.execute(
        '''
        INSERT INTO segments (id, source_id, start_s, end_s, speaker, text)
        VALUES
          (10, 1, 12.5, 20.0, 'SPEAKER_00', 'Musimy domknąć temat żółwia i wdrożenia.'),
          (11, 1, 21.0, 30.0, 'SPEAKER_01', 'OK, zaczynamy w poniedziałek.')
        ''',
      );
      db.execute(
        '''
        INSERT INTO segments_fts(rowid, text, speaker) VALUES
          (10, ?, 'SPEAKER_00'),
          (11, ?, 'SPEAKER_01')
        ''',
        <Object?>[
          LocalCallsRepository.foldForSearch(
            'Musimy domknąć temat żółwia i wdrożenia.',
          ),
          LocalCallsRepository.foldForSearch('OK, zaczynamy w poniedziałek.'),
        ],
      );
    } finally {
      db.close();
    }
  }

  void seedLegacyAnalyses(String callName) {
    final Database db = sqlite3.open(analysesFile.path);
    try {
      db.execute('''
        CREATE TABLE analyses (
          id INTEGER PRIMARY KEY, call_name TEXT NOT NULL, created_at TEXT NOT NULL,
          model TEXT NOT NULL, prompt TEXT NOT NULL, result TEXT NOT NULL
        )
      ''');
      db.execute(
        '''
        INSERT INTO analyses (id, call_name, created_at, model, prompt, result)
        VALUES (1, ?, '2026-12-30T12:00:00+00:00', 'qwen3:8b', 'Summarize decisions', 'Decision: launch Monday.')
        ''',
        <Object?>[callName],
      );
    } finally {
      db.close();
    }
  }

  test('lists recorded, live, and pending sessions sorted newest first', () async {
    const String recName = '2026-12-30_10-00-00_firefox';
    final Directory recDir = Directory(p.join(callsDir.path, recName))
      ..createSync();
    File(p.join(recDir.path, 'audio.mp3')).writeAsStringSync('fake');
    File(p.join(recDir.path, 'summary.json')).writeAsStringSync(
      jsonEncode(<String, dynamic>{
        'title': 'Weekly Product Sync',
        'tldr': 'Main summary',
        'summary': '**Details** here.',
        'participants': <String>['Lukasz', 'Anna'],
        'key_topics': <String>['launch'],
        'key_decisions': <String>['Ship Monday'],
        'open_questions': <String>['Pricing?'],
        'action_items': <Map<String, dynamic>>[
          <String, dynamic>{
            'title': 'Prepare checklist',
            'assignee': 'Anna',
            'priority': 'high',
            'done_when': 'Merged PR',
          },
        ],
      }),
    );
    File(p.join(recDir.path, 'README.md')).writeAsStringSync('# Notes');
    seedIndex(recordedFolder: recDir, recordedName: recName);

    // Staging dirs must be ignored
    Directory(p.join(callsDir.path, 'audio')).createSync();
    Directory(p.join(callsDir.path, 'transcripts')).createSync();

    // Pending folder
    final Directory pendingDir = Directory(
      p.join(callsDir.path, '2026-12-31_09-00-00_meet'),
    )..createSync();
    File(p.join(pendingDir.path, 'clip.mp4')).writeAsStringSync('video');

    // Live copilot session
    final Directory liveSession = Directory(
      p.join(liveDir.path, '2027-01-01_09-02-23_live'),
    )..createSync();
    File(p.join(liveSession.path, 'me.wav')).writeAsStringSync('me');
    File(p.join(liveSession.path, 'them.wav')).writeAsStringSync('them');
    File(p.join(liveSession.path, 'session.json')).writeAsStringSync(
      jsonEncode(<String, dynamic>{
        'name': '2027-01-01_09-02-23_live',
        'context': 'Renewal call',
        'language': 'pl',
        'started_at': '2027-01-01T09:02:23+01:00',
      }),
    );
    File(p.join(liveSession.path, 'board.json')).writeAsStringSync(
      jsonEncode(<String, dynamic>{
        'summary': 'Discussed renewal date.',
        'next_best_action': 'Confirm Q1 timeline.',
        'summaries': <Map<String, dynamic>>[
          <String, dynamic>{'t': 30.0, 'summary': 'Opening.'},
        ],
        'tasks': <String>['Send quote'],
        'questions': <String>['Budget approved?'],
        'decisions': <String>['Keep annual plan'],
      }),
    );
    File(p.join(liveSession.path, 'transcript.json')).writeAsStringSync(
      jsonEncode(<String, dynamic>{
        'duration': 95.0,
        'language': 'pl',
        'segments': <Map<String, dynamic>>[
          <String, dynamic>{
            'start': 1.0,
            'end': 4.5,
            'speaker': 'them',
            'text': 'Kiedy ruszamy?',
          },
          <String, dynamic>{
            'start': 5.0,
            'end': 8.0,
            'speaker': 'me',
            'text': 'W przyszłym tygodniu.',
          },
        ],
      }),
    );

    final LocalCallsRepository repo = LocalCallsRepository(config: config);
    final CallsLibrarySnapshot snap = await repo.listSessions();

    expect(snap.indexAvailable, isTrue);
    expect(snap.sessions.map((CallSessionSummary s) => s.name).toList(), <String>[
      '2027-01-01_09-02-23_live',
      '2026-12-31_09-00-00_meet',
      recName,
    ]);

    // Check recorded detail & unified insights
    final CallSessionDetail? recDetail = await repo.loadSession(recName);
    expect(recDetail, isNotNull);
    expect(recDetail!.segments, hasLength(2));
    expect(recDetail.audioTracks.single.label, 'Audio');
    expect(recDetail.insights.tldr, 'Main summary');
    expect(recDetail.insights.keyDecisions, <String>['Ship Monday']);
    expect(recDetail.insights.actionItems.single.assignee, 'Anna');
    expect(recDetail.insights.markdownDocuments, contains('README.md'));

    // Check live detail & dual-channel tracks
    final CallSessionDetail? liveDetail = await repo.loadSession(
      '2027-01-01_09-02-23_live',
    );
    expect(liveDetail, isNotNull);
    expect(liveDetail!.summary.sourceKind, CallSessionSourceKind.liveSession);
    expect(liveDetail.audioTracks.map((CallAudioTrack t) => t.label), <String>[
      'Them (output)',
      'Me (mic)',
    ]);
    expect(liveDetail.insights.nextBestAction, 'Confirm Q1 timeline.');
    expect(liveDetail.insights.tasks, <String>['Send quote']);
    expect(liveDetail.insights.rollingSummaries, hasLength(1));
  });

  test('FTS5 search folds Polish ł -> l and handles malformed syntax safely', () async {
    const String recName = '2026-12-30_10-00-00_firefox';
    final Directory recDir = Directory(p.join(callsDir.path, recName))
      ..createSync();
    seedIndex(recordedFolder: recDir, recordedName: recName);

    final LocalCallsRepository repo = LocalCallsRepository(config: config);
    final CallsLibrarySnapshot foldedHit = await repo.listSessions(
      query: 'zolwia',
    );
    expect(foldedHit.sessions, hasLength(1));
    expect(foldedHit.sessions.single.name, recName);
    expect(foldedHit.sessions.single.matchedTimestampSeconds, 12.5);

    // Malformed FTS5 query falls back to quoted plain words without throwing
    final CallsLibrarySnapshot fallback = await repo.listSessions(
      query: '"poniedzialek',
    );
    expect(fallback.sessions.map((CallSessionSummary s) => s.name), contains(recName));
  });

  test('readMarkdownDocument rejects path traversal and symlinks', () async {
    final Directory folder = Directory(p.join(callsDir.path, 'call1'))
      ..createSync();
    final File inside = File(p.join(folder.path, 'notes.md'))
      ..writeAsStringSync('# Inside');
    final File outside = File(p.join(tempDir.path, 'secret.md'))
      ..writeAsStringSync('# Secret');
    final Link link = Link(p.join(folder.path, 'escape.md'))
      ..createSync(outside.path);

    final LocalCallsRepository repo = LocalCallsRepository(config: config);
    expect(await repo.readMarkdownDocument(folder.path, 'notes.md'), '# Inside');
    expect(
      await repo.readMarkdownDocument(folder.path, '../secret.md'),
      isNull,
    );
    expect(
      await repo.readMarkdownDocument(folder.path, p.basename(link.path)),
      isNull,
    );
    expect(inside.existsSync(), isTrue);
  });

  test('loads legacy analyses read-only and degrades when index is missing', () async {
    final LocalCallsRepository repo = LocalCallsRepository(config: config);
    final CallsLibrarySnapshot missing = await repo.listSessions();
    expect(missing.indexAvailable, isFalse);
    expect(missing.indexWarning, isNotNull);
    expect(missing.sessions, isEmpty);

    seedLegacyAnalyses('call-abc');
    final List<CallChatMessage> legacy = repo.loadLegacyAnalyses('call-abc');
    expect(legacy, hasLength(2));
    expect(legacy.first.isLegacyAnalysis, isTrue);
    expect(legacy.first.role, CallChatRole.user);
    expect(legacy.last.content, 'Decision: launch Monday.');
    expect(legacy.last.model, 'qwen3:8b');
  });
}
