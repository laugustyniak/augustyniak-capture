import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';
import 'package:augustyniak_capture/features/recordings/data/inbox_drainer.dart';
import 'package:augustyniak_capture/features/recordings/data/media_picker.dart';
import 'package:augustyniak_capture/features/logs/domain/log_event.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';

/// Repository that keeps the index in memory and points source files at a temp
/// dir — no path_provider, no real recordings.json.
class _FakeRepository extends RecordingsRepository {
  _FakeRepository(this.directory, {this.seed = const <Recording>[]});

  final Directory directory;
  final List<Recording> seed;
  List<Recording> saved = <Recording>[];
  bool failSave = false;

  /// Makes the enqueue step fail: `saveAll` throws once any row carries
  /// `pendingTranscription`. Keyed on status, not call count, because the
  /// unawaited content-hash backfill does its own `saveAll`.
  bool failOnQueued = false;
  int saveCalls = 0;

  /// One entry per `saveAll`: was the newest item's source file already on disk
  /// when the index was written? This is what pins the ordering invariant —
  /// asserting the end state alone cannot tell copy-then-index apart from
  /// index-then-copy.
  final List<bool> sourcePresentAtSave = <bool>[];

  @override
  Future<File> createSourceFile(String id, String extension) async =>
      File(p.join(directory.path, '$id.$extension'));

  @override
  Future<File> createSegmentFile(
    String id,
    int index,
    String extension,
  ) async => File(p.join(directory.path, '$id-$index.$extension'));

  @override
  Future<List<Recording>> loadAll() async => List<Recording>.from(seed);

  @override
  Future<void> saveAll(List<Recording> recordings) async {
    saveCalls++;
    if (failSave) throw const FileSystemException('disk full');
    if (failOnQueued &&
        recordings.any(
          (Recording r) => r.status == RecordingStatus.pendingTranscription,
        )) {
      throw const FileSystemException('disk full');
    }
    if (recordings.isNotEmpty) {
      sourcePresentAtSave.add(File(recordings.first.filePath).existsSync());
    }
    saved = List<Recording>.from(recordings);
  }
}

class _FakePicker implements MediaPicker {
  _FakePicker(this._result);
  final PickedMedia? _result;
  @override
  Future<List<PickedMedia>> pick(CaptureType type) async => <PickedMedia>[
    ?_result,
  ];
}

/// The controller instantiates an AudioPlayer/AudioRecorder unless injected;
/// these no-op stubs keep the test off the platform channels. Only
/// `onPlayerComplete` is used at construction.
class _FakePlayer implements AudioPlayer {
  @override
  Stream<void> get onPlayerComplete => const Stream<void>.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

class _FakeRecorder implements AudioRecorder {
  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

class _CollectingLogSink implements LogSink {
  final List<({String message, LogLevel level, String? recordingId})> events =
      <({String message, LogLevel level, String? recordingId})>[];

