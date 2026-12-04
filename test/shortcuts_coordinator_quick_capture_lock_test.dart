import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:augustyniak_capture/features/recordings/data/media_picker.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/hotkey_binding.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/hotkey_registrar.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/shortcut_action.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/window_presenter.dart';
import 'package:augustyniak_capture/features/shortcuts/presentation/quick_capture_panel.dart';
import 'package:augustyniak_capture/features/shortcuts/presentation/shortcuts_coordinator.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';

class _FakeRepository extends RecordingsRepository {
  _FakeRepository(this.directory);

  final Directory directory;

  @override
  Future<File> createSourceFile(String id, String extension) async =>
      File(p.join(directory.path, '$id.$extension'));

  @override
  Future<List<Recording>> loadAll() async => <Recording>[];

  @override
  Future<void> saveAll(List<Recording> recordings) async {}
}

class _FakePicker implements MediaPicker {
  @override
  Future<List<PickedMedia>> pick(CaptureType type) async =>
      const <PickedMedia>[];
}

class _FakePlayer implements AudioPlayer {
  @override
  Stream<void> get onPlayerComplete => const Stream<void>.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

class _DenyingRecorder implements AudioRecorder {
  @override
  Future<bool> hasPermission({bool request = true}) async => false;
  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

class _FakeRegistrar implements HotkeyRegistrar {
  @override
  Future<Set<ShortcutAction>> apply(
    Map<ShortcutAction, HotkeyBinding> bindings,
    ShortcutTrigger onTriggered,
  ) async => const <ShortcutAction>{};

  @override
  Future<void> unregisterAll() async {}
}

class _Presenter implements WindowPresenter {
  @override
  Future<void> present() async {}
  @override
  Future<void> enterOverlay(Size size) async {}
  @override
  Future<void> exitOverlay() async {}
}

void main() {
  late Directory appDir;
  late RecordingsController recordings;

  setUp(() {
    appDir = Directory.systemTemp.createTempSync('augustyniak_capture_lock_');
    recordings = RecordingsController(
      repository: _FakeRepository(appDir),
      transcriptionService: const DisabledTranscriptionService(),
      mediaPicker: _FakePicker(),
      recorder: _DenyingRecorder(),
      player: _FakePlayer(),
    );
  });

  tearDown(() {
    recordings.dispose();
    appDir.deleteSync(recursive: true);
  });

  test(
    'a finished action does not clear the lock of a later overlay',
    () async {
      final Completer<CaptureType?> upload = Completer<CaptureType?>();
      final Completer<dynamic> secondOverlay = Completer<dynamic>();
      int calls = 0;
      final ShortcutsCoordinator coordinator = ShortcutsCoordinator(
        recordings: recordings,
        composeTextNote: () async {},
        onQuickCapture: () async {
          calls++;
          if (calls == 1) return QuickCaptureAction.upload;
          if (calls == 2) return secondOverlay.future;
          return null;
        },
        chooseUploadType: () => upload.future,
        registrar: _FakeRegistrar(),
        windowPresenter: _Presenter(),
      );

      final Future<void> first = coordinator.handle(
        ShortcutAction.quickCapture,
      );
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);

      // The first overlay is gone and its action is blocked: a new press opens
      // a second overlay.
      final Future<void> second = coordinator.handle(
        ShortcutAction.quickCapture,
      );
      await Future<void>.delayed(Duration.zero);
      expect(calls, 2);

      upload.complete(null);
      await first;

      // The second overlay still owns the lock.
      await coordinator.handle(ShortcutAction.quickCapture);
      expect(calls, 2);

      secondOverlay.complete(null);
      await second;
    },
  );
}
