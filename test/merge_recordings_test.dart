import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:augustyniak_capture/features/connections/presentation/daily_triage_dialog.dart';
import 'package:augustyniak_capture/core/database/app_database.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_context.dart';
import 'package:augustyniak_capture/features/enrichment/domain/instruction_writer.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/data/source_content_hasher.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_segment.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/segment_ref.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';

import 'support/harness.dart';

/// Grants the microphone so `startRecording` reaches the recording state.
class _GrantedRecorder extends FakeRecorder {
  @override
  Future<bool> hasPermission({bool request = true}) async => true;
}

class _Player implements AudioPlayer {
  final StreamController<void> completed = StreamController<void>.broadcast();
  final List<String> played = <String>[];
  final List<Duration?> positions = <Duration?>[];

  @override
  Stream<void> get onPlayerComplete => completed.stream;

  @override
  Stream<Duration> get onPositionChanged => const Stream<Duration>.empty();

  @override
  Stream<Duration> get onDurationChanged => const Stream<Duration>.empty();

  @override
  Future<void> play(
    Source source, {
    double? volume,
    double? balance,
    AudioContext? ctx,
    Duration? position,
    PlayerMode? mode,
  }) async {
    played.add((source as DeviceFileSource).path);
    positions.add(position);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

class _Writer implements InstructionWriter {
  String? received;
  bool wasMerged = false;

  @override
  Future<String> writeInstruction(
    String text, {
    EnrichmentContext context = EnrichmentContext.none,
    String glossary = '',
    bool merged = false,
  }) async {
    received = text;
    wasMerged = merged;
    return 'Combined instruction';
  }
}

class _Transcription implements TranscriptionService {
  const _Transcription(this.text);

  final String text;

  @override
  Future<String> transcribe(File audioFile) async => text;
}

class _ThrowingHasher extends SourceContentHasher {
  const _ThrowingHasher();

  @override
  Future<String> hash(File source) {
    throw const FileSystemException('hash failed');
  }
}

Future<void> _settleUntil(bool Function() condition) async {
  for (int attempt = 0; attempt < 50 && !condition(); attempt++) {
    await Future<void>.delayed(Duration.zero);
  }
}

String _hash(String character) => List<String>.filled(64, character).join();

/// A capture whose fragments are `<id>-<n>.m4a` files holding the single byte
/// `firstByte + n`, so a copy can be traced back to the fragment it came from.
Recording _fragmented(
  Directory dir,
  String id,
  DateTime createdAt,
  int fragments,
  int firstByte, {
  String? transcript,
  List<String?>? texts,
}) {
  final List<CaptureSegment> segments = <CaptureSegment>[
    for (int n = 0; n < fragments; n++)
      CaptureSegment(
        index: n,
        filePath: (File('${dir.path}/$id-$n.m4a')
              ..writeAsBytesSync(<int>[firstByte + n]))
            .path,
        type: CaptureType.audioRecording,
        createdAt: createdAt.add(Duration(minutes: n)),
        durationMs: 1000,
        sizeBytes: 1,
        contentHash: _hash('abcdef'[(firstByte + n) % 6]),
        text: texts == null ? '$id$n.' : texts[n],
      ),
  ];
  return Recording(
    id: id,
    filePath: segments.first.filePath,
    createdAt: createdAt,
    durationMs: 1000,
    sizeBytes: 1,
    contentHash: segments.first.contentHash,
    status: RecordingStatus.completed,
    transcript: transcript ?? segments.map((s) => s.text).join('\n\n'),
    segments: segments,
  );
}

class _ProbeTranscription implements TranscriptionService {
  _ProbeTranscription(this.onCall);

  final void Function() onCall;

  @override
  Future<String> transcribe(File audioFile) async {
    onCall();
    return 'Transcribed.';
  }
}

class _SequencedRepository extends FakeRecordingsRepository {
  _SequencedRepository(super.directory, {required super.seed});

  final Completer<void> firstStarted = Completer<void>();
  final Completer<void> releaseFirst = Completer<void>();
  int writes = 0;

  @override
  Future<void> saveAll(List<Recording> recordings) async {
    writes++;
    if (writes == 1) {
      firstStarted.complete();
      await releaseFirst.future;
      throw const FileSystemException('first save failed');
    }
    saved = List<Recording>.from(recordings);
  }
}

void main() {
  late Directory appDir;

  setUp(
    () => appDir = Directory.systemTemp.createTempSync('merge_recordings_'),
  );
  tearDown(() => appDir.deleteSync(recursive: true));

  test(
    'merge copies every segment, preserves originals and rewrites full text',
    () async {
      final File newer = File('${appDir.path}/newer.m4a')
        ..writeAsBytesSync(<int>[3]);
      final File older0 = File('${appDir.path}/older.m4a')
        ..writeAsBytesSync(<int>[1]);
      final File older1 = File('${appDir.path}/older-1.m4a')
        ..writeAsBytesSync(<int>[2]);
      final Recording old = Recording(
        id: 'old',
        filePath: older0.path,
        createdAt: DateTime.utc(2026, 1, 1),
        durationMs: 1000,
        sizeBytes: 1,
        contentHash: _hash('a'),
        status: RecordingStatus.completed,
        transcript: 'Corrected first note.',
        segments: <CaptureSegment>[
          CaptureSegment(
            index: 0,
            filePath: older0.path,
            type: CaptureType.audioRecording,
            createdAt: DateTime.utc(2026, 1, 1),
            durationMs: 1000,
            sizeBytes: 1,
            contentHash: _hash('a'),
            text: 'First raw.',
          ),
          CaptureSegment(
            index: 1,
            filePath: older1.path,
            type: CaptureType.audioRecording,
            createdAt: DateTime.utc(2026, 1, 1, 0, 1),
            durationMs: 2000,
            sizeBytes: 1,
            contentHash: _hash('b'),
            text: 'Second raw.',
          ),
        ],
      );
      final Recording recent = Recording(
        id: 'recent',
        filePath: newer.path,
        createdAt: DateTime.utc(2026, 1, 2),
        durationMs: 3000,
        sizeBytes: 1,
        status: RecordingStatus.completed,
        contentHash: _hash('c'),
        transcript: 'Second note.',
      );
      final FakeRecordingsRepository repository = FakeRecordingsRepository(
        appDir,
        seed: <Recording>[recent, old],
      );
      final _Player player = _Player();
      final _Writer writer = _Writer();
      final RecordingsController controller = RecordingsController(
        repository: repository,
        transcriptionService: const DisabledTranscriptionService(),
        recorder: FakeRecorder(),
        player: player,
      )..instructionWriter = writer;
      addTearDown(controller.dispose);
      addTearDown(player.completed.close);
      await controller.initialize();

      final String? mergedId = await controller.mergeRecordings(<String>{
        'recent',
        'old',
      });
      await _settleUntil(() => writer.received != null);

      expect(mergedId, isNotNull);
      final Recording merged = controller.recordings.firstWhere(
        (Recording item) => item.id == mergedId,
      );
      expect(merged.transcript, 'Corrected first note.\n\nSecond note.');
      expect(writer.received, merged.transcript);
      expect(writer.wasMerged, isTrue);
      expect(merged.instruction?.text, 'Combined instruction');
      expect(Recording.fromJson(merged.toJson()).isMerged, isTrue);
      expect(merged.segments, hasLength(3));
      expect(
        merged.segments.map((CaptureSegment segment) => segment.durationMs),
        <int>[1000, 2000, 3000],
      );
      expect(
        merged.segments.map(
          (CaptureSegment segment) =>
              File(segment.filePath).readAsBytesSync().single,
        ),
        <int>[1, 2, 3],
      );
      expect(
        merged.segments.map((CaptureSegment segment) => segment.contentHash),
        <String>[
          await const SourceContentHasher().hash(older0),
          await const SourceContentHasher().hash(older1),
          await const SourceContentHasher().hash(newer),
        ],
      );
      expect(
        controller.recordings.map((Recording item) => item.id),
        containsAll(<String>['old', 'recent']),
      );
      expect(older0.existsSync(), isTrue);
      expect(older1.existsSync(), isTrue);
      expect(newer.existsSync(), isTrue);

      await controller.togglePlayback(merged.id);
      expect(player.played, <String>[merged.segments[0].filePath]);
      await controller.seekPlayback(const Duration(milliseconds: 2500));
      expect(player.played.last, merged.segments[1].filePath);
      expect(player.positions.last, const Duration(milliseconds: 1500));
      player.completed.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(player.played, <String>[
        merged.segments[0].filePath,
        merged.segments[1].filePath,
        merged.segments[2].filePath,
      ]);
      player.completed.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(controller.playingId, isNull);
    },
  );

  test(
    'merge requires two existing captures and leaves no partial row',
    () async {
      final File source = File('${appDir.path}/only.m4a')
        ..writeAsBytesSync(<int>[1]);
      final FakeRecordingsRepository repository = FakeRecordingsRepository(
        appDir,
        seed: <Recording>[
          makeRecording(id: 'only', filePath: source.path, transcript: 'Only'),
        ],
      );
      final RecordingsController controller = RecordingsController(
        repository: repository,
        transcriptionService: const DisabledTranscriptionService(),
        recorder: FakeRecorder(),
        player: FakePlayer(),
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      expect(await controller.mergeRecordings(<String>{'only'}), isNull);
      expect(
        await controller.mergeRecordings(<String>{'only', 'missing'}),
        isNull,
      );
      expect(controller.recordings, hasLength(1));
    },
  );

  test('failed persist removes copied artifacts and keeps originals', () async {
    final File first = File('${appDir.path}/first.m4a')
      ..writeAsBytesSync(<int>[1]);
    final File second = File('${appDir.path}/second.m4a')
      ..writeAsBytesSync(<int>[2]);
    final FakeRecordingsRepository repository = FakeRecordingsRepository(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'a',
          filePath: first.path,
          transcript: 'A',
        ).copyWith(contentHash: _hash('a')),
        makeRecording(
          id: 'b',
          filePath: second.path,
          transcript: 'B',
        ).copyWith(contentHash: _hash('b')),
      ],
      saveError: const FileSystemException('disk full'),
    );
    final RecordingsController controller = RecordingsController(
      repository: repository,
      transcriptionService: const DisabledTranscriptionService(),
      recorder: FakeRecorder(),
      player: FakePlayer(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    expect(await controller.mergeRecordings(<String>{'a', 'b'}), isNull);

    expect(controller.recordings.map((Recording item) => item.id), <String>[
      'a',
      'b',
    ]);
    expect(first.existsSync(), isTrue);
    expect(second.existsSync(), isTrue);
    expect(
      appDir.listSync().whereType<File>().map((File file) => file.path).toSet(),
      <String>{first.path, second.path},
    );
  });

  test('hash failure removes the copy created before hashing', () async {
    final File first = File('${appDir.path}/first.m4a')
      ..writeAsBytesSync(<int>[1]);
    final File second = File('${appDir.path}/second.m4a')
      ..writeAsBytesSync(<int>[2]);
    final RecordingsController controller = RecordingsController(
      repository: FakeRecordingsRepository(
        appDir,
        seed: <Recording>[
          makeRecording(id: 'a', filePath: first.path, transcript: 'A')
              .copyWith(contentHash: _hash('a')),
          makeRecording(id: 'b', filePath: second.path, transcript: 'B')
              .copyWith(contentHash: _hash('b')),
        ],
      ),
      transcriptionService: const DisabledTranscriptionService(),
      recorder: FakeRecorder(),
      player: FakePlayer(),
      contentHasher: const _ThrowingHasher(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    expect(await controller.mergeRecordings(<String>{'a', 'b'}), isNull);

    expect(
      appDir.listSync().whereType<File>().map((File file) => file.path).toSet(),
      <String>{first.path, second.path},
    );
  });

  test(
    'JSON publish failure leaves SQLite and source files on old row set',
    () async {
      AppDatabase.resetForTesting();
      final Database database = sqlite3.openInMemory();
      await AppDatabase.getInstance(overrideDb: database);
      addTearDown(() {
        AppDatabase.resetForTesting();
      database.close();
      });
      final File first = File('${appDir.path}/first.m4a')
        ..writeAsBytesSync(<int>[1]);
      final File second = File('${appDir.path}/second.m4a')
        ..writeAsBytesSync(<int>[2]);
      final SourceContentHasher hasher = const SourceContentHasher();
      final List<Recording> seed = <Recording>[
        makeRecording(
          id: 'a',
          filePath: first.path,
          transcript: 'A',
        ).copyWith(contentHash: await hasher.hash(first)),
        makeRecording(
          id: 'b',
          filePath: second.path,
          transcript: 'B',
        ).copyWith(contentHash: await hasher.hash(second)),
      ];
      final RecordingsRepository good = RecordingsRepository(
        directoryProvider: () async => appDir,
      );
      await good.saveAll(seed);
      final RecordingsRepository failing = RecordingsRepository(
        directoryProvider: () async => appDir,
        replaceIndex: (File temporary, String target) async {
          throw const FileSystemException('rename refused');
        },
      );
      final RecordingsController controller = RecordingsController(
        repository: failing,
        transcriptionService: const DisabledTranscriptionService(),
        recorder: FakeRecorder(),
        player: FakePlayer(),
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      expect(await controller.mergeRecordings(<String>{'a', 'b'}), isNull);

      final List<String> databaseIds = database
          .select('SELECT id FROM recordings ORDER BY id')
          .map((Row row) => row['id'] as String)
          .toList();
      expect(databaseIds, <String>['a', 'b']);
      expect(
        appDir
            .listSync()
            .whereType<File>()
            .where((File file) => file.path.endsWith('.m4a'))
            .map((File file) => file.path)
            .toSet(),
        <String>{first.path, second.path},
      );
    },
  );

  test('failed merge save preserves a concurrent queue update', () async {
    final File first = File('${appDir.path}/first.m4a')
      ..writeAsBytesSync(<int>[1]);
    final File second = File('${appDir.path}/second.m4a')
      ..writeAsBytesSync(<int>[2]);
    final _SequencedRepository repository = _SequencedRepository(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'a',
          filePath: first.path,
          transcript: 'A',
        ).copyWith(contentHash: _hash('a')),
        makeRecording(
          id: 'b',
          filePath: second.path,
          transcript: 'B',
        ).copyWith(contentHash: _hash('b')),
      ],
    );
    final RecordingsController controller = RecordingsController(
      repository: repository,
      transcriptionService: const DisabledTranscriptionService(),
      recorder: FakeRecorder(),
      player: FakePlayer(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    final Future<String?> merge = controller.mergeRecordings(<String>{
      'a',
      'b',
    });
    await repository.firstStarted.future;
    final Future<void> concurrent = controller.applySyncedRecordings(
      <Recording>[
        makeRecording(id: 'synced', transcript: 'Arrived while saving.'),
      ],
    );
    repository.releaseFirst.complete();

    expect(await merge, isNull);
    await concurrent;
    expect(
      controller.recordings.map((Recording item) => item.id),
      containsAll(<String>['a', 'b', 'synced']),
    );
    expect(
      repository.saved.map((Recording item) => item.id),
      containsAll(<String>['a', 'b', 'synced']),
    );
    expect(
      controller.recordings.any((Recording item) => item.isMerged),
      isFalse,
    );
  });

  test(
    'offline merge persists audio then retry orders text and rewrites',
    () async {
      final File pending = File('${appDir.path}/pending.m4a')
        ..writeAsBytesSync(<int>[1]);
      final File known = File('${appDir.path}/known.m4a')
        ..writeAsBytesSync(<int>[2]);
      final Recording first = Recording(
        id: 'first',
        filePath: pending.path,
        createdAt: DateTime.utc(2026, 1, 1),
        durationMs: 1000,
        sizeBytes: 1,
        status: RecordingStatus.failed,
      );
      final Recording second = Recording(
        id: 'second',
        filePath: known.path,
        createdAt: DateTime.utc(2026, 1, 2),
        durationMs: 1000,
        sizeBytes: 1,
        status: RecordingStatus.completed,
        transcript: 'Known second.',
      );
      final _Writer writer = _Writer();
      final FakeRecordingsRepository repository = FakeRecordingsRepository(
        appDir,
        seed: <Recording>[second, first],
      );
      final RecordingsController offline =
          RecordingsController(
              repository: repository,
              transcriptionService: const DisabledTranscriptionService(),
              recorder: FakeRecorder(),
              player: FakePlayer(),
            )
            ..autoInstruction = false
            ..instructionWriter = writer;
      await offline.initialize();

      final String mergedId = (await offline.mergeRecordings(<String>{
        'first',
        'second',
      }))!;
      await offline.waitForProcessing();
      Recording merged = offline.recordings.firstWhere(
        (Recording item) => item.id == mergedId,
      );
      expect(merged.status, RecordingStatus.failed);
      expect(merged.transcript, 'Known second.');
      expect(merged.segments, hasLength(2));
      expect(writer.received, isNull);
      offline.dispose();

      final RecordingsController resumed =
          RecordingsController(
              repository: FakeRecordingsRepository(
                appDir,
                seed: repository.saved,
              ),
              transcriptionService: const _Transcription('Recovered first.'),
              recorder: FakeRecorder(),
              player: FakePlayer(),
            )
            ..autoInstruction = false
            ..instructionWriter = writer;
      addTearDown(resumed.dispose);
      await resumed.initialize();
      await resumed.retryTranscription(mergedId);
      await resumed.waitForProcessing();
      await _settleUntil(() => writer.received != null);

      merged = resumed.recordings.firstWhere(
        (Recording item) => item.id == mergedId,
      );
      expect(merged.status, RecordingStatus.completed);
      expect(merged.transcript, 'Recovered first.\n\nKnown second.');
      expect(writer.received, merged.transcript);
      expect(merged.instruction?.text, 'Combined instruction');
    },
  );

  test('retry labels a fragment whose edited position is ambiguous', () async {
    final File firstFile = File('${appDir.path}/a-0.m4a')
      ..writeAsBytesSync(<int>[1]);
    final File middleFile = File('${appDir.path}/a-1.m4a')
      ..writeAsBytesSync(<int>[2]);
    final File thirdFile = File('${appDir.path}/a-2.m4a')
      ..writeAsBytesSync(<int>[3]);
    final File otherFile = File('${appDir.path}/b.m4a')
      ..writeAsBytesSync(<int>[4]);
    final Recording partial = Recording(
      id: 'a',
      filePath: firstFile.path,
      createdAt: DateTime.utc(2026, 1, 1),
      durationMs: 1000,
      sizeBytes: 1,
      status: RecordingStatus.failed,
      transcript: 'Edited first.\n\nEdited third.',
      segments: <CaptureSegment>[
        CaptureSegment(
          index: 0,
          filePath: firstFile.path,
          type: CaptureType.audioRecording,
          createdAt: DateTime.utc(2026, 1, 1),
          durationMs: 1000,
          sizeBytes: 1,
          text: 'Raw first.',
        ),
        CaptureSegment(
          index: 1,
          filePath: middleFile.path,
          type: CaptureType.audioRecording,
          createdAt: DateTime.utc(2026, 1, 1, 0, 1),
          durationMs: 1000,
          sizeBytes: 1,
          error: 'offline',
        ),
        CaptureSegment(
          index: 2,
          filePath: thirdFile.path,
          type: CaptureType.audioRecording,
          createdAt: DateTime.utc(2026, 1, 1, 0, 2),
          durationMs: 1000,
          sizeBytes: 1,
          text: 'Raw third.',
        ),
      ],
    );
    final Recording other = Recording(
      id: 'b',
      filePath: otherFile.path,
      createdAt: DateTime.utc(2026, 1, 2),
      durationMs: 1000,
      sizeBytes: 1,
      status: RecordingStatus.completed,
      transcript: 'Other note.',
    );
    final RecordingsController controller = RecordingsController(
      repository: FakeRecordingsRepository(
        appDir,
        seed: <Recording>[other, partial],
      ),
      transcriptionService: const _Transcription('Recovered middle.'),
      recorder: FakeRecorder(),
      player: FakePlayer(),
    )..autoInstruction = false;
    addTearDown(controller.dispose);
    await controller.initialize();

    final String mergedId = (await controller.mergeRecordings(<String>{
      'a',
      'b',
    }))!;
    await controller.waitForProcessing();

    final Recording merged = controller.recordings.firstWhere(
      (Recording item) => item.id == mergedId,
    );
    expect(
      merged.transcript,
      'Edited first.\n\nEdited third.\n\n'
      '[Recovered fragment]\nRecovered middle.\n\nOther note.',
    );
    final Recording restored = Recording.fromJson(merged.toJson());
    expect(restored.segments[0].toJson()['mergeSourceGroup'], 0);
    expect(
      restored.segments[0].toJson()['mergeSourceTranscript'],
      'Edited first.\n\nEdited third.',
    );
    expect(restored.segments[1].toJson()['mergePendingAtCreation'], isTrue);
  });

  test('unedited multiline segment boundaries survive merge exactly', () async {
    final File firstFile = File('${appDir.path}/a-0.m4a')
      ..writeAsBytesSync(<int>[1]);
    final File secondFile = File('${appDir.path}/a-1.m4a')
      ..writeAsBytesSync(<int>[2]);
    final File otherFile = File('${appDir.path}/b.m4a')
      ..writeAsBytesSync(<int>[3]);
    final String multiline = 'First line.\n\nSecond paragraph.';
    final Recording source = Recording(
      id: 'a',
      filePath: firstFile.path,
      createdAt: DateTime.utc(2026, 1, 1),
      durationMs: 1000,
      sizeBytes: 1,
      status: RecordingStatus.completed,
      transcript: '$multiline\n\nThird fragment.',
      segments: <CaptureSegment>[
        CaptureSegment(
          index: 0,
          filePath: firstFile.path,
          type: CaptureType.audioRecording,
          createdAt: DateTime.utc(2026, 1, 1),
          durationMs: 1000,
          sizeBytes: 1,
          text: multiline,
        ),
        CaptureSegment(
          index: 1,
          filePath: secondFile.path,
          type: CaptureType.audioRecording,
          createdAt: DateTime.utc(2026, 1, 1, 0, 1),
          durationMs: 1000,
          sizeBytes: 1,
          text: 'Third fragment.',
        ),
      ],
    );
    final Recording other = Recording(
      id: 'b',
      filePath: otherFile.path,
      createdAt: DateTime.utc(2026, 1, 2),
      durationMs: 1000,
      sizeBytes: 1,
      status: RecordingStatus.completed,
      transcript: 'Other note.',
    );
    final RecordingsController controller = RecordingsController(
      repository: FakeRecordingsRepository(
        appDir,
        seed: <Recording>[other, source],
      ),
      transcriptionService: const DisabledTranscriptionService(),
      recorder: FakeRecorder(),
      player: FakePlayer(),
    )..autoInstruction = false;
    addTearDown(controller.dispose);
    await controller.initialize();

    final String mergedId = (await controller.mergeRecordings(<String>{
      'a',
      'b',
    }))!;
    final Recording merged = controller.recordings.firstWhere(
      (Recording item) => item.id == mergedId,
    );

    expect(
      merged.segments.map((CaptureSegment segment) => segment.text),
      <String?>[multiline, 'Third fragment.', 'Other note.'],
    );
    expect(
      merged.transcript,
      '$multiline\n\nThird fragment.\n\nOther note.',
    );
  });

  test('merged note with text first still plays its later audio', () async {
    final File textFile = File('${appDir.path}/note.txt')
      ..writeAsStringSync('Typed first.');
    final File audioFile = File('${appDir.path}/voice.m4a')
      ..writeAsBytesSync(<int>[1]);
    final _Player player = _Player();
    final RecordingsController controller = RecordingsController(
      repository: FakeRecordingsRepository(
        appDir,
        seed: <Recording>[
          Recording(
            id: 'voice',
            filePath: audioFile.path,
            createdAt: DateTime.utc(2026, 1, 2),
            durationMs: 1000,
            sizeBytes: 1,
            status: RecordingStatus.completed,
            transcript: 'Spoken second.',
          ),
          Recording(
            id: 'text',
            filePath: textFile.path,
            createdAt: DateTime.utc(2026, 1, 1),
            durationMs: 0,
            sizeBytes: textFile.lengthSync(),
            status: RecordingStatus.completed,
            type: CaptureType.text,
            transcript: 'Typed first.',
          ),
        ],
      ),
      transcriptionService: const DisabledTranscriptionService(),
      recorder: FakeRecorder(),
      player: player,
    );
    addTearDown(controller.dispose);
    addTearDown(player.completed.close);
    await controller.initialize();

    final String mergedId = (await controller.mergeRecordings(<String>{
      'text',
      'voice',
    }))!;
    final Recording merged = controller.recordings.firstWhere(
      (Recording item) => item.id == mergedId,
    );

    expect(merged.type, CaptureType.text);
    expect(merged.hasPlayableAudio, isTrue);
    await controller.togglePlayback(mergedId);
    expect(player.played, <String>[merged.segments[1].filePath]);
  });

  group('mergeSegments', () {
    late FakeRecordingsRepository repository;
    late RecordingsController controller;

    Future<void> boot(List<Recording> seed) async {
      repository = FakeRecordingsRepository(appDir, seed: seed);
      controller = RecordingsController(
        repository: repository,
        transcriptionService: const DisabledTranscriptionService(),
        recorder: FakeRecorder(),
        player: FakePlayer(),
      )..autoInstruction = false;
      addTearDown(controller.dispose);
      await controller.initialize();
    }

    Recording byId(String id) =>
        controller.recordings.firstWhere((Recording r) => r.id == id);

    List<int> bytesOf(Recording r) => <int>[
      for (final CaptureSegment s in r.segments)
        File(s.filePath).readAsBytesSync().single,
    ];

    final DateTime day1 = DateTime.utc(2026, 1, 1);
    final DateTime day2 = DateTime.utc(2026, 1, 2);

    test('fragment refs copy only the chosen fragments, in capture order', () async {
      final Recording a = _fragmented(
        appDir, 'a', day1, 3, 10,
        transcript: 'Edited whole A.',
      );
      final Recording b = _fragmented(appDir, 'b', day2, 2, 20);
      await boot(<Recording>[b, a]);
      final Map<String, List<int>> before = <String, List<int>>{
        for (final Recording r in <Recording>[a, b]) r.id: bytesOf(r),
      };

      final String? id = await controller.mergeSegments(<SegmentRef>[
        const SegmentRef('b', 1),
        const SegmentRef('a', 2),
        const SegmentRef('a', 0),
      ]);

      expect(id, isNotNull);
      final Recording merged = byId(id!);
      expect(bytesOf(merged), <int>[10, 12, 21]);
      expect(merged.isMerged, isTrue);
      expect(merged.transcript, 'a0.\n\na2.\n\nb1.');
      expect(bytesOf(byId('a')), before['a']);
      expect(bytesOf(byId('b')), before['b']);
      expect(byId('a').segments, hasLength(3));
      expect(byId('a').mergedInto, id);
      expect(byId('b').mergedInto, id);
      expect(repository.saved.firstWhere((r) => r.id == 'a').mergedInto, id);
      final Set<String> names = merged.segments
          .map((CaptureSegment s) => s.filePath)
          .toSet();
      expect(names, hasLength(3));
    });

    test('a merge refused while recording says why', () async {
      repository = FakeRecordingsRepository(
        appDir,
        seed: <Recording>[
          _fragmented(appDir, 'a', day1, 1, 10),
          _fragmented(appDir, 'b', day2, 1, 20),
        ],
      );
      controller = RecordingsController(
        repository: repository,
        transcriptionService: const DisabledTranscriptionService(),
        recorder: _GrantedRecorder(),
        player: FakePlayer(),
      )..autoInstruction = false;
      addTearDown(controller.dispose);
      await controller.initialize();
      await controller.startRecording();
      expect(controller.isRecording, isTrue);

      final String? id = await controller.mergeSegments(<SegmentRef>[
        const SegmentRef('a'),
        const SegmentRef('b'),
      ]);

      expect(id, isNull);
      expect(controller.error, contains('current recording'));
      expect(controller.recordings.where((Recording r) => r.isMerged), isEmpty);
    });

    test('an accepted triage merge runs through mergeSegments', () async {
      await boot(<Recording>[
        _fragmented(appDir, 'a', day1, 2, 10),
        _fragmented(appDir, 'b', day2, 1, 20),
      ]);
      final RecordingsTriageActions actions = RecordingsTriageActions(
        controller,
      );

      await actions.merge(<String>['b', 'a#1'], closeOriginals: true);

      final Recording merged = controller.recordings.firstWhere(
        (Recording r) => r.isMerged,
      );
      expect(bytesOf(merged), <int>[11, 20]);
      // A whole capture closes; the one a fragment came from stays open.
      expect(byId('b').isProcessedByUser, isTrue);
      expect(byId('a').isProcessedByUser, isFalse);
      expect(byId('a').mergedInto, merged.id);

      await expectLater(
        actions.merge(<String>['b', 'a#9'], closeOriginals: false),
        throwsStateError,
      );
      await expectLater(
        actions.merge(<String>['b', 'a#x'], closeOriginals: false),
        throwsFormatException,
      );
    });

    test('two fragments of one capture make a valid merge', () async {
      await boot(<Recording>[_fragmented(appDir, 'a', day1, 3, 10)]);

      final String? id = await controller.mergeSegments(<SegmentRef>[
        const SegmentRef('a', 1),
        const SegmentRef('a', 2),
      ]);

      expect(id, isNotNull);
      expect(bytesOf(byId(id!)), <int>[11, 12]);
      expect(byId('a').isProcessedByUser, isFalse);
    });

    test('a whole ref wins over a fragment ref of the same capture', () async {
      await boot(<Recording>[
        _fragmented(appDir, 'a', day1, 3, 10),
        _fragmented(appDir, 'b', day2, 1, 20),
      ]);

      final String? id = await controller.mergeSegments(<SegmentRef>[
        const SegmentRef('a', 1),
        const SegmentRef('a'),
        const SegmentRef('b'),
      ]);

      expect(bytesOf(byId(id!)), <int>[10, 11, 12, 20]);
    });

    test('an invalid ref writes nothing', () async {
      await boot(<Recording>[
        _fragmented(appDir, 'a', day1, 2, 10),
        _fragmented(appDir, 'b', day2, 1, 20),
      ]);
      final int saves = repository.saveCalls;
      final Set<String> files = appDir
          .listSync()
          .map((FileSystemEntity e) => e.path)
          .toSet();

      final List<List<SegmentRef>> bad = <List<SegmentRef>>[
        const <SegmentRef>[SegmentRef('a', 0)],
        const <SegmentRef>[SegmentRef('a', 0), SegmentRef('a', 0)],
        const <SegmentRef>[SegmentRef('b'), SegmentRef('b', 0)],
        const <SegmentRef>[SegmentRef('a', 0), SegmentRef('a', 9)],
        const <SegmentRef>[SegmentRef('a'), SegmentRef('missing')],
        const <SegmentRef>[SegmentRef('b', 3), SegmentRef('a', 0)],
      ];
      for (final List<SegmentRef> refs in bad) {
        expect(await controller.mergeSegments(refs), isNull, reason: '$refs');
        expect(controller.error, isNotNull, reason: '$refs');
      }

      expect(repository.saveCalls, saves);
      expect(controller.recordings, hasLength(2));
      expect(byId('a').mergedInto, isNull);
      expect(
        appDir.listSync().map((FileSystemEntity e) => e.path).toSet(),
        files,
      );
    });

    test('closeOriginals closes whole sources only and links all', () async {
      await boot(<Recording>[
        _fragmented(appDir, 'a', day1, 2, 10),
        _fragmented(appDir, 'b', day2, 2, 20),
        _fragmented(appDir, 'c', DateTime.utc(2026, 1, 3), 1, 30),
      ]);

      final String? id = await controller.mergeSegments(
        const <SegmentRef>[
          SegmentRef('a'),
          SegmentRef('b', 1),
          SegmentRef('c'),
        ],
        closeOriginals: true,
      );

      expect(id, isNotNull);
      expect(byId('a').isProcessedByUser, isTrue);
      expect(byId('a').processedAt, isNotNull);
      expect(byId('c').isProcessedByUser, isTrue);
      expect(byId('b').isProcessedByUser, isFalse);
      expect(<String?>[
        byId('a').mergedInto,
        byId('b').mergedInto,
        byId('c').mergedInto,
      ], <String?>[id, id, id]);
      expect(byId(id!).isProcessedByUser, isFalse);
      final Recording persistedA =
          repository.saved.firstWhere((r) => r.id == 'a');
      expect(persistedA.isProcessedByUser, isTrue);
    });

    test('closeOriginals leaves an already done original done', () async {
      final Recording done = _fragmented(appDir, 'a', day1, 1, 10)
          .copyWith(isProcessedByUser: true, processedAt: day1);
      await boot(<Recording>[
        done,
        _fragmented(appDir, 'b', day2, 1, 20),
      ]);

      await controller.mergeRecordings(<String>{'a', 'b'}, closeOriginals: true);

      expect(byId('a').isProcessedByUser, isTrue);
      expect(byId('a').processedAt, day1);
    });

    test('by default originals stay open but linked', () async {
      await boot(<Recording>[
        _fragmented(appDir, 'a', day1, 1, 10),
        _fragmented(appDir, 'b', day2, 1, 20),
      ]);

      final String? id = await controller.mergeRecordings(<String>{'a', 'b'});

      expect(byId('a').isProcessedByUser, isFalse);
      expect(byId('b').isProcessedByUser, isFalse);
      expect(byId('a').mergedInto, id);
      expect(byId('b').mergedInto, id);
    });

    test('the merged row is on disk before processing starts', () async {
      final Recording a = _fragmented(
        appDir, 'a', day1, 2, 10,
        texts: <String?>['Known.', null],
      );
      final Recording b = _fragmented(appDir, 'b', day2, 1, 20);
      bool? persistedFirst;
      repository = FakeRecordingsRepository(appDir, seed: <Recording>[a, b]);
      controller = RecordingsController(
        repository: repository,
        transcriptionService: _ProbeTranscription(() {
          persistedFirst ??= repository.saved.any((Recording r) => r.isMerged);
        }),
        recorder: FakeRecorder(),
        player: FakePlayer(),
      )..autoInstruction = false;
      addTearDown(controller.dispose);
      await controller.initialize();

      final String? id = await controller.mergeSegments(<SegmentRef>[
        const SegmentRef('a', 0),
        const SegmentRef('a', 1),
        const SegmentRef('b', 0),
      ]);
      await controller.waitForProcessing();

      expect(id, isNotNull);
      expect(persistedFirst, isTrue);
      expect(byId(id!).status, RecordingStatus.completed);
    });
  });
}
