import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';
import 'package:augustyniak_capture/features/audio_sources/data/audio_source_repository.dart';
import 'package:augustyniak_capture/features/audio_sources/domain/audio_source.dart';
import 'package:augustyniak_capture/features/audio_sources/domain/audio_source_service.dart';
import 'package:augustyniak_capture/features/audio_sources/presentation/audio_sources_controller.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:augustyniak_capture/features/transcription/domain/live_transcription.dart';

class _Repository extends RecordingsRepository {
  _Repository(this.directory);
  final Directory directory;
  List<Recording> seed = <Recording>[];
  int sourceRequests = 0;

  @override
  Future<List<Recording>> loadAll() async => seed;

  @override
  Future<File> createSourceFile(String id, String extension) async {
    sourceRequests++;
    return File(p.join(directory.path, '$id.$extension'))
      ..writeAsBytesSync(<int>[1, 2, 3]);
  }

  @override
  Future<void> saveAll(List<Recording> recordings) async {}
}

class _Recorder implements AudioRecorder {
  final List<RecordConfig> starts = <RecordConfig>[];
  final List<RecordConfig> streamStarts = <RecordConfig>[];
  Object? streamError;
  int permissionRequests = 0;

  @override
  Future<bool> hasPermission({bool request = true}) async {
    permissionRequests++;
    return true;
  }

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    starts.add(config);
  }

  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    streamStarts.add(config);
    if (streamError != null) throw streamError!;
    return const Stream<Uint8List>.empty();
  }

  @override
  Stream<Amplitude> onAmplitudeChanged(Duration interval) =>
      const Stream.empty();

  @override
  Future<String?> stop() async => null;

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Player implements AudioPlayer {
  @override
  Stream<void> get onPlayerComplete => const Stream.empty();

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LiveSession implements LiveTranscriptionSession {
  @override
  Stream<LiveTranscript> get updates => const Stream<LiveTranscript>.empty();

  @override
  void addAudio(Uint8List pcm16le) {}

  @override
  Future<String> finish() async => '';

  @override
  Future<void> cancel() async {}
}

class _LiveService implements LiveTranscriptionService {
  int starts = 0;

  @override
  bool get isAvailable => true;

  @override
  int get sampleRate => 16000;

  @override
  LiveTranscriptionSession start() {
    starts++;
    return _LiveSession();
  }
}

class _CountingTranscription implements TranscriptionService {
  int calls = 0;

  @override
  Future<String> transcribe(File audioFile) async {
    calls++;
    return 'text';
  }
}

class _SourceService implements AudioSourceService {
  _SourceService(this.snapshot, this.levelPreview);
  final AudioSourceSnapshot snapshot;
  final _Preview levelPreview;
  int previews = 0;

  @override
  bool get isSupported => true;

  @override
  String? get unavailableReason => null;

  @override
  Future<AudioSourceSnapshot> load() async => snapshot;

  @override
  Future<AudioLevelPreview> preview(AudioSource source) async {
    previews++;
    return levelPreview;
  }
}

class _Preview implements AudioLevelPreview {
  final StreamController<double> controller = StreamController<double>();
  bool stopped = false;

  @override
  Stream<double> get levels => controller.stream;

  @override
  Future<void> stop() async {
    stopped = true;
    unawaited(controller.close());
  }
}

void main() {
  late Directory directory;
  late _Repository repository;
  late _Recorder recorder;
  RecordingsController? controller;

  Future<RecordingsController> create(
    Future<InputDevice?> Function()? input, {
    LiveTranscriptionService? live,
    TranscriptionService transcription = const DisabledTranscriptionService(),
  }) async {
    final RecordingsController result = RecordingsController(
      repository: repository,
      transcriptionService: transcription,
      recorder: recorder,
      player: _Player(),
      recordingInput: input,
      liveTranscription: live == null ? null : () => live,
    );
    controller = result;
    await result.initialize();
    return result;
  }

  setUp(() {
    directory = Directory.systemTemp.createTempSync('capture-input-test-');
    repository = _Repository(directory);
    recorder = _Recorder();
  });

  tearDown(() async {
    if (controller?.isRecording ?? false) await controller!.discardRecording();
    controller?.dispose();
    directory.deleteSync(recursive: true);
  });

  test(
    'selected source is passed to the actual recorder configuration',
    () async {
      final RecordingsController c = await create(
        () async =>
            const InputDevice(id: 'alsa_input.selected', label: 'Selected mic'),
      );
      await c.startRecording();
      expect(recorder.starts.single.device?.id, 'alsa_input.selected');
      expect(c.isRecording, isTrue);
    },
  );

  test(
    'legacy default recording leaves device selection to the recorder',
    () async {
      final RecordingsController c = await create(null);
      await c.startRecording();
      expect(recorder.starts.single.device, isNull);
    },
  );

  test(
    'unavailable selection refuses recording without opening another mic',
    () async {
      final RecordingsController c = await create(
        () async => throw StateError('Selected microphone is disconnected.'),
      );
      await c.startRecording();
      expect(recorder.starts, isEmpty);
      expect(recorder.permissionRequests, 0);
      expect(repository.sourceRequests, 0);
      expect(c.error, contains('Selected microphone is disconnected'));
      expect(c.isBusy, isFalse);
    },
  );

  test(
    'preflight holds the capture lock across concurrent start requests',
    () async {
      final Completer<InputDevice?> pending = Completer<InputDevice?>();
      int selections = 0;
      final RecordingsController c = await create(() {
        selections++;
        return pending.future;
      });
      final Future<void> first = c.startRecording();
      expect(c.isStartingRecording, isTrue);
      await c.startRecording();
      expect(selections, 1);
      expect(recorder.starts, isEmpty);
      pending.complete(const InputDevice(id: 'mic', label: 'Mic'));
      await first;
      expect(recorder.starts, hasLength(1));
      expect(c.isStartingRecording, isFalse);
    },
  );

  test('a completed preflight cannot start capture after disposal', () async {
    final Completer<InputDevice?> pending = Completer<InputDevice?>();
    final RecordingsController c = await create(() => pending.future);
    final Future<void> start = c.startRecording();
    c.dispose();
    controller = null;
    pending.complete(const InputDevice(id: 'mic', label: 'Mic'));
    await start;
    expect(recorder.starts, isEmpty);
    expect(repository.sourceRequests, 0);
  });
  test('selected source reaches the live dictation stream', () async {
    final _LiveService live = _LiveService();
    final RecordingsController c = await create(
      () async => const InputDevice(id: 'alsa_input.usb', label: 'USB mic'),
      live: live,
    );
    await c.startRecording();
    expect(live.starts, 1);
    expect(recorder.streamStarts.single.device?.id, 'alsa_input.usb');
    expect(recorder.starts, isEmpty);
    expect(c.isRecording, isTrue);
  });

  test('m4a fallback after a failed live start keeps the selection', () async {
    recorder.streamError = StateError('stream refused');
    final RecordingsController c = await create(
      () async => const InputDevice(id: 'alsa_input.usb', label: 'USB mic'),
      live: _LiveService(),
    );
    await c.startRecording();
    expect(recorder.streamStarts.single.device?.id, 'alsa_input.usb');
    expect(recorder.starts.single.device?.id, 'alsa_input.usb');
    expect(c.isRecording, isTrue);
  });

  test('unavailable selection refuses a live take before any start', () async {
    final _LiveService live = _LiveService();
    final RecordingsController c = await create(
      () async => throw StateError('Selected microphone is disconnected.'),
      live: live,
    );
    await c.startRecording();
    expect(live.starts, 0);
    expect(recorder.streamStarts, isEmpty);
    expect(recorder.starts, isEmpty);
    expect(repository.sourceRequests, 0);
    expect(c.error, contains('Selected microphone is disconnected'));
  });

  test('an appended fragment records from the selected source', () async {
    final File parent = File(p.join(directory.path, 'parent.m4a'))
      ..writeAsBytesSync(<int>[1, 2, 3]);
    repository.seed = <Recording>[
      Recording(
        id: 'parent',
        filePath: parent.path,
        createdAt: DateTime(2026, 12, 4),
        durationMs: 1000,
        status: RecordingStatus.completed,
      ),
    ];
    final RecordingsController c = await create(
      () async => const InputDevice(id: 'alsa_input.usb', label: 'USB mic'),
    );
    await c.startRecording(appendTo: 'parent');
    expect(recorder.starts.single.device?.id, 'alsa_input.usb');
    expect(c.isRecording, isTrue);
  });

  test(
    'a signal check creates no capture and asks for no transcription',
    () async {
      const AudioSource mic = AudioSource(
        id: 'mic',
        label: 'Mic',
        isMonitor: false,
      );
      final _Preview preview = _Preview();
      final _SourceService service = _SourceService(
        const AudioSourceSnapshot(
          microphones: <AudioSource>[mic],
          outputs: <AudioSource>[],
          defaultMicrophoneId: 'mic',
        ),
        preview,
      );
      late final RecordingsController c;
      final AudioSourcesController sources = AudioSourcesController(
        service: service,
        repository: AudioSourceRepository(
          directoryProvider: () async => directory,
          machineIdentityProvider: () async => 'host-a',
        ),
        recordingLocked: () => c.isRecording || c.isStartingRecording,
      );
      final _CountingTranscription transcription = _CountingTranscription();
      c = await create(
        sources.prepareForRecording,
        transcription: transcription,
      );
      await sources.initialize();

      await sources.startCheck();
      preview.controller.add(0.5);
      await Future<void>.delayed(Duration.zero);
      expect(sources.microphoneLevel, 0.5);
      await sources.stopCheck();

      expect(service.previews, 1);
      expect(preview.stopped, isTrue);
      expect(c.recordings, isEmpty);
      expect(repository.sourceRequests, 0);
      expect(recorder.starts, isEmpty);
      expect(recorder.streamStarts, isEmpty);
      expect(transcription.calls, 0);
      sources.dispose();
    },
  );
}
