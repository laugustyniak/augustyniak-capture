import 'dart:async';
import 'dart:io';

import 'package:augustyniak_capture/features/enrichment/domain/enrichment_context.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_result.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_service.dart';
import 'package:augustyniak_capture/features/logs/domain/log_event.dart';
import 'package:augustyniak_capture/features/processing/domain/processor.dart';
import 'package:augustyniak_capture/features/processing/domain/processor_registry.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/data/wav_stream_writer.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_segment.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:augustyniak_capture/features/transcription/domain/live_transcription.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';

/// Keeps the index in memory and notes, at every save, what was on disk then,
/// which is how the persist-before-process order is observed.
class _Repo extends RecordingsRepository {
  _Repo(this._dir);
  final Directory _dir;
  final List<({RecordingStatus status, int bytes})> saves =
      <({RecordingStatus status, int bytes})>[];

  @override
  Future<Directory> recordingsDirectory() async => _dir;
  @override
  Future<List<Recording>> loadAll() async => <Recording>[];
  @override
  Future<void> saveAll(List<Recording> recordings) async {
    for (final Recording r in recordings) {
      final File f = File(r.filePath);
      saves.add((
        status: r.status,
        bytes: f.existsSync() ? f.lengthSync() : -1,
      ));
    }
  }
}

class _Logs implements LogSink {
  final List<({LogLevel level, String message})> lines =
      <({LogLevel level, String message})>[];

  @override
  void log(
    String message, {
    LogLevel level = LogLevel.info,
    String? recordingId,
  }) => lines.add((level: level, message: message));

  Iterable<String> warnings() =>
      lines.where((l) => l.level == LogLevel.warn).map((l) => l.message);
}

class _Recorder implements AudioRecorder {
  /// While set, cancelling the PCM subscription does not finish: the take's
  /// teardown is then still in flight, as it is on a slow platform stream.
  Completer<void>? cancelGate;
  late final StreamController<Uint8List> pcm = StreamController<Uint8List>(
    onCancel: () => cancelGate?.future,
  );
  int startCalls = 0;
  int streamCalls = 0;
  Object? streamError;
  Object? startError;
  String? path;

