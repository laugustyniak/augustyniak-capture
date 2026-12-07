import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';
import 'package:augustyniak_capture/features/logs/domain/log_event.dart';
import 'package:augustyniak_capture/features/recordings/data/media_picker.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/upload_grouping.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';

import 'support/harness.dart';

/// #512: an enqueue failure after the durable save, at the three capture sites
/// that still awaited `_enqueueProcessing` directly. The capture is on disk and
/// indexed, so it must not be reported as a failed save or a failed import.

/// `saveAll` throws once any row carries `pendingTranscription` — the enqueue
/// step. Keyed on status, not call count, because the unawaited content-hash
/// backfill does its own `saveAll`.
class _FailOnQueuedRepository extends FakeRecordingsRepository {
  _FailOnQueuedRepository(super.directory);

  @override
  Future<File> createSegmentFile(
    String id,
    int index,
    String extension,
  ) async => File(p.join(directory.path, '$id-$index.$extension'));

  @override
  Future<void> saveAll(List<Recording> recordings) async {
    if (recordings.any(
      (Recording r) => r.status == RecordingStatus.pendingTranscription,
    )) {
      throw const FileSystemException('disk full');
    }
    await super.saveAll(recordings);
  }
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

class _MultiPicker implements MediaPicker {
  _MultiPicker(this.files);
  final List<File> files;
  @override
  Future<List<PickedMedia>> pick(CaptureType type) async =>
      files.map((File f) => PickedMedia(file: f)).toList();
}

class _WritingRecorder implements AudioRecorder {
  @override
  Future<bool> hasPermission({bool request = true}) async => true;

  String? _path;

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    _path = path;
    File(path).writeAsStringSync('audio');
  }

  @override
  Future<String?> stop() async => _path;

  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

void main() {
  late Directory appDir;
  late Directory inbox;

  setUp(() {
    appDir = Directory.systemTemp.createTempSync('enqueue_after_persist_');
    inbox = Directory(p.join(appDir.path, 'src'))..createSync();
  });
  tearDown(() {
    if (appDir.existsSync()) appDir.deleteSync(recursive: true);
  });

  File source(String name) =>
      File(p.join(inbox.path, name))..writeAsStringSync('AAC-BYTES');

  RecordingsController build(
    _FailOnQueuedRepository repo,
    _CollectingLogSink log, {
    MediaPicker? picker,
    AudioRecorder? recorder,
  }) {
    final RecordingsController controller = RecordingsController(
      logSink: log,
      repository: repo,
      transcriptionService: const DisabledTranscriptionService(),
      mediaPicker: picker ?? FakePicker(),
      recorder: recorder ?? FakeRecorder(),
      player: FakePlayer(),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  void expectPersistedButUnqueued(
    _FailOnQueuedRepository repo,
    RecordingsController controller,
    _CollectingLogSink log,
  ) {
    expect(repo.saved, hasLength(1));
    expect(repo.saved.single.status, RecordingStatus.saved);
    expect(File(repo.saved.single.filePath).existsSync(), isTrue);
    expect(controller.error, contains('could not be queued'));
    expect(
      log.events.where(
        (e) =>
            e.level == LogLevel.error && e.recordingId == repo.saved.single.id,
      ),
      isNotEmpty,
      reason: 'an error-level event must name the recording',
    );
    expect(
      log.events.where(
        (e) =>
            e.message.startsWith('Failed to save recording') ||
            e.message.startsWith('Failed to import'),
      ),
      isEmpty,
      reason: 'the capture is persisted; it is not a failed save or import',
    );
    expect(controller.isBusy, isFalse);
  }

  test('AC-1 stopRecording keeps a take whose enqueue fails', () async {
    final _FailOnQueuedRepository repo = _FailOnQueuedRepository(appDir);
    final _CollectingLogSink log = _CollectingLogSink();
    final RecordingsController controller = build(
      repo,
      log,
      recorder: _WritingRecorder(),
    );
    await controller.initialize();
    await controller.startRecording();
    await controller.stopRecording();
    await controller.waitForProcessing();

    expectPersistedButUnqueued(repo, controller, log);
  });

  test('AC-1b addUpload (separate) keeps a file whose enqueue fails', () async {
    final _FailOnQueuedRepository repo = _FailOnQueuedRepository(appDir);
    final _CollectingLogSink log = _CollectingLogSink();
    final RecordingsController controller = build(
      repo,
      log,
      picker: _MultiPicker(<File>[source('a.m4a')]),
    );
    await controller.initialize();
    await controller.addUpload(CaptureType.audioRecording);
    await controller.waitForProcessing();

    expectPersistedButUnqueued(repo, controller, log);
  });

  test('AC-1c addUpload (single) keeps files whose enqueue fails', () async {
    final _FailOnQueuedRepository repo = _FailOnQueuedRepository(appDir);
    final _CollectingLogSink log = _CollectingLogSink();
    final RecordingsController controller = build(
      repo,
      log,
      picker: _MultiPicker(<File>[source('a.m4a'), source('b.m4a')]),
    );
    await controller.initialize();
    await controller.addUpload(
      CaptureType.audioRecording,
      chooseGrouping: (int n) async => UploadGrouping.single,
    );
    await controller.waitForProcessing();

    expect(repo.saved.single.segments, hasLength(2));
    expectPersistedButUnqueued(repo, controller, log);
  });
}
