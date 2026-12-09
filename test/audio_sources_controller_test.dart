import 'dart:async';
import 'dart:io';

import 'package:augustyniak_capture/features/audio_sources/data/audio_source_repository.dart';
import 'package:augustyniak_capture/features/audio_sources/domain/audio_source.dart';
import 'package:augustyniak_capture/features/audio_sources/domain/audio_source_service.dart';
import 'package:augustyniak_capture/features/audio_sources/presentation/audio_sources_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  late AudioSourceRepository repository;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('audio-controller-test-');
    repository = AudioSourceRepository(
      directoryProvider: () async => directory,
      machineIdentityProvider: () async => 'host-a',
    );
  });

  tearDown(() async {
    await directory.delete(recursive: true);
  });

  test('initialize loads selection without touching audio inventory', () async {
    await repository.save(
      const AudioSourceSelection(microphoneId: 'selected-mic'),
    );
    final _FakeService service = _FakeService();
    final AudioSourcesController controller = AudioSourcesController(
      service: service,
      repository: repository,
      recordingLocked: () => false,
    );

    await controller.initialize();

    expect(controller.selection.microphoneId, 'selected-mic');
    expect(controller.inventory, isNull);
    expect(service.loadCalls, 0);
  });

  test('refresh retries an unreadable saved selection', () async {
    final File file = File('${directory.path}/audio-sources.json');
    await file.writeAsString('{broken');
    final _FakeService service = _FakeService();
    final AudioSourcesController controller = AudioSourcesController(
      service: service,
      repository: repository,
      recordingLocked: () => false,
    );

    await controller.initialize();
    expect(controller.error, isNotNull);
    await file.delete();
    await controller.refresh();

    expect(controller.error, isNull);
    expect(service.loadCalls, 1);
    expect(await controller.prepareForRecording(), isNull);
  });

  test(
    'an unreadable selection cannot block capture where sources are unsupported',
    () async {
      await File('${directory.path}/audio-sources.json').writeAsString('{bad');
      final _UnsupportedService service = _UnsupportedService();
      final AudioSourcesController controller = AudioSourcesController(
        service: service,
        repository: repository,
        recordingLocked: () => false,
      );
      await controller.initialize();
      expect(controller.error, isNotNull);

      expect(await controller.prepareForRecording(), isNull);
      expect(service.loadCalls, 0);
    },
  );

  test(
    'prepare refreshes and rejects an explicitly unavailable microphone',
    () async {
      bool locked = false;
      final _FakeService service = _FakeService(
        snapshot: const AudioSourceSnapshot(
          microphones: <AudioSource>[],
          outputs: <AudioSource>[],
        ),
      );
      final AudioSourcesController controller = AudioSourcesController(
        service: service,
        repository: repository,
        recordingLocked: () => locked,
      );
      await controller.selectMicrophone('missing-mic');
      locked = true;

      await expectLater(
        controller.prepareForRecording(),
        throwsA(
          isA<StateError>().having(
            (StateError error) => error.message,
            'message',
            contains('no longer available'),
          ),
        ),
      );
      expect(service.loadCalls, 1);
      expect(controller.error, contains('no longer available'));
    },
  );

  test('check validates fresh sources and streams both levels', () async {
    const AudioSource microphone = AudioSource(
      id: 'mic',
      label: 'Microphone',
      isMonitor: false,
    );
    const AudioSource output = AudioSource(
      id: 'output.monitor',
      label: 'Output',
      isMonitor: true,
    );
    final _FakePreview microphonePreview = _FakePreview();
    final _FakePreview outputPreview = _FakePreview();
    final _FakeService service = _FakeService(
      snapshot: const AudioSourceSnapshot(
        microphones: <AudioSource>[microphone],
        outputs: <AudioSource>[output],
        defaultMicrophoneId: 'mic',
      ),
      previews: <String, _FakePreview>{
        'mic': microphonePreview,
        'output.monitor': outputPreview,
      },
    );
    final AudioSourcesController controller = AudioSourcesController(
      service: service,
      repository: repository,
      recordingLocked: () => false,
    );
    await controller.selectSystemAudio('output.monitor');

    await controller.startCheck();
    microphonePreview.levelsController.add(0.25);
    outputPreview.levelsController.add(0.75);
    await Future<void>.delayed(Duration.zero);

    expect(controller.checking, true);
    expect(controller.microphoneLevel, 0.25);
    expect(controller.systemAudioLevel, 0.75);
    await controller.stopCheck();
    expect(microphonePreview.stopped, true);
    expect(outputPreview.stopped, true);
  });

  test('serializes concurrent microphone and output selections', () async {
    final _BlockingRepository blockingRepository = _BlockingRepository();
    final AudioSourcesController controller = AudioSourcesController(
      service: _FakeService(),
      repository: blockingRepository,
      recordingLocked: () => false,
    );

    final Future<void> microphone = controller.selectMicrophone('mic');
    final Future<void> output = controller.selectSystemAudio('output');
    await blockingRepository.firstSaveStarted.future;
    await Future<void>.delayed(Duration.zero);

    expect(blockingRepository.saveCalls, 1);
    blockingRepository.releaseFirstSave.complete();
    await Future.wait(<Future<void>>[microphone, output]);
    expect(
      controller.selection,
      const AudioSourceSelection(microphoneId: 'mic', systemAudioId: 'output'),
    );
  });

  test(
    'prepare waits for a source choice accepted before recording locked',
    () async {
      bool locked = false;
      final _BlockingRepository blockingRepository = _BlockingRepository();
      final _FakeService service = _FakeService(
        snapshot: const AudioSourceSnapshot(
          microphones: <AudioSource>[
            AudioSource(id: 'mic', label: 'Microphone', isMonitor: false),
          ],
          outputs: <AudioSource>[],
        ),
      );
      final AudioSourcesController controller = AudioSourcesController(
        service: service,
        repository: blockingRepository,
        recordingLocked: () => locked,
      );

      final Future<void> selecting = controller.selectMicrophone('mic');
      await blockingRepository.firstSaveStarted.future;
      locked = true;
      final preparing = controller.prepareForRecording();
      blockingRepository.releaseFirstSave.complete();

      await selecting;
      expect((await preparing)?.id, 'mic');
    },
  );

  test(
    'check waits for a pending source save and uses the new microphone',
    () async {
      const AudioSource microphone = AudioSource(
        id: 'mic',
        label: 'Microphone',
        isMonitor: false,
      );
      final _BlockingRepository blockingRepository = _BlockingRepository();
      final _FakeService service = _FakeService(
        snapshot: const AudioSourceSnapshot(
          microphones: <AudioSource>[microphone],
          outputs: <AudioSource>[],
        ),
        previews: <String, _FakePreview>{'mic': _FakePreview()},
      );
      final AudioSourcesController controller = AudioSourcesController(
        service: service,
        repository: blockingRepository,
        recordingLocked: () => false,
      );

      final Future<void> selecting = controller.selectMicrophone('mic');
      await blockingRepository.firstSaveStarted.future;
      final Future<void> checking = controller.startCheck();
      await Future<void>.delayed(Duration.zero);
      expect(service.loadCalls, 0);
      blockingRepository.releaseFirstSave.complete();

      await selecting;
      await checking;
      expect(service.previewedIds, <String>['mic']);
      await controller.stopCheck();
    },
  );

  test(
    'a late preview start is stopped after prepare cancels the check',
    () async {
      const AudioSource microphone = AudioSource(
        id: 'mic',
        label: 'Microphone',
        isMonitor: false,
      );
      const AudioSource output = AudioSource(
        id: 'output.monitor',
        label: 'Output',
        isMonitor: true,
      );
      final Completer<AudioLevelPreview> pending =
          Completer<AudioLevelPreview>();
      final _FakePreview latePreview = _FakePreview();
      final _FakeService service = _FakeService(
        snapshot: const AudioSourceSnapshot(
          microphones: <AudioSource>[microphone],
          outputs: <AudioSource>[output],
          defaultMicrophoneId: 'mic',
        ),
        pendingPreview: pending,
      );
      final AudioSourcesController controller = AudioSourcesController(
        service: service,
        repository: repository,
        recordingLocked: () => false,
      );
      await controller.selectSystemAudio('output.monitor');

      final Future<void> starting = controller.startCheck();
      await service.previewCalled.future;
      final Future<Object?> preparing = controller.prepareForRecording();
      pending.complete(latePreview);
      await starting;
      await preparing;

      expect(latePreview.stopped, true);
      expect(service.previewCalls, 1);
      expect(controller.checking, false);
    },
  );

  test('prepare joins an active preview stop already in progress', () async {
    final _BlockingStopPreview preview = _BlockingStopPreview();
    final _FakeService service = _FakeService(
      snapshot: const AudioSourceSnapshot(
        microphones: <AudioSource>[
          AudioSource(id: 'mic', label: 'Microphone', isMonitor: false),
        ],
        outputs: <AudioSource>[],
        defaultMicrophoneId: 'mic',
      ),
      previews: <String, _FakePreview>{'mic': preview},
    );
    final AudioSourcesController controller = AudioSourcesController(
      service: service,
      repository: repository,
      recordingLocked: () => false,
    );
    await controller.startCheck();
    final Future<void> stopping = controller.stopCheck();
    await preview.stopStarted.future;
    bool prepared = false;
    final Future<void> preparing = controller.prepareForRecording().then((_) {
      prepared = true;
    });
    await Future<void>.delayed(Duration.zero);
    final bool preparedBeforeRelease = prepared;
    preview.releaseStop.complete();
    await Future.wait(<Future<void>>[stopping, preparing]);
    controller.dispose();
    expect(preparedBeforeRelease, isFalse);
  });

  test(
    'prepare waits until a late preview has actually released audio',
    () async {
      final Completer<AudioLevelPreview> pending =
          Completer<AudioLevelPreview>();
      final _BlockingStopPreview preview = _BlockingStopPreview();
      final _FakeService service = _FakeService(
        snapshot: const AudioSourceSnapshot(
          microphones: <AudioSource>[
            AudioSource(id: 'mic', label: 'Microphone', isMonitor: false),
          ],
          outputs: <AudioSource>[],
          defaultMicrophoneId: 'mic',
        ),
        pendingPreview: pending,
      );
      final AudioSourcesController controller = AudioSourcesController(
        service: service,
        repository: repository,
        recordingLocked: () => false,
      );
      final Future<void> checking = controller.startCheck();
      await service.previewCalled.future;
      bool prepared = false;
      final Future<void> preparing = controller.prepareForRecording().then((_) {
        prepared = true;
      });
      pending.complete(preview);
      await preview.stopStarted.future;
      await Future<void>.delayed(Duration.zero);
      final bool preparedBeforeRelease = prepared;
      preview.releaseStop.complete();
      await Future.wait(<Future<void>>[checking, preparing]);
      controller.dispose();
      expect(preparedBeforeRelease, isFalse);
    },
  );

  test(
    'does not open a preview when recording locks during inventory load',
    () async {
      bool locked = false;
      final Completer<AudioSourceSnapshot> pendingLoad =
          Completer<AudioSourceSnapshot>();
      final _FakeService service = _FakeService(pendingLoad: pendingLoad);
      final AudioSourcesController controller = AudioSourcesController(
        service: service,
        repository: repository,
        recordingLocked: () => locked,
      );

      final Future<void> starting = controller.startCheck();
      await service.loadCalled.future;
      locked = true;
      pendingLoad.complete(
        const AudioSourceSnapshot(
          microphones: <AudioSource>[
            AudioSource(id: 'mic', label: 'Microphone', isMonitor: false),
          ],
          outputs: <AudioSource>[],
          defaultMicrophoneId: 'mic',
        ),
      );

      await expectLater(starting, throwsStateError);
      expect(service.previewCalls, 0);
      expect(controller.checking, false);
    },
  );
}

