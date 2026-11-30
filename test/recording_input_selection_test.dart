import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';

class _Repository extends RecordingsRepository {
  _Repository(this.directory);
  final Directory directory;
  int sourceRequests = 0;

  @override
  Future<List<Recording>> loadAll() async => <Recording>[];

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

void main() {
  late Directory directory;
  late _Repository repository;
  late _Recorder recorder;
  RecordingsController? controller;

  Future<RecordingsController> create(
    Future<InputDevice?> Function()? input,
  ) async {
    final RecordingsController result = RecordingsController(
      repository: repository,
      transcriptionService: const DisabledTranscriptionService(),
      recorder: recorder,
      player: _Player(),
      recordingInput: input,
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
      expect(c.isBusy, isTrue);
      await c.startRecording();
      expect(selections, 1);
      expect(recorder.starts, isEmpty);
      pending.complete(const InputDevice(id: 'mic', label: 'Mic'));
      await first;
      expect(recorder.starts, hasLength(1));
      expect(c.isBusy, isFalse);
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
}