  @override
  void log(
    String message, {
    LogLevel level = LogLevel.info,
    String? recordingId,
  }) {
    events.add((message: message, level: level, recordingId: recordingId));
  }
}

RecordingsController buildController(
  RecordingsRepository repo, {
  LogSink logSink = const NoopLogSink(),
}) {
  return RecordingsController(
    logSink: logSink,
    repository: repo,
    transcriptionService: const DisabledTranscriptionService(),
    mediaPicker: _FakePicker(null),
    recorder: _FakeRecorder(),
    player: _FakePlayer(),
  );
}

void main() {
  const String id = '123e4567-e89b-42d3-a456-426614174000';
  late Directory appDir;

  setUp(() {
    appDir = Directory.systemTemp.createTempSync('augustyniak_capture_note_');
  });

  tearDown(() => appDir.deleteSync(recursive: true));

  test('returns true and persists when idle', () async {
    final _FakeRepository repo = _FakeRepository(appDir);
    final RecordingsController controller = buildController(repo);
    await controller.initialize();

    expect(await controller.addTextNote('hello'), isTrue);
    await controller.waitForProcessing();
    expect(repo.saved, hasLength(1));
    expect(controller.isBusy, isFalse);
    controller.dispose();
  });

  test('uses the given id for the row and the source filename', () async {
    final _FakeRepository repo = _FakeRepository(appDir);
    final RecordingsController controller = buildController(repo);
    await controller.initialize();

    expect(await controller.addTextNote('hello', id: id), isTrue);
    await controller.waitForProcessing();
    expect(repo.saved.single.id, id);
    expect(p.basename(repo.saved.single.filePath), '$id.txt');
    controller.dispose();
  });

  test(
    'an id that is already present returns true without a second row',
    () async {
      final _FakeRepository repo = _FakeRepository(appDir);
      final RecordingsController controller = buildController(repo);
      await controller.initialize();

      expect(await controller.addTextNote('hello', id: id), isTrue);
      await controller.waitForProcessing();
      expect(await controller.addTextNote('hello again', id: id), isTrue);
      await controller.waitForProcessing();
      expect(repo.saved, hasLength(1));
      expect(controller.recordings, hasLength(1));
      controller.dispose();
    },
  );

  // AC-1: the note is on disk and indexed; only queuing failed. That is a
  // success for the caller, because a retry on false would save it twice.
  test('AC-1 a persisted note with a failing enqueue returns true', () async {
    final _FakeRepository repo = _FakeRepository(appDir)..failOnQueued = true;
    final _CollectingLogSink log = _CollectingLogSink();
    final RecordingsController controller = buildController(repo, logSink: log);
    await controller.initialize();

    expect(await controller.addTextNote('hello', id: id), isTrue);
    await controller.waitForProcessing();

    expect(repo.saved.single.id, id);
    expect(repo.saved.single.status, RecordingStatus.saved);
    expect(File(p.join(appDir.path, '$id.txt')).existsSync(), isTrue);
    expect(controller.error, contains('could not be queued'));
    expect(
      log.events.where((e) => e.level == LogLevel.error && e.recordingId == id),
      isNotEmpty,
      reason: 'an error-level event must name the recording',
    );
    expect(controller.isBusy, isFalse);
    controller.dispose();
  });

  // AC-1b: the producer retries with the same id after AC-1's failure.
  test('AC-1b a retry with the same id returns true, no duplicate', () async {
    final _FakeRepository repo = _FakeRepository(appDir)..failOnQueued = true;
    final RecordingsController controller = buildController(repo);
    await controller.initialize();

    expect(await controller.addTextNote('hello', id: id), isTrue);
    expect(await controller.addTextNote('hello', id: id), isTrue);
    await controller.waitForProcessing();

    expect(repo.saved, hasLength(1));
    expect(controller.recordings, hasLength(1));
    controller.dispose();
  });

  // AC-1c: the append path enqueues inside `_attachSegment`.
  test(
    'AC-1c a persisted fragment with a failing enqueue returns true',
    () async {
      final File first = File(p.join(appDir.path, 'abc.txt'))
        ..writeAsStringSync('first fragment');
      final Recording seedRow = Recording(
        id: 'abc',
        filePath: first.path,
        createdAt: DateTime.utc(2026, 8, 28),
        durationMs: 0,
        sizeBytes: 14,
        status: RecordingStatus.completed,
        type: CaptureType.text,
        transcript: 'first fragment',
        contentHash: 'a' * 64,
      );
      final _FakeRepository repo = _FakeRepository(
        appDir,
        seed: <Recording>[seedRow],
      )..failOnQueued = true;
      final _CollectingLogSink log = _CollectingLogSink();
      final RecordingsController controller = buildController(
        repo,
        logSink: log,
      );
      await controller.initialize();

      expect(await controller.addTextNote('more', appendTo: 'abc'), isTrue);
      await controller.waitForProcessing();

      expect(repo.saved.single.segments, hasLength(2));
      expect(File(p.join(appDir.path, 'abc-1.txt')).existsSync(), isTrue);
      expect(controller.error, contains('could not be queued'));
      expect(
        log.events.where(
          (e) => e.level == LogLevel.error && e.recordingId == 'abc',
        ),
        isNotEmpty,
      );
      expect(controller.isBusy, isFalse);
      controller.dispose();
    },
  );

  test('empty body returns false and writes nothing', () async {
    final _FakeRepository repo = _FakeRepository(appDir);
    final RecordingsController controller = buildController(repo);
    await controller.initialize();

    expect(await controller.addTextNote('   ', id: id), isFalse);
    expect(repo.saved, isEmpty);
    controller.dispose();
  });

  test('a failing index write returns false', () async {
    final _FakeRepository repo = _FakeRepository(appDir)..failSave = true;
    final RecordingsController controller = buildController(repo);
    await controller.initialize();

    expect(await controller.addTextNote('hello', id: id), isFalse);
    expect(controller.isBusy, isFalse);
    controller.dispose();
  });

  test('returns false while another capture holds the busy lock', () async {
    final _FakeRepository repo = _FakeRepository(appDir);
    final RecordingsController controller = buildController(repo);
    await controller.initialize();

    final Future<bool> first = controller.addTextNote('one');
    final bool second = await controller.addTextNote('two', id: id);
    expect(second, isFalse);
    expect(await first, isTrue);
    await controller.waitForProcessing();
    expect(repo.saved, hasLength(1));
    controller.dispose();
  });

  test('before initialize it returns false and never calls saveAll', () async {
    final _FakeRepository repo = _FakeRepository(appDir);
    final RecordingsController controller = buildController(repo);

    expect(controller.isInitialized, isFalse);
    expect(await controller.addTextNote('hello', id: id), isFalse);
    expect(controller.error, isNotNull);
    expect(repo.saveCalls, 0);
    controller.dispose();
  });

  test('the pre-load refusal notifies listeners and sets an error', () async {
    final _FakeRepository repo = _FakeRepository(appDir);
    final RecordingsController controller = buildController(repo);
    int notified = 0;
    controller.addListener(() => notified++);

    expect(await controller.addTextNote('hello'), isFalse);
    expect(controller.error, contains('still loading'));
    expect(notified, 1);
    expect(repo.saveCalls, 0);
    controller.dispose();
  });

  test(
    'a drainer driven by a pre-load controller keeps the inbox file',
    () async {
      final _FakeRepository repo = _FakeRepository(appDir);
      final RecordingsController controller = buildController(repo);
      final Directory inbox = Directory(p.join(appDir.path, 'inbox'))
        ..createSync();
      final File note = File(p.join(inbox.path, '$id.txt'))
        ..writeAsStringSync('hello');

      final int n = await InboxDrainer(
        inbox: inbox,
        ingest: (String i, String b) => controller.addTextNote(b, id: i),
        logSink: const NoopLogSink(),
      ).drain();
      expect(n, 0);
      expect(note.existsSync(), isTrue);
      expect(repo.saveCalls, 0);
      controller.dispose();
    },
  );

  test('appendTo together with id is rejected', () async {
    final _FakeRepository repo = _FakeRepository(appDir);
    final RecordingsController controller = buildController(repo);
    await controller.initialize();

    expect(
      () => controller.addTextNote('x', appendTo: 'a', id: id),
      throwsArgumentError,
    );
    controller.dispose();
  });
}