class _FakeService implements AudioSourceService {
  _FakeService({
    this.snapshot = const AudioSourceSnapshot(
      microphones: <AudioSource>[],
      outputs: <AudioSource>[],
    ),
    this.previews = const <String, _FakePreview>{},
    this.pendingPreview,
    this.pendingLoad,
  });

  final AudioSourceSnapshot snapshot;
  final Map<String, _FakePreview> previews;
  final Completer<AudioLevelPreview>? pendingPreview;
  final Completer<AudioSourceSnapshot>? pendingLoad;
  int loadCalls = 0;
  int previewCalls = 0;
  final List<String> previewedIds = <String>[];
  final Completer<void> loadCalled = Completer<void>();
  final Completer<void> previewCalled = Completer<void>();

  @override
  bool get isSupported => true;

  @override
  String? get unavailableReason => null;

  @override
  Future<AudioSourceSnapshot> load() async {
    loadCalls += 1;
    if (!loadCalled.isCompleted) loadCalled.complete();
    if (pendingLoad != null) return pendingLoad!.future;
    return snapshot;
  }

  @override
  Future<AudioLevelPreview> preview(AudioSource source) async {
    previewCalls += 1;
    previewedIds.add(source.id);
    if (!previewCalled.isCompleted) previewCalled.complete();
    if (pendingPreview != null) return pendingPreview!.future;
    return previews[source.id]!;
  }
}

