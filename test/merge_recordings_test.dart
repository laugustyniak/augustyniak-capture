import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_context.dart';
import 'package:augustyniak_capture/features/enrichment/domain/instruction_writer.dart';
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

  @override
  Future<String> writeInstruction(
    String text, {
    EnrichmentContext context = EnrichmentContext.none,
    String glossary = '',
  }) async {
    received = text;
    return 'Combined instruction';
  }
}

class _Transcription implements TranscriptionService {
  const _Transcription(this.text);

  final String text;

  @override
  Future<String> transcribe(File audioFile) async => text;
}

Future<void> _settleUntil(bool Function() condition) async {
  for (int attempt = 0; attempt < 50 && !condition(); attempt++) {
    await Future<void>.delayed(Duration.zero);
  }
}

String _hash(String character) => List<String>.filled(64, character).join();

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
            text: 'First raw.',
          ),
          CaptureSegment(
            index: 1,
            filePath: older1.path,
            type: CaptureType.audioRecording,
            createdAt: DateTime.utc(2026, 1, 1, 0, 1),
            durationMs: 2000,
            sizeBytes: 1,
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