  @override
  Future<bool> hasPermission({bool request = true}) async => true;

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    startCalls++;
    if (startError != null) throw startError!;
    File(path).writeAsStringSync('m4a bytes', flush: true);
    this.path = path;
  }

  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    streamCalls++;
    if (streamError != null) throw streamError!;
    return pcm.stream;
  }

  @override
  Future<String?> stop() async {
    if (pcm.hasListener && !pcm.isClosed) await pcm.close();
    return path;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

class _Session implements LiveTranscriptionSession {
  final StreamController<LiveTranscript> _updates =
      StreamController<LiveTranscript>.broadcast();
  final Completer<String> result = Completer<String>();
  Object? addAudioError;
  int chunks = 0;
  bool finishCalled = false;
  bool cancelled = false;

  @override
  Stream<LiveTranscript> get updates => _updates.stream;
  void emit(LiveTranscript t) => _updates.add(t);

  @override
  void addAudio(Uint8List pcm16le) {
    chunks++;
    if (addAudioError != null) throw addAudioError!;
  }

  @override
  Future<String> finish() {
    finishCalled = true;
    return result.future;
  }

  @override
  Future<void> cancel() async => cancelled = true;
}

class _Service implements LiveTranscriptionService {
  _Service(this.session);
  final _Session session;
  int starts = 0;

  @override
  bool get isAvailable => true;
  @override
  int get sampleRate => 16000;
  @override
  String get usageProvider => '';
  @override
  String get usageModel => '';
  @override
  LiveTranscriptionSession start() {
    starts++;
    return session;
  }
}

/// A file that refuses audio chunks (3200 bytes) after [okWrites] of them;
/// the header and its size patch always go through.
class _FailingRaf implements RandomAccessFile {
  _FailingRaf(this._real, this.okWrites);
  final RandomAccessFile _real;
  int okWrites;
  int attempts = 0;

  @override
  Future<RandomAccessFile> writeFrom(
    List<int> buffer, [
    int start = 0,
    int? end,
  ]) {
    if (buffer.length != 3200) return _real.writeFrom(buffer, start, end);
    attempts++;
    if (okWrites-- <= 0) {
      return Future<RandomAccessFile>.error(
        const FileSystemException('disk full'),
      );
    }
    return _real.writeFrom(buffer, start, end);
  }

  @override
  Future<RandomAccessFile> flush() => _real.flush();
  @override
  Future<RandomAccessFile> setPosition(int position) =>
      _real.setPosition(position);
  @override
  Future<RandomAccessFile> truncate(int length) => _real.truncate(length);
  @override
  Future<void> close() => _real.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Batch processor that fails while [failures] > 0.
class _BatchProcessor implements Processor {
  int calls = 0;
  int failures = 0;
  @override
  Future<String> process(CaptureSegment segment) async {
    calls++;
    if (failures > 0) {
      failures--;
      throw Exception('provider down');
    }
    return 'batch text';
  }
}

/// Holds the scan result back after the directory was read, so a capture can
/// be persisted between the scan and the controller acting on it.
class _SlowScanRepo extends _Repo {
  _SlowScanRepo(super.dir);
  Completer<void>? hold;
  Completer<void> scanned = Completer<void>();

  @override
  Future<List<Recording>> findOrphans(List<Recording> indexed) async {
    final List<Recording> found = await super.findOrphans(indexed);
    if (!scanned.isCompleted) scanned.complete();
    if (hold != null) await hold!.future;
    return found;
  }
}

class _Enrichment implements EnrichmentService {
  int calls = 0;
  String? lastText;
  @override
  Future<EnrichmentResult> enrich(
    String text, {
    EnrichmentContext context = EnrichmentContext.none,
  }) async {
    calls++;
    lastText = text;
    return const EnrichmentResult(
      title: 'Titled',
      category: CaptureCategory.capture,
    );
  }
}

Uint8List _pcm(int n) => Uint8List.fromList(List<int>.filled(n, 1));

Future<void> _until(bool Function() ok) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!ok()) {
    if (watch.elapsed > const Duration(seconds: 10)) {
      throw TimeoutException('condition never became true');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

const String _truncatedPrefix = 'Audio truncated at ~0 s';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final String name in <String>[
    'com.llfbandit.record/messages',
    'xyz.luan/audioplayers',
    'xyz.luan/audioplayers.global',
  ]) {
    messenger.setMockMethodCallHandler(
      MethodChannel(name),
      (MethodCall call) async => null,
    );
  }

  late Directory dir;
  late _Repo repo;
  late _Recorder recorder;
  late _Session session;
  late _Service service;
  late _BatchProcessor batch;
  late _Logs logs;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('live-followups');
    repo = _Repo(dir);
    recorder = _Recorder();
    session = _Session();
    service = _Service(session);
    batch = _BatchProcessor();
    logs = _Logs();
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  RecordingsController build({
    LiveTranscriptionService? live,
    _Repo? repository,
  }) {
    return RecordingsController(
      repository: repository ?? repo,
      transcriptionService: const DisabledTranscriptionService(),
      recorder: recorder,
      logSink: logs,
      enrichmentService: _Enrichment(),
      liveTranscription: live == null ? null : () => live,
      liveResultTimeout: const Duration(seconds: 5),
      liveWavOpener: (File file, {required int sampleRate}) async {
        final _FailingRaf raf = _FailingRaf(
          await file.open(mode: FileMode.write),
          2,
        );
        await raf.writeFrom(Uint8List(WavStreamWriter.headerBytes));
        return WavStreamWriter.forTesting(file, raf);
      },
      processorRegistry: ProcessorRegistry(<CaptureType, Processor>{
        CaptureType.audioRecording: batch,
      }),
    );
  }

  /// A live take whose WAV write fails after two chunks (a truncated prefix).
  Future<String> truncatedTake(RecordingsController c) async {
    await c.initialize();
    await c.startRecording();
    for (int i = 0; i < 4; i++) {
      recorder.pcm.add(_pcm(3200));
    }
    await _until(() => session.chunks == 4);
    await c.stopRecording();
    return c.recordings.first.id;
  }

  Recording reusedRow(String id) {
    final File file = File(p.join(dir.path, '$id.m4a'))
      ..writeAsStringSync('synced bytes');
    return Recording(
      id: id,
      filePath: file.path,
      createdAt: DateTime.utc(2026, 12, 4),
      durationMs: 1000,
      sizeBytes: 12,
      status: RecordingStatus.saved,
      type: CaptureType.audioRecording,
      contentHash: 'a' * 64,
    );
  }

  /// A new capture that reuses [id] and is processed by the batch processor.
  Future<String?> reuse(RecordingsController c, String id) async {
    await c.applySyncedRecordings(<Recording>[reusedRow(id)]);
    await c.retryTranscription(id);
    await c.waitForProcessing();
    final Recording row = c.recordings.firstWhere((r) => r.id == id);
    expect(row.status, RecordingStatus.completed);
    return row.error;
  }

  group('recoverOrphans', () {
    test(
      'AC-5 recoverOrphans ignores the file of the take being recorded',
      () async {
        final RecordingsController c = build();
        await c.initialize();
        await c.startRecording();
        expect(
          File(recorder.path!).existsSync(),
          isTrue,
          reason: 'the encoder has the take file on disk with bytes in it',
        );

        await c.recoverOrphans();

        expect(c.recordings, isEmpty, reason: 'the live take is not an orphan');
        await c.stopRecording();
        await c.waitForProcessing();
        expect(c.recordings, hasLength(1));
        expect(batch.calls, 1, reason: 'transcribed once, not once per row');
        c.dispose();
      },
    );

    test(
      'AC-5 recoverOrphans does not re-add a capture persisted while it was scanning',
      () async {
        final _SlowScanRepo slow = _SlowScanRepo(dir)..hold = Completer<void>();
        final RecordingsController c = build(repository: slow);
        await c.initialize();
        await c.startRecording();

        final Future<void> recovery = c.recoverOrphans();
        await slow.scanned.future; // directory read, result held back
        await c.stopRecording(); // the take is persisted under the same id
        expect(c.recordings, hasLength(1));
        slow.hold!.complete();
        await recovery;
        await c.waitForProcessing();

        expect(
          c.recordings,
          hasLength(1),
          reason: 'no duplicate row for the take',
        );
        expect(batch.calls, 1);
        c.dispose();
      },
    );
  });

  group('truncation warning', () {
    test(
      'AC-4 retrying a completed truncated capture keeps the truncation warning',
      () async {
        final RecordingsController c = build(live: service);
        final String id = await truncatedTake(c);
        session.result.complete('live text');
        await c.waitForProcessing();
        expect(c.recordings.single.error, startsWith(_truncatedPrefix));

        await c.retryTranscription(id);
        await c.waitForProcessing();

        final Recording item = c.recordings.single;
        expect(item.status, RecordingStatus.completed);
        expect(item.error, startsWith(_truncatedPrefix));
        c.dispose();
      },
    );

    test(
      'AC-4 appending to a truncated capture keeps the truncation warning',
      () async {
        final RecordingsController c = build(live: service);
        final String id = await truncatedTake(c);
        session.result.complete('live text');
        await c.waitForProcessing();
        expect(c.recordings.single.error, startsWith(_truncatedPrefix));

        await c.startRecording(appendTo: id);
        await c.stopRecording();
        await c.waitForProcessing();

        final Recording item = c.recordings.single;
        expect(item.segments, hasLength(2));
        expect(item.status, RecordingStatus.completed);
        expect(item.error, startsWith(_truncatedPrefix));
        c.dispose();
      },
    );

    test(
      'AC-3 a failed then retried truncated take still shows the warning',
      () async {
        batch.failures = 1;
        final RecordingsController c = build(live: service);
        final String id = await truncatedTake(c);
        session.result.completeError(const LiveTranscriptionIncomplete());
        await c.waitForProcessing();
        expect(c.recordings.single.status, RecordingStatus.failed);

        await c.retryTranscription(id);
        await c.waitForProcessing();

        final Recording item = c.recordings.single;
        expect(item.status, RecordingStatus.completed);
        expect(item.error, startsWith(_truncatedPrefix));
        c.dispose();
      },
    );

    test('AC-3 deleting a capture forgets its truncation entry', () async {
      // Failed, not completed: the entry is still held for the retry.
      batch.failures = 1;
      final RecordingsController c = build(live: service);
      final String id = await truncatedTake(c);
      session.result.completeError(const LiveTranscriptionIncomplete());
      await c.waitForProcessing();
      expect(c.recordings.single.status, RecordingStatus.failed);

      await c.deleteRecording(id);
      expect(c.recordings, isEmpty);

      expect(
        await reuse(c, id),
        isNull,
        reason: 'a later capture with the same id inherits no warning',
      );
      c.dispose();
    });

    test(
      'AC-3 deleting a completed truncated capture forgets its entry too',
      () async {
        final RecordingsController c = build(live: service);
        final String id = await truncatedTake(c);
        session.result.complete('live text');
        await c.waitForProcessing();
        expect(c.recordings.single.error, startsWith(_truncatedPrefix));

        await c.deleteRecording(id);
        expect(c.recordings, isEmpty);

        expect(await reuse(c, id), isNull);
        c.dispose();
      },
    );
  });

  group('audio stream errors', () {
    /// A take with [errors] errors on the PCM stream and one good chunk.
    Future<void> takeWithStreamErrors(
      RecordingsController c,
      int errors,
    ) async {
      await c.initialize();
      await c.startRecording();
      recorder.pcm.add(_pcm(3200));
      for (int i = 0; i < errors; i++) {
        recorder.pcm.addError(StateError('stream hiccup $i'));
      }
      recorder.pcm.add(_pcm(3200));
      await _until(() => session.chunks == 2);
      await c.stopRecording();
    }

    test('AC-1 a stream error is counted and reported at stop', () async {
      final RecordingsController c = build(live: service);
      await takeWithStreamErrors(c, 2);
      session.result.complete('live text');
      await c.waitForProcessing();

      final List<String> errorLines = logs.lines
          .where((l) => l.level == LogLevel.error)
          .map((l) => l.message)
          .where((m) => m.contains('audio stream error'))
          .toList();
      expect(errorLines, hasLength(1), reason: 'one error-level line at stop');
      expect(errorLines.single, contains('2'), reason: 'the count');
      expect(errorLines.single, contains('gaps'));
      final Recording item = c.recordings.single;
      expect(batch.calls, 0);
      expect(item.transcript, 'live text');
      expect(item.error, isNull, reason: 'live text used: log only');
      c.dispose();
    });

    test(
      'AC-1 batch fallback after a stream error sets a gap warning',
      () async {
        final RecordingsController c = build(live: service);
        await takeWithStreamErrors(c, 1);
        session.result.completeError(const LiveTranscriptionIncomplete());
        await c.waitForProcessing();

        final Recording item = c.recordings.single;
        expect(batch.calls, 1);
        expect(item.status, RecordingStatus.completed);
        expect(item.error, contains('gap'));
        c.dispose();
      },
    );
  });
}
