import 'dart:async';
import 'dart:io';

import 'package:augustyniak_capture/features/costs/domain/price_book.dart';
import 'package:augustyniak_capture/features/costs/domain/usage_event.dart';
import 'package:augustyniak_capture/features/costs/domain/usage_parsing.dart';
import 'package:augustyniak_capture/features/costs/domain/usage_sink.dart';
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
  _Repo(this._dir, [this.seed = const <Recording>[]]);
  final Directory _dir;
  final List<Recording> seed;
  final List<({RecordingStatus status, int bytes})> saves =
      <({RecordingStatus status, int bytes})>[];

  @override
  Future<Directory> recordingsDirectory() async => _dir;
  @override
  Future<List<Recording>> loadAll() async => seed;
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

  Iterable<String> warnings() => lines
      .where((l) => l.level == LogLevel.warn)
      .map((l) => l.message);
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
  String get usageProvider => 'api.deepgram.com';
  @override
  String get usageModel => 'nova-3';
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

/// `startStream` answers only when the test lets it.
class _GatedRecorder extends _Recorder {
  final Completer<void> _gate = Completer<void>();
  void release() => _gate.complete();

  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    streamCalls++;
    await _gate.future;
    return pcm.stream;
  }
}

/// Records the order of `start`/`stop` calls around a gated `startStream`.
class _OrderedGatedRecorder extends _GatedRecorder {
  final List<String> calls = <String>[];

  @override
  Future<void> start(RecordConfig config, {required String path}) {
    calls.add('start');
    return super.start(config, path: path);
  }

  @override
  Future<String?> stop() {
    calls.add('stop');
    return super.stop();
  }
}

/// Identity can change after a take starts, as a Models-tab edit would.
class _MutableService extends _Service {
  _MutableService(super.session);
  String provider = 'api.deepgram.com';
  String model = 'nova-3';

  @override
  String get usageProvider => provider;
  @override
  String get usageModel => model;
}

/// Notes every sink call in order; [failing] makes each one throw.
class _Sink implements UsageSink {
  _Sink({this.failing = false});
  final bool failing;
  final List<String> calls = <String>[];
  final List<
    ({
      String? captureId,
      UsageStage? stage,
      String provider,
      String model,
      double? audioSeconds,
    })
  >
  records = [];
  String? _id;
  UsageStage? _stage;

  @override
  void beginJob(
    String captureId,
    UsageStage stage, {
    double? fallbackAudioSeconds,
  }) {
    calls.add('begin');
    _id = captureId;
    _stage = stage;
  }

  @override
  void endJob() => calls.add('end');

  @override
  void record({
    required String provider,
    required String model,
    required MeasuredUsage usage,
  }) {
    calls.add('record');
    if (failing) throw StateError('sink down');
    records.add((
      captureId: _id,
      stage: _stage,
      provider: provider,
      model: model,
      audioSeconds: usage.audioSeconds,
    ));
  }
}

