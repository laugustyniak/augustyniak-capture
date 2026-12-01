import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:augustyniak_capture/core/database/app_database.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_context.dart';
import 'package:augustyniak_capture/features/enrichment/domain/instruction_writer.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/data/source_content_hasher.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_segment.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';

import 'support/harness.dart';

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
}