class _UnsupportedService extends _FakeService {
  @override
  bool get isSupported => false;

  @override
  String? get unavailableReason => 'Audio source selection needs Linux.';
}

class _FakePreview implements AudioLevelPreview {
  final StreamController<double> levelsController = StreamController<double>();
  bool stopped = false;

  @override
  Stream<double> get levels => levelsController.stream;

  @override
  Future<void> stop() async {
    stopped = true;
    unawaited(levelsController.close());
  }
}

class _BlockingStopPreview extends _FakePreview {
  final Completer<void> stopStarted = Completer<void>();
  final Completer<void> releaseStop = Completer<void>();
  Future<void>? _stopFuture;

  @override
  Future<void> stop() => _stopFuture ??= () async {
    stopStarted.complete();
    await releaseStop.future;
    await super.stop();
  }();
}

class _BlockingRepository extends AudioSourceRepository {
  _BlockingRepository();

  final Completer<void> firstSaveStarted = Completer<void>();
  final Completer<void> releaseFirstSave = Completer<void>();
  int saveCalls = 0;

  @override
  Future<void> save(AudioSourceSelection selection) async {
    saveCalls += 1;
    if (saveCalls == 1) {
      firstSaveStarted.complete();
      await releaseFirstSave.future;
    }
  }
}