class _BatchProcessor implements Processor {
  int calls = 0;
  @override
  Future<String> process(CaptureSegment segment) async {
    calls++;
    return 'batch text';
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
  late _Enrichment enrichment;
  late _Logs logs;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('live-dictation');
    repo = _Repo(dir);
    recorder = _Recorder();
    session = _Session();
    service = _Service(session);
    batch = _BatchProcessor();
    enrichment = _Enrichment();
    logs = _Logs();
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  RecordingsController build({
    LiveTranscriptionService? live,
    Duration recorderTimeout = const Duration(seconds: 8),
    Duration liveResultTimeout = const Duration(seconds: 5),
    _Repo? repository,
    UsageSink usageSink = const NoopUsageSink(),
    Future<WavStreamWriter> Function(File, {required int sampleRate})? opener,
  }) {
    return RecordingsController(
      repository: repository ?? repo,
      transcriptionService: const DisabledTranscriptionService(),
      recorder: recorder,
      logSink: logs,
      usageSink: usageSink,
      enrichmentService: enrichment,
      liveTranscription: live == null ? null : () => live,
      liveResultTimeout: liveResultTimeout,
      recorderTimeout: recorderTimeout,
      liveWavOpener: opener,
      processorRegistry: ProcessorRegistry(<CaptureType, Processor>{
        CaptureType.audioRecording: batch,
      }),
    );
  }

  /// Records a short live take and stops it, leaving processing to the caller.
  Future<void> recordLiveTake(RecordingsController c) async {
    await c.initialize();
    await c.startRecording();
    expect(c.isRecording, isTrue);
    recorder.pcm.add(_pcm(3200));
    await _until(() => session.chunks == 1);
    await c.stopRecording();
  }

  group('a live take', () {
    test(
      'persists the WAV before any status change and uses the live text',
      () async {
        final RecordingsController c = build(live: service);
        await recordLiveTake(c);
        session.result.complete('live text');
        await c.waitForProcessing();

        expect(repo.saves.first.status, RecordingStatus.saved);
        expect(
          repo.saves.first.bytes,
          greaterThan(44),
          reason: 'the WAV is on disk and holds audio before the first save',
        );
        final Recording item = c.recordings.single;
        expect(p.extension(item.filePath), '.wav');
        expect(item.status, RecordingStatus.completed);
        expect(item.transcript, 'live text');
        expect(batch.calls, 0, reason: 'the processor is skipped');
        expect(enrichment.calls, 1);
        expect(enrichment.lastText, 'live text');
        expect(session.finishCalled, isTrue);
        c.dispose();
      },
    );

    test(
      'a truncated WAV with no usable live text ends completed but flagged',
      () async {
        final RecordingsController c = build(
          live: service,
          opener: (File file, {required int sampleRate}) async {
            final _FailingRaf raf = _FailingRaf(
              await file.open(mode: FileMode.write),
              2,
            );
            await raf.writeFrom(Uint8List(WavStreamWriter.headerBytes));
            return WavStreamWriter.forTesting(file, raf);
          },
        );
        await c.initialize();
        await c.startRecording();
        for (int i = 0; i < 4; i++) {
          recorder.pcm.add(_pcm(3200));
        }
        await _until(() => session.chunks == 4);
        await c.stopRecording();
        session.result.completeError(const LiveTranscriptionIncomplete());
        await c.waitForProcessing();

        final Recording item = c.recordings.single;
        expect(batch.calls, 1);
        expect(item.transcript, 'batch text', reason: 'the prefix is kept');
        expect(item.status, RecordingStatus.completed);
        expect(
          item.error,
          'Audio truncated at ~0 s (disk write failed); the transcript '
          'covers only the saved part.',
        );
        c.dispose();
      },
    );

    test(
      'a failed WAV write truncates the file, keeps live text and logs it',
      () async {
        late _FailingRaf raf;
        final RecordingsController c = build(
          live: service,
          opener: (File file, {required int sampleRate}) async {
            raf = _FailingRaf(await file.open(mode: FileMode.write), 2);
            // Two good chunks; the third write fails.
            await raf.writeFrom(Uint8List(WavStreamWriter.headerBytes));
            return WavStreamWriter.forTesting(file, raf);
          },
        );
        await c.initialize();
        await c.startRecording();
        for (int i = 0; i < 4; i++) {
          recorder.pcm.add(_pcm(3200));
        }
        await _until(() => session.chunks == 4);
        await c.stopRecording();
        session.result.complete('live text');
        await c.waitForProcessing();

        final Recording item = c.recordings.single;
        expect(
          File(item.filePath).lengthSync(),
          44 + 2 * 3200,
          reason: 'a contiguous prefix: nothing after the hole',
        );
        expect(raf.attempts, 3, reason: '2 chunks, 1 failure, no more');
        expect(item.transcript, 'live text');
        expect(batch.calls, 0);
        expect(
          item.error,
          'Audio truncated at ~0 s (disk write failed); the transcript is '
          'complete but the audio covers only the saved part.',
        );
        expect(
          logs.lines.any(
            (l) =>
                l.level == LogLevel.error && l.message.contains('truncated at'),
          ),
          isTrue,
        );
        c.dispose();
      },
    );

    test('disposing while the live result is awaited cancels the session', () async {
      final RecordingsController c = build(live: service);
      await recordLiveTake(c);
      await _until(
        () => c.recordings.single.status == RecordingStatus.transcribing,
      );
      c.dispose();
      expect(session.cancelled, isTrue);
    });

    test('a sync-applied delete while the live result is awaited cancels the session', () async {
      final RecordingsController c = build(live: service);
      await recordLiveTake(c);
      final String id = c.recordings.single.id;
      await _until(
        () => c.recordings.single.status == RecordingStatus.transcribing,
      );
      await c.applySyncedRecordingDelete(id, hold: false);
      expect(session.cancelled, isTrue);
      c.dispose();
    });

    test('a second start while the first is still starting is ignored', () async {
      final _GatedRecorder gated = _GatedRecorder();
      recorder = gated;
      final RecordingsController c = build(live: service);
      await c.initialize();
      final Future<void> first = c.startRecording();
      await _until(() => gated.streamCalls == 1);
      final Future<void> second = c.startRecording();
      gated.release();
      await Future.wait(<Future<void>>[first, second]);

      expect(service.starts, 1);
      expect(gated.streamCalls, 1);
      expect(c.isRecording, isTrue);
      await c.stopRecording();
      c.dispose();
    });

    test('a late session update after dispose does not touch the ticker', () async {
      recorder.cancelGate = Completer<void>();
      final RecordingsController c = build(live: service);
      await c.initialize();
      await c.startRecording();
      final List<Object> uncaught = <Object>[];
      await runZonedGuarded(() async {
        c.dispose();
        session.emit(const LiveTranscript(committed: 'late'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }, (Object e, StackTrace _) => uncaught.add(e));
      expect(uncaught, isEmpty);
      recorder.cancelGate!.complete();
    });

    test('empty live text falls back to the batch processor', () async {
      final RecordingsController c = build(live: service);
      await recordLiveTake(c);
      session.result.complete('   ');
      await c.waitForProcessing();

      expect(batch.calls, 1);
      expect(c.recordings.single.transcript, 'batch text');
      expect(c.recordings.single.status, RecordingStatus.completed);
      c.dispose();
    });

    test('an incomplete finish falls back and keeps the recording', () async {
      final RecordingsController c = build(live: service);
      await recordLiveTake(c);
      session.result.completeError(const LiveTranscriptionIncomplete());
      await c.waitForProcessing();

      expect(batch.calls, 1);
      final Recording item = c.recordings.single;
      expect(item.transcript, 'batch text');
      expect(File(item.filePath).existsSync(), isTrue);
      c.dispose();
    });

    test('any other finish error falls back too', () async {
      final RecordingsController c = build(live: service);
      await recordLiveTake(c);
      session.result.completeError(StateError('boom'));
      await c.waitForProcessing();

      expect(batch.calls, 1);
      expect(c.recordings.single.transcript, 'batch text');
      c.dispose();
    });

    test('a finish that never answers times out into the batch path', () async {
      final RecordingsController c = build(
        live: service,
        liveResultTimeout: const Duration(milliseconds: 50),
      );
      await recordLiveTake(c);
      // `session.result` is never completed.
      await c.waitForProcessing();

      expect(batch.calls, 1);
      expect(c.recordings.single.status, RecordingStatus.completed);
      expect(c.recordings.single.transcript, 'batch text');
      expect(session.cancelled, isTrue, reason: 'no idle socket is left open');
      c.dispose();
    });

    test('a session that throws on addAudio does not stop the take', () async {
      session.addAudioError = StateError('socket gone');
      final RecordingsController c = build(live: service);
      await c.initialize();
      await c.startRecording();
      recorder.pcm.add(_pcm(3200));
      recorder.pcm.add(_pcm(3200));
      await _until(() => session.chunks == 2);
      await c.stopRecording();
      session.result.completeError(const LiveTranscriptionIncomplete());
      await c.waitForProcessing();

      expect(c.error, isNull);
      final Recording item = c.recordings.single;
      expect(File(item.filePath).lengthSync(), 44 + 6400);
      expect(item.transcript, 'batch text');
      c.dispose();
    });

    test('the ticker follows the session and clears after stop', () async {
      final RecordingsController c = build(live: service);
      await c.initialize();
      expect(c.liveTicker.value, isNull);
      await c.startRecording();
      expect(c.liveTicker.value, isNotNull);
      session.emit(const LiveTranscript(committed: 'a', partial: 'b'));
      await _until(() => c.liveTicker.value?.partial == 'b');
      session.emit(const LiveTranscript(committed: 'a', failed: true));
      await _until(() => c.liveTicker.value?.failed == true);
      recorder.pcm.add(_pcm(64));
      await _until(() => session.chunks == 1);
      await c.stopRecording();
      expect(c.liveTicker.value, isNull);
      session.result.complete('a');
      await c.waitForProcessing();
      c.dispose();
    });

    test('a take with no audio is not saved and cancels the session', () async {
      final RecordingsController c = build(live: service);
      await c.initialize();
      await c.startRecording();
      await c.stopRecording();

      expect(c.recordings, isEmpty);
      expect(c.error, isNotNull);
      expect(session.cancelled, isTrue);
      expect(session.finishCalled, isFalse);
      expect(dir.listSync().whereType<File>(), isEmpty);
      c.dispose();
    });

    test(
      'discard deletes the WAV, cancels the session, saves nothing',
      () async {
        final RecordingsController c = build(live: service);
        await c.initialize();
        await c.startRecording();
        recorder.pcm.add(_pcm(3200));
        await _until(() => session.chunks == 1);
        await c.discardRecording();

        expect(c.recordings, isEmpty);
        expect(session.cancelled, isTrue);
        expect(dir.listSync().whereType<File>(), isEmpty);
        expect(c.liveTicker.value, isNull);
        c.dispose();
      },
    );

    test(
      'a live start failure falls back to m4a: the take is not lost',
      () async {
        recorder.streamError = StateError('mic busy');
        final RecordingsController c = build(live: service);
        await c.initialize();
        await c.startRecording();

        expect(c.isRecording, isTrue);
        expect(c.error, isNull);
        expect(recorder.startCalls, 1);
        expect(session.cancelled, isTrue);
        expect(c.liveTicker.value, isNull);
        expect(
          dir.listSync().whereType<File>().where(
            (File f) => f.path.endsWith('.wav'),
          ),
          isEmpty,
        );
        expect(logs.warnings().join('\n'), contains('mic busy'));

        await c.stopRecording();
        await c.waitForProcessing();
        expect(p.extension(c.recordings.single.filePath), '.m4a');
        expect(c.recordings.single.status, RecordingStatus.completed);
        expect(batch.calls, 1);
        expect(session.finishCalled, isFalse);
        c.dispose();
      },
    );

    test(
      'a startStream that times out is stopped before the m4a fallback starts',
      () async {
        final _OrderedGatedRecorder gated = _OrderedGatedRecorder();
        recorder = gated;
        final RecordingsController c = build(
          live: service,
          recorderTimeout: const Duration(milliseconds: 50),
        );
        await c.initialize();
        await c.startRecording();

        expect(c.isRecording, isTrue);
        expect(gated.calls.take(2), <String>['stop', 'start']);
        expect(p.extension(File(gated.path!).path), '.m4a');

        // The wedged start finally answers: nobody may be listening to it.
        gated.release();
        await _until(() => gated.streamCalls == 1);
        await Future<void>.delayed(Duration.zero);
        expect(gated.pcm.hasListener, isFalse);

        await c.stopRecording();
        await c.waitForProcessing();
        expect(p.extension(c.recordings.single.filePath), '.m4a');
        expect(batch.calls, 1);
        c.dispose();
      },
    );

    test('a take fails only when the m4a fallback fails too', () async {
      recorder.streamError = StateError('mic busy');
      recorder.startError = StateError('encoder refused');
      final RecordingsController c = build(live: service);
      await c.initialize();
      await c.startRecording();

      expect(c.isRecording, isFalse);
      expect(c.error, contains('encoder refused'));
      expect(session.cancelled, isTrue);
      expect(dir.listSync().whereType<File>(), isEmpty);
      c.dispose();
    });

    test('a session that dies mid-take logs its reason once', () async {
      final RecordingsController c = build(live: service);
      await c.initialize();
      await c.startRecording();
      session.emit(
        const LiveTranscript(failed: true, reason: 'connection refused (HTTP 401)'),
      );
      session.emit(
        const LiveTranscript(failed: true, reason: 'connection refused (HTTP 401)'),
      );
      await _until(() => c.liveTicker.value?.failed == true);
      await _until(() => logs.warnings().isNotEmpty);

      expect(
        logs.warnings().where((String m) => m.contains('HTTP 401')),
        hasLength(1),
      );
      await c.discardRecording();
      c.dispose();
    });

    test('an incomplete finish logs why it was unusable', () async {
      final RecordingsController c = build(live: service);
      await recordLiveTake(c);
      session.result.completeError(
        const LiveTranscriptionIncomplete('connection closed (code 1011)'),
      );
      await c.waitForProcessing();

      expect(logs.warnings().join('\n'), contains('code 1011'));
      expect(batch.calls, 1);
      c.dispose();
    });

    test(
      'cancelling processing while the live result is awaited wins, even with a late live text',
      () async {
        final RecordingsController c = build(live: service);
        await recordLiveTake(c);
        final String id = c.recordings.single.id;
        await _until(
          () => c.recordings.single.status == RecordingStatus.transcribing,
        );
        await c.cancelProcessing(id);
        session.result.complete('late text');
        await c.waitForProcessing();

        final Recording item = c.recordings.single;
        expect(item.status, RecordingStatus.failed);
        expect(item.error, 'Cancelled by user');
        expect(item.transcript, isNull);
        expect(batch.calls, 0);
        expect(enrichment.calls, 0);
        c.dispose();
      },
    );

    test(
      'cancelling processing while the live result is awaited wins, even with a failed live result',
      () async {
        final RecordingsController c = build(live: service);
        await recordLiveTake(c);
        final String id = c.recordings.single.id;
        await _until(
          () => c.recordings.single.status == RecordingStatus.transcribing,
        );
        await c.cancelProcessing(id);
        session.result.completeError(const LiveTranscriptionIncomplete());
        await c.waitForProcessing();

        final Recording item = c.recordings.single;
        expect(item.status, RecordingStatus.failed);
        expect(item.error, 'Cancelled by user');
        expect(item.transcript, isNull);
        expect(batch.calls, 0);
        expect(enrichment.calls, 0);
        c.dispose();
      },
    );

    test(
      'deleting the capture while the live result is awaited is safe',
      () async {
        final RecordingsController c = build(live: service);
        await recordLiveTake(c);
        final String id = c.recordings.single.id;
        await _until(
          () => c.recordings.single.status == RecordingStatus.transcribing,
        );
        await c.deleteRecording(id);
        expect(session.cancelled, isTrue, reason: 'the session is let go');
        session.result.complete('late text');
        await c.waitForProcessing();

        expect(c.recordings, isEmpty);
        expect(enrichment.calls, 0);
        c.dispose();
      },
    );
  });

  group('without live dictation', () {
    test('the default resolver keeps the m4a path', () async {
      final RecordingsController c = build();
      await c.initialize();
      await c.startRecording();
      await c.stopRecording();
      await c.waitForProcessing();

      expect(recorder.startCalls, 1);
      expect(recorder.streamCalls, 0);
      expect(p.extension(c.recordings.single.filePath), '.m4a');
      expect(c.liveTicker.value, isNull);
      expect(batch.calls, 1);
      c.dispose();
    });

    test('appending to a capture uses start(), never startStream()', () async {
      final File first = File(p.join(dir.path, 'abc.m4a'))
        ..writeAsStringSync('first');
      final Recording seed = Recording(
        id: 'abc',
        filePath: first.path,
        createdAt: DateTime.utc(2026, 8, 28),
        durationMs: 1000,
        sizeBytes: 5,
        status: RecordingStatus.completed,
        type: CaptureType.audioRecording,
        transcript: 'first',
      );
      final RecordingsController c = build(
        live: service,
        repository: _Repo(dir, <Recording>[seed]),
      );
      await c.initialize();
      await c.startRecording(appendTo: 'abc');
      await c.stopRecording();
      await c.waitForProcessing();

      expect(recorder.startCalls, 1);
      expect(recorder.streamCalls, 0);
      expect(service.starts, 0);
      expect(c.recordings.single.segments, hasLength(2));
      expect(p.extension(c.recordings.single.segments[1].filePath), '.m4a');
      c.dispose();
    });
  });

  group('live take usage (#503)', () {
    Future<void> recordTimedTake(RecordingsController c) async {
      await c.initialize();
      await c.startRecording();
      recorder.pcm.add(_pcm(3200));
      await _until(() => session.chunks == 1);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      await c.stopRecording();
    }

    test('a used live text emits one transcription event with the take '
        'duration and the live identity', () async {
      final _Sink sink = _Sink();
      final RecordingsController c = build(live: service, usageSink: sink);
      await recordTimedTake(c);
      session.result.complete('live text');
      await c.waitForProcessing();

      final Recording item = c.recordings.single;
      expect(sink.records, hasLength(1));
      final r = sink.records.single;
      expect(r.captureId, item.id);
      expect(r.stage, UsageStage.transcription);
      expect(r.provider, 'api.deepgram.com');
      expect(r.model, 'nova-3');
      expect(item.durationMs, greaterThan(0));
      expect(r.audioSeconds, item.durationMs / 1000);
      expect(
        sink.calls.take(3),
        <String>['begin', 'record', 'end'],
        reason: 'recorded inside the job scope',
      );
      expect(batch.calls, 0);
      c.dispose();
    });

    test('a live model without a rate is reported unpriced, not priced '
        'by an invented default', () {
      final PricedResult result = const PriceBook().price(
        UsageEvent(
          id: 'e',
          captureId: 'c',
          stage: UsageStage.transcription,
          provider: 'api.deepgram.com',
          model: 'nova-3',
          at: DateTime.utc(2026, 12, 9),
          audioSeconds: 12,
        ),
      );
      expect(result.costUsd, isNull);
      expect(result.reason, UnpricedReason.noRate);
    });

    test('a throwing sink never fails or alters the capture', () async {
      final _Sink sink = _Sink(failing: true);
      final RecordingsController c = build(live: service, usageSink: sink);
      await recordTimedTake(c);
      session.result.complete('live text');
      await c.waitForProcessing();

      expect(sink.calls, contains('record'));
      final Recording item = c.recordings.single;
      expect(item.status, RecordingStatus.completed);
      expect(item.transcript, 'live text');
      expect(File(item.filePath).existsSync(), isTrue);
      c.dispose();
    });

    test('a batch fallback emits no live event (the batch path counts it)',
        () async {
      final _Sink sink = _Sink();
      final RecordingsController c = build(live: service, usageSink: sink);
      await recordTimedTake(c);
      session.result.completeError(const LiveTranscriptionIncomplete());
      await c.waitForProcessing();

      expect(batch.calls, 1);
      expect(sink.records, isEmpty);
      c.dispose();
    });

    test('empty live text emits nothing', () async {
      final _Sink sink = _Sink();
      final RecordingsController c = build(live: service, usageSink: sink);
      await recordTimedTake(c);
      session.result.complete('   ');
      await c.waitForProcessing();

      expect(batch.calls, 1);
      expect(sink.records, isEmpty);
      c.dispose();
    });

    test('a discarded take emits nothing', () async {
      final _Sink sink = _Sink();
      final RecordingsController c = build(live: service, usageSink: sink);
      await c.initialize();
      await c.startRecording();
      recorder.pcm.add(_pcm(3200));
      await _until(() => session.chunks == 1);
      await c.discardRecording();

      expect(sink.calls, isEmpty);
      c.dispose();
    });

    test('a deleted take whose result is pending emits nothing', () async {
      final _Sink sink = _Sink();
      final RecordingsController c = build(live: service, usageSink: sink);
      await recordTimedTake(c);
      await c.deleteRecording(c.recordings.single.id);
      session.result.complete('late text');
      await c.waitForProcessing();

      expect(sink.records, isEmpty);
      c.dispose();
    });

    test('the identity pinned at take start is billed, not the live one',
        () async {
      final _MutableService mutable = _MutableService(session);
      final _Sink sink = _Sink();
      final RecordingsController c = build(live: mutable, usageSink: sink);
      await recordTimedTake(c);
      mutable.provider = 'api.soniox.com';
      mutable.model = 'other-model';
      session.result.complete('live text');
      await c.waitForProcessing();

      expect(sink.records, hasLength(1));
      expect(sink.records.single.provider, 'api.deepgram.com');
      expect(sink.records.single.model, 'nova-3');
      c.dispose();
    });

    test('a capture deleted while its live text is awaited emits nothing',
        () async {
      final _Sink sink = _Sink();
      final RecordingsController c = build(live: service, usageSink: sink);
      await recordTimedTake(c);
      final String id = c.recordings.single.id;
      await _until(
        () => c.recordings.single.status == RecordingStatus.transcribing,
      );
      await c.deleteRecording(id);
      session.result.complete('late text');
      await c.waitForProcessing();

      expect(sink.records, isEmpty);
      c.dispose();
    });

    test('a processing cancelled while its live text is awaited emits '
        'nothing', () async {
      final _Sink sink = _Sink();
      final RecordingsController c = build(live: service, usageSink: sink);
      await recordTimedTake(c);
      final String id = c.recordings.single.id;
      await _until(
        () => c.recordings.single.status == RecordingStatus.transcribing,
      );
      await c.cancelProcessing(id);
      session.result.complete('late text');
      await c.waitForProcessing();

      expect(sink.records, isEmpty);
      c.dispose();
    });

    test('a retry after a used live text does not emit again', () async {
      final _Sink sink = _Sink();
      final RecordingsController c = build(live: service, usageSink: sink);
      await recordTimedTake(c);
      session.result.complete('live text');
      await c.waitForProcessing();
      expect(sink.records, hasLength(1));

      await c.retryTranscription(c.recordings.single.id);
      await c.waitForProcessing();

      expect(sink.records, hasLength(1));
      expect(batch.calls, 0);
      expect(c.recordings.single.transcript, 'live text');
      c.dispose();
    });
  });
}
