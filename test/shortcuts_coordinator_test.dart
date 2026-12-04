import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';
import 'package:augustyniak_capture/features/recordings/data/media_picker.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/screenshot_taker.dart';
import 'package:augustyniak_capture/features/recordings/domain/upload_grouping.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/hotkey_binding.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/hotkey_registrar.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/shortcut_action.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/shortcut_link.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/shortcut_link_source.dart';
import 'package:augustyniak_capture/features/shortcuts/presentation/shortcut_link_dispatcher.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/window_presenter.dart';
import 'package:augustyniak_capture/features/shortcuts/presentation/quick_capture_panel.dart';
import 'package:augustyniak_capture/features/shortcuts/presentation/shortcuts_coordinator.dart';
import 'package:augustyniak_capture/features/timer/presentation/focus_timer_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';

class _FakeRepository extends RecordingsRepository {
  _FakeRepository(this.directory);

  final Directory directory;
  List<Recording> saved = <Recording>[];

  @override
  Future<File> createSourceFile(String id, String extension) async =>
      File(p.join(directory.path, '$id.$extension'));

  @override
  Future<List<Recording>> loadAll() async => <Recording>[];

  @override
  Future<void> saveAll(List<Recording> recordings) async {
    saved = List<Recording>.from(recordings);
  }
}

class _FakePicker implements MediaPicker {
  CaptureType? requested;

  @override
  Future<List<PickedMedia>> pick(CaptureType type) async {
    requested = type;
    // Cancelled — the capture path itself is covered elsewhere.
    return const <PickedMedia>[];
  }
}

class _FakePlayer implements AudioPlayer {
  @override
  Stream<void> get onPlayerComplete => const Stream<void>.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

/// Denies the microphone, which is enough to prove the hotkey reached
/// `startRecording` without needing a real capture device.
class _DenyingRecorder implements AudioRecorder {
  @override
  Future<bool> hasPermission({bool request = true}) async => false;
  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

/// Grants the microphone, so `startRecording` runs to completion and leaves the
/// controller in the recording state a second press has to toggle back off.
///
/// [start]/[stop] are written out rather than left to `noSuchMethod`: the stop
/// path has to hand back a file that exists with length > 0, or the capture
/// fails on the persistence invariant and the toggle never completes.
class _GrantingRecorder implements AudioRecorder {
  String? path;

  @override
  Future<bool> hasPermission({bool request = true}) async => true;

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    this.path = path;
    File(path).writeAsBytesSync(<int>[0, 1, 2, 3]);
  }

  @override
  Future<String?> stop() async => path;

  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

class _StreamSource implements ShortcutLinkSource {
  _StreamSource(this.links);

  @override
  final Stream<Uri> links;
}

class _FakeRegistrar implements HotkeyRegistrar {
  int applyCount = 0;
  int unregisterCount = 0;
  bool throwOnApply = false;
  Completer<void>? gate;
  Set<ShortcutAction> refuse = const <ShortcutAction>{};
  Map<ShortcutAction, HotkeyBinding> applied =
      const <ShortcutAction, HotkeyBinding>{};

  @override
  Future<Set<ShortcutAction>> apply(
    Map<ShortcutAction, HotkeyBinding> bindings,
    ShortcutTrigger onTriggered,
  ) async {
    applyCount++;
    final Completer<void>? pending = gate;
    if (pending != null) await pending.future;
    if (throwOnApply) throw StateError('platform channel unavailable');
    applied = bindings;
    return refuse;
  }

  @override
  Future<void> unregisterAll() async {
    unregisterCount++;
  }
}

class _CountingPresenter implements WindowPresenter {
  int presents = 0;
  int overlays = 0;

  @override
  Future<void> present() async {
    // A real suspension point. Raising a window is an OS round-trip; a guard
    // that only holds when this completes synchronously is a false pass.
    await Future<void>.delayed(Duration.zero);
    presents++;
  }

  @override
  Future<void> enterOverlay(Size size) async {
    await Future<void>.delayed(Duration.zero);
    overlays++;
  }

  @override
  Future<void> exitOverlay() async {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Writes a PNG where the platform tool would, and notes how many times the
/// window had been raised by then — a screenshot hotkey that raises the app
/// first photographs the app.
class _ShotTaker implements ScreenshotTaker {
  _ShotTaker(this.presenter);

  final _CountingPresenter presenter;
  int? presentsAtCapture;
  bool cancel = false;

  @override
  bool get isAvailable => true;

  @override
  Future<void> capture(File destination) async {
    presentsAtCapture = presenter.presents;
    await Future<void>.delayed(Duration.zero);
    if (!cancel) await destination.writeAsBytes(<int>[0x89, 0x50, 1, 2]);
  }
}

/// Records the controller entry points a quick-capture action may reach, so a
/// test can assert exactly one call with the right arguments.
class _SpyController extends RecordingsController {
  _SpyController({required super.repository, required super.mediaPicker})
    : super(
        transcriptionService: const DisabledTranscriptionService(),
        recorder: _DenyingRecorder(),
        player: _FakePlayer(),
      );

  final List<String> calls = <String>[];
  bool recording = false;

  @override
  bool get isRecording => recording;

  @override
  Future<String?> captureScreenshot({bool withVoiceComment = false}) async {
    calls.add('screenshot(voice=$withVoiceComment)');
    if (withVoiceComment) recording = true;
    return 'id';
  }

  @override
  Future<void> startRecording({String? appendTo}) async {
    calls.add('startRecording');
    recording = true;
  }

  @override
  Future<void> stopRecording() async {
    calls.add('stopRecording');
    recording = false;
  }

  @override
  Future<void> addUpload(
    CaptureType type, {
    String? appendTo,
    UploadGroupingChooser? chooseGrouping,
  }) async {
    calls.add('addUpload(${type.name})');
  }

  @override
  Future<String?> capturePhoto() async {
    calls.add('capturePhoto');
    return null;
  }

  @override
  Future<String?> captureVideo({bool fromVoice = false}) async {
    calls.add('captureVideo');
    return null;
  }
}

void main() {
  late Directory appDir;
  late _FakeRepository repository;
  late _FakePicker picker;
  late RecordingsController recordings;
  late _FakeRegistrar registrar;
  late _CountingPresenter presenter;
  late FocusTimerController focusTimer;
  late int noteCalls;
  late int queueReveals;
  late int timerReveals;
  late int clipboardHistoryCalls;
  late int quickCaptureCalls;
  late Completer<void>? noteGate;
  late bool noteThrows;

  ShortcutsCoordinator build() => ShortcutsCoordinator(
    recordings: recordings,
    composeTextNote: () async {
      noteCalls++;
      final Completer<void>? gate = noteGate;
      if (gate != null) await gate.future;
      if (noteThrows) throw StateError('sheet blew up');
    },
    onToggleClipboardHistory: () async {
      clipboardHistoryCalls++;
    },
    onQuickCapture: () async {
      quickCaptureCalls++;
    },
    revealQueue: () async {
      // A real suspension point, like the presenter: the shell's version
      // calls setState behind an await.
      await Future<void>.delayed(Duration.zero);
      queueReveals++;
    },
    focusTimer: focusTimer,
    revealTimer: () async {
      await Future<void>.delayed(Duration.zero);
      timerReveals++;
    },
    registrar: registrar,
    windowPresenter: presenter,
  );

  /// A binding that is not in the defaults, for "did the map actually change"
  /// assertions.
  HotkeyBinding altF9() => HotkeyBinding.fromKeys(
    physical: PhysicalKeyboardKey.f9,
    logical: LogicalKeyboardKey.f9,
    modifiers: const <HotkeyModifier>{HotkeyModifier.control},
  );

  setUp(() {
    appDir = Directory.systemTemp.createTempSync(
      'augustyniak_capture_shortcuts_',
    );
    repository = _FakeRepository(appDir);
    picker = _FakePicker();
    recordings = RecordingsController(
      repository: repository,
      transcriptionService: const DisabledTranscriptionService(),
      mediaPicker: picker,
      recorder: _DenyingRecorder(),
      player: _FakePlayer(),
    );
    registrar = _FakeRegistrar();
    presenter = _CountingPresenter();
    focusTimer = FocusTimerController();
    noteCalls = 0;
    queueReveals = 0;
    timerReveals = 0;
    clipboardHistoryCalls = 0;
    quickCaptureCalls = 0;
    noteGate = null;
    noteThrows = false;
  });

  tearDown(() {
    focusTimer.dispose();
    recordings.dispose();
    appDir.deleteSync(recursive: true);
  });

  group('dispatch', () {
    test('toggleTimer starts a session and surfaces the tab it runs on', () async {
      final ShortcutsCoordinator coordinator = build();

      await coordinator.handle(ShortcutAction.toggleTimer);

      expect(focusTimer.isRunning, isTrue);
      // Raised *after* the session started, never before — and on the Timer
      // tab, because a session started from a hotkey is otherwise
      // indistinguishable from a hotkey that was never registered.
      expect(presenter.presents, 1);
      expect(timerReveals, 1);
      expect(queueReveals, 0);
    });

    test('pausing from the hotkey leaves the window where it was', () async {
      final ShortcutsCoordinator coordinator = build();
      await coordinator.handle(ShortcutAction.toggleTimer);
      presenter.presents = 0;
      timerReveals = 0;

      await coordinator.handle(ShortcutAction.toggleTimer);

      expect(focusTimer.isPaused, isTrue);
      // The asymmetry is the design: pausing is a decision already taken, and
      // dragging the app over the work would undo the point of a global hotkey.
      expect(presenter.presents, 0);
      expect(timerReveals, 0);
    });

    test('a host with no timer treats the action as a no-op', () async {
      final ShortcutsCoordinator coordinator = ShortcutsCoordinator(
        recordings: recordings,
        composeTextNote: () async => noteCalls++,
        registrar: registrar,
        windowPresenter: presenter,
      );

      await coordinator.handle(ShortcutAction.toggleTimer);

      // Nothing raised, nothing thrown — the same degradation as a missing
      // `revealQueue`.
      expect(presenter.presents, 0);
    });

    test('showWindow raises the window and does nothing else', () async {
      final ShortcutsCoordinator coordinator = build();

      await coordinator.handle(ShortcutAction.showWindow);

      expect(presenter.presents, 1);
      expect(recordings.recordings, isEmpty);
      expect(noteCalls, 0);
    });

    test(
      'toggleRecording captures first, then surfaces the Queue tab',
      () async {
        await recordings.initialize();
        final ShortcutsCoordinator coordinator = build();

        await coordinator.handle(ShortcutAction.toggleRecording);

        // The denied microphone proves `startRecording` actually ran.
        expect(recordings.error, 'Microphone permission denied.');
        // A recording started from a global hotkey is invisible otherwise: both
        // the running timer and this error are drawn on the Queue tab only.
        expect(presenter.presents, 1);
        expect(queueReveals, 1);
      },
    );

    test('stopping a recording leaves the window where it was', () async {
      // Not symmetry for its own sake: the capture is already persisted by then,
      // and raising the window would yank the user out of whatever they went
      // back to — which is the reason a global record hotkey exists.
      recordings.dispose();
      recordings = RecordingsController(
        repository: repository,
        transcriptionService: const DisabledTranscriptionService(),
        mediaPicker: picker,
        recorder: _GrantingRecorder(),
        player: _FakePlayer(),
      );
      await recordings.initialize();
      final ShortcutsCoordinator coordinator = build();

      await coordinator.handle(ShortcutAction.toggleRecording);
      // Asserted rather than merely recorded: without it this test would still
      // pass if the start branch had silently stopped raising the window too.
      expect(recordings.isRecording, isTrue);
      expect(presenter.presents, 1);
      expect(queueReveals, 1);

      await coordinator.handle(ShortcutAction.toggleRecording);

      expect(recordings.isRecording, isFalse);
      expect(presenter.presents, 1);
      expect(queueReveals, 1);
    });

    test('newTextNote raises the window before opening the sheet', () async {
      final ShortcutsCoordinator coordinator = build();

      await coordinator.handle(ShortcutAction.newTextNote);

      expect(presenter.presents, 1);
      expect(noteCalls, 1);
    });

    test('toggleClipboardHistory runs the callback without raising the app', () async {
      final ShortcutsCoordinator coordinator = build();

      await coordinator.handle(ShortcutAction.toggleClipboardHistory);

      expect(clipboardHistoryCalls, 1);
      // The callback opens a compact overlay itself and, before that, writes
      // down the window it will paste back into. A `present()` here would take
      // that focus first — the palette would be the whole application and the
      // paste target would be us.
      expect(presenter.presents, 0);
    });

    test('a second clipboard press while the palette is open is dropped', () async {
      // Not merely a duplicate sheet. The callback records the window to paste
      // into on its way in, and a second press does that while the palette
      // itself holds the focus — so the recorded target becomes this window and
      // the entry is typed back into the palette the user is standing in.
      final Completer<void> open = Completer<void>();
      final ShortcutsCoordinator coordinator = ShortcutsCoordinator(
        recordings: recordings,
        composeTextNote: () async {},
        onToggleClipboardHistory: () async {
          clipboardHistoryCalls++;
          await open.future;
        },
        registrar: registrar,
        windowPresenter: presenter,
      );

      final Future<void> first = coordinator.handle(
        ShortcutAction.toggleClipboardHistory,
      );
      await Future<void>.delayed(Duration.zero);
      await coordinator.handle(ShortcutAction.toggleClipboardHistory);

      expect(clipboardHistoryCalls, 1);

      // And the lock is released, so the next press after it closes works.
      open.complete();
      await first;
      await coordinator.handle(ShortcutAction.toggleClipboardHistory);
      expect(clipboardHistoryCalls, 2);
    });

    test('quickCapture runs the callback without raising the app', () async {
      final ShortcutsCoordinator coordinator = build();

      await coordinator.handle(ShortcutAction.quickCapture);

      expect(quickCaptureCalls, 1);
      expect(ShortcutAction.quickCapture.needsWindow, isFalse);
      // The shell shows the compact overlay itself; present() would raise the
      // whole app first.
      expect(presenter.presents, 0);
    });

    test('the quickCapture name resolves to the action and has a default', () {
      expect(
        ShortcutAction.fromName('quickCapture'),
        ShortcutAction.quickCapture,
      );
      expect(
        ShortcutDefaults.bindings.containsKey(ShortcutAction.quickCapture),
        isTrue,
      );
    });

    test('a second quickCapture press while the panel is open is dropped', () async {
      final Completer<void> open = Completer<void>();
      final ShortcutsCoordinator coordinator = ShortcutsCoordinator(
        recordings: recordings,
        composeTextNote: () async {},
        onQuickCapture: () async {
          quickCaptureCalls++;
          await open.future;
        },
        registrar: registrar,
        windowPresenter: presenter,
      );

      final Future<void> first = coordinator.handle(
        ShortcutAction.quickCapture,
      );
      await Future<void>.delayed(Duration.zero);
      await coordinator.handle(ShortcutAction.quickCapture);

      expect(quickCaptureCalls, 1);

      open.complete();
      await first;
      await coordinator.handle(ShortcutAction.quickCapture);
      expect(quickCaptureCalls, 2);
    });

    test('quickCapture is dropped while the clipboard palette is open, and vice versa', () async {
      final Completer<void> open = Completer<void>();
      int clipboard = 0;
      int quick = 0;
      final ShortcutsCoordinator coordinator = ShortcutsCoordinator(
        recordings: recordings,
        composeTextNote: () async {},
        onToggleClipboardHistory: () async {
          clipboard++;
          await open.future;
        },
        onQuickCapture: () async {
          quick++;
          await open.future;
        },
        registrar: registrar,
        windowPresenter: presenter,
      );

      // Both share the one overlay window, so only one may be up.
      final Future<void> palette = coordinator.handle(
        ShortcutAction.toggleClipboardHistory,
      );
      await Future<void>.delayed(Duration.zero);
      await coordinator.handle(ShortcutAction.quickCapture);
      expect(quick, 0);
      open.complete();
      await palette;

      await coordinator.handle(ShortcutAction.quickCapture);
      expect(quick, 1);

      final Completer<void> second = Completer<void>();
      final ShortcutsCoordinator reversed = ShortcutsCoordinator(
        recordings: recordings,
        composeTextNote: () async {},
        onToggleClipboardHistory: () async => clipboard++,
        onQuickCapture: () async => second.future,
        registrar: registrar,
        windowPresenter: presenter,
      );
      final Future<void> panel = reversed.handle(ShortcutAction.quickCapture);
      await Future<void>.delayed(Duration.zero);
      await reversed.handle(ShortcutAction.toggleClipboardHistory);
      expect(clipboard, 1);
      second.complete();
      await panel;
      await reversed.handle(ShortcutAction.toggleClipboardHistory);
      expect(clipboard, 2);
    });

    test('the quickCapture flag is released when the callback throws', () async {
      int calls = 0;
      final ShortcutsCoordinator coordinator = ShortcutsCoordinator(
        recordings: recordings,
        composeTextNote: () async {},
        onQuickCapture: () async {
          calls++;
          throw StateError('panel blew up');
        },
        registrar: registrar,
        windowPresenter: presenter,
      );

      await coordinator.handle(ShortcutAction.quickCapture);
      await coordinator.handle(ShortcutAction.quickCapture);

      expect(calls, 2);
    });

    test('the quickCapture deep link reaches onQuickCapture', () async {
      final StreamController<Uri> links = StreamController<Uri>();
      final ShortcutsCoordinator coordinator = build();
      final ShortcutLinkDispatcher dispatcher = ShortcutLinkDispatcher(
        source: _StreamSource(links.stream),
        handle: coordinator.handle,
      )..start();
      await dispatcher.markReady();

      links.add(ShortcutLink.forAction(ShortcutAction.quickCapture));
      await pumpEventQueue();

      expect(quickCaptureCalls, 1);
      expect(presenter.presents, 0);
      await dispatcher.dispose();
      await links.close();
    });

    test('upload shortcuts route to the matching capture type', () async {
      await recordings.initialize();
      final ShortcutsCoordinator coordinator = build();

      await coordinator.handle(ShortcutAction.uploadImage);
      expect(picker.requested, CaptureType.image);
      expect(presenter.presents, 1, reason: 'the file dialog needs the window');

      await coordinator.handle(ShortcutAction.uploadVideo);
      expect(picker.requested, CaptureType.video);

      await coordinator.handle(ShortcutAction.uploadAudio);
      expect(picker.requested, CaptureType.audioUpload);
    });

    test('a second note hotkey while the sheet is open is ignored', () async {
      final ShortcutsCoordinator coordinator = build();
      noteGate = Completer<void>();

      final Future<void> first = coordinator.handle(ShortcutAction.newTextNote);
      // Let the first press travel all the way to the sheet, so the second one
      // is genuinely blocked by the guard rather than by scheduling order.
      await pumpEventQueue();
      expect(noteCalls, 1);

      await coordinator.handle(ShortcutAction.newTextNote);
      await pumpEventQueue();
      expect(noteCalls, 1, reason: 'the sheet must not stack on itself');

      noteGate!.complete();
      await first;

      // Once the sheet closes the shortcut works again.
      noteGate = null;
      await coordinator.handle(ShortcutAction.newTextNote);
      expect(noteCalls, 2);
    });

    test(
      'a throwing sheet is swallowed and still releases the note guard',
      () async {
        final ShortcutsCoordinator coordinator = build();
        noteThrows = true;

        // Must complete normally: a shortcut may never surface an exception.
        await coordinator.handle(ShortcutAction.newTextNote);
        expect(noteCalls, 1);

        noteThrows = false;
        await coordinator.handle(ShortcutAction.newTextNote);
        expect(noteCalls, 2, reason: 'the guard must be released in `finally`');
      },
    );

    test('a press landing after dispose is refused', () async {
      final ShortcutsCoordinator coordinator = build();

      // Not awaited on purpose: this is the window the shell disposes the
      // controller in, and the synchronous `_disposed` flag has to cover it.
      unawaited(coordinator.dispose());
      await coordinator.handle(ShortcutAction.showWindow);

      expect(presenter.presents, 0);
    });
  });

  group('registration', () {
    test(
      're-applying an unchanged map leaves the OS hotkey table alone',
      () async {
        final ShortcutsCoordinator coordinator = build();
        final Map<ShortcutAction, HotkeyBinding> bindings =
            Map<ShortcutAction, HotkeyBinding>.from(ShortcutDefaults.bindings);

        await coordinator.apply(bindings);
        await coordinator.apply(
          Map<ShortcutAction, HotkeyBinding>.from(bindings),
        );

        expect(registrar.applyCount, 1);

        await coordinator.apply(<ShortcutAction, HotkeyBinding>{
          ...bindings,
          ShortcutAction.showWindow: altF9(),
        });
        expect(registrar.applyCount, 2);
      },
    );

    test('overlapping applies are serialized, not interleaved', () async {
      final ShortcutsCoordinator coordinator = build();
      registrar.gate = Completer<void>();

      final Future<Set<ShortcutAction>> first = coordinator.apply(
        ShortcutDefaults.bindings,
      );
      final Future<Set<ShortcutAction>> second = coordinator.apply(
        <ShortcutAction, HotkeyBinding>{
          ...ShortcutDefaults.bindings,
          ShortcutAction.showWindow: altF9(),
        },
      );
      await pumpEventQueue();

      // The registrar unregisters everything before it registers, so a second
      // apply running concurrently could wipe the first one's work mid-loop.
      expect(registrar.applyCount, 1);

      registrar.gate!.complete();
      registrar.gate = null;
      await Future.wait<Set<ShortcutAction>>(<Future<Set<ShortcutAction>>>[
        first,
        second,
      ]);

      expect(registrar.applyCount, 2);
      expect(registrar.applied[ShortcutAction.showWindow], altF9());
    });

    test(
      'a failing registration is logged, not thrown, and stays retryable',
      () async {
        final ShortcutsCoordinator coordinator = build();
        registrar.throwOnApply = true;

        await coordinator.apply(ShortcutDefaults.bindings);
        expect(coordinator.rejected, isEmpty);

        // The retry must not short-circuit on "same map as last time" — a
        // transient platform failure would otherwise wedge the feature off for
        // the rest of the session.
        registrar.throwOnApply = false;
        await coordinator.apply(ShortcutDefaults.bindings);
        expect(registrar.applyCount, 2);
        expect(registrar.applied, isNotEmpty);
      },
    );

    test('refused combinations are reported instead of thrown', () async {
      registrar.refuse = <ShortcutAction>{ShortcutAction.showWindow};
      final ShortcutsCoordinator coordinator = build();

      final Set<ShortcutAction> rejected = await coordinator.apply(
        ShortcutDefaults.bindings,
      );

      expect(rejected, <ShortcutAction>{ShortcutAction.showWindow});
      expect(coordinator.rejected, rejected);
    });

    test(
      'suspend releases everything and resume restores the newest map',
      () async {
        final ShortcutsCoordinator coordinator = build();
        await coordinator.apply(ShortcutDefaults.bindings);
        expect(registrar.applyCount, 1);

        await coordinator.suspend();
        expect(registrar.unregisterCount, greaterThan(0));

        // A rebind saved while the capture sheet is open must not register yet —
        // the OS would swallow the very keys the sheet is trying to read.
        final Map<ShortcutAction, HotkeyBinding> rebound =
            <ShortcutAction, HotkeyBinding>{
              ...ShortcutDefaults.bindings,
              ShortcutAction.toggleRecording: altF9(),
            };
        await coordinator.apply(rebound);
        expect(registrar.applyCount, 1);

        // ...but closing the sheet must pick it up.
        await coordinator.resume();
        expect(registrar.applyCount, 2);
        expect(registrar.applied[ShortcutAction.toggleRecording], altF9());
      },
    );

    test('dispose releases the OS registrations', () async {
      final ShortcutsCoordinator coordinator = build();
      await coordinator.apply(ShortcutDefaults.bindings);

      await coordinator.dispose();

      expect(registrar.unregisterCount, greaterThan(0));
    });
  });

  group('screenshot', () {
    late _ShotTaker taker;
    late RecordingsController shooting;

    ShortcutsCoordinator buildWith(RecordingsController controller) =>
        ShortcutsCoordinator(
          recordings: controller,
          composeTextNote: () async => noteCalls++,
          revealQueue: () async {
            await Future<void>.delayed(Duration.zero);
            queueReveals++;
          },
          registrar: registrar,
          windowPresenter: presenter,
        );

    setUp(() async {
      taker = _ShotTaker(presenter);
      shooting = RecordingsController(
        repository: repository,
        transcriptionService: const DisabledTranscriptionService(),
        mediaPicker: picker,
        screenshotTaker: taker,
        recorder: _GrantingRecorder(),
        player: _FakePlayer(),
      );
      await shooting.initialize();
    });

    tearDown(() => shooting.dispose());

    test('neither screenshot action raises the window before it runs', () {
      expect(ShortcutAction.screenshotCapture.needsWindow, isFalse);
      expect(ShortcutAction.screenshotWithVoiceComment.needsWindow, isFalse);
    });

    test('screenshotCapture saves an image capture without raising the '
        'window', () async {
      await buildWith(shooting).handle(ShortcutAction.screenshotCapture);

      expect(taker.presentsAtCapture, 0);
      expect(shooting.recordings.single.type, CaptureType.image);
      expect(shooting.isRecording, isFalse);
      // The capture is persisted; pulling the app forward would interrupt
      // whatever the user went back to, exactly as a recording stop does.
      expect(presenter.presents, 0);
    });

    test('a cancelled screenshot leaves the queue unchanged', () async {
      taker.cancel = true;

      await buildWith(
        shooting,
      ).handle(ShortcutAction.screenshotWithVoiceComment);

      expect(shooting.recordings, isEmpty);
      expect(shooting.isRecording, isFalse);
      expect(presenter.presents, 0);
      expect(queueReveals, 0);
    });

    test('screenshotWithVoiceComment starts the comment and then surfaces '
        'the queue', () async {
      await buildWith(
        shooting,
      ).handle(ShortcutAction.screenshotWithVoiceComment);

      expect(taker.presentsAtCapture, 0);
      expect(shooting.isRecording, isTrue);
      // Raised only once the microphone is open, for the same reason a
      // recording hotkey is: the running SAVE control lives on the Queue tab.
      expect(presenter.presents, 1);
      expect(queueReveals, 1);

      await shooting.stopRecording();
      expect(shooting.recordings.single.segments, hasLength(2));
    });

    test('both screenshot actions are listed and named for the Config tab', () {
      expect(
        ShortcutAction.fromName('screenshotCapture'),
        ShortcutAction.screenshotCapture,
      );
      expect(ShortcutAction.screenshotCapture.label, 'Screenshot');
      expect(
        ShortcutAction.screenshotWithVoiceComment.label,
        'Screenshot with voice comment',
      );
      // Unbound by default, like the uploads: every plausible combination
      // already belongs to the desktop's own screenshot tool.
      expect(
        ShortcutDefaults.bindings.containsKey(ShortcutAction.screenshotCapture),
        isFalse,
      );
    });
  });

  group('quickCapture returned action', () {
    late _SpyController spy;

    setUp(() {
      spy = _SpyController(repository: repository, mediaPicker: picker);
    });

    tearDown(() => spy.dispose());

    ShortcutsCoordinator buildWith(
      QuickCaptureAction? Function() action, {
      Future<CaptureType?> Function()? chooseUploadType,
    }) => ShortcutsCoordinator(
      recordings: spy,
      composeTextNote: () async {},
      onQuickCapture: () async => action(),
      // Assumed new injectable: the same audio/image/video choice the + menu
      // offers; null means cancelled.
      chooseUploadType: chooseUploadType ?? () async => CaptureType.image,
      revealQueue: () async => queueReveals++,
      registrar: registrar,
      windowPresenter: presenter,
    );

    test('screenshot -> captureScreenshot() once', () async {
      await buildWith(
        () => QuickCaptureAction.screenshot,
      ).handle(ShortcutAction.quickCapture);

      expect(spy.calls, <String>['screenshot(voice=false)']);
      expect(presenter.presents, 0);
    });

    test(
      'screenshotWithVoice -> voice comment, then present + reveal',
      () async {
        await buildWith(
          () => QuickCaptureAction.screenshotWithVoice,
        ).handle(ShortcutAction.quickCapture);

        expect(spy.calls, <String>['screenshot(voice=true)']);
        expect(presenter.presents, 1);
        expect(queueReveals, 1);
      },
    );

    test('voice -> startRecording + present + reveal', () async {
      await buildWith(
        () => QuickCaptureAction.voice,
      ).handle(ShortcutAction.quickCapture);

      expect(spy.calls, <String>['startRecording']);
      expect(presenter.presents, 1);
      expect(queueReveals, 1);
    });

    test('voice while already recording does not stop it', () async {
      spy.recording = true;

      await buildWith(
        () => QuickCaptureAction.voice,
      ).handle(ShortcutAction.quickCapture);

      expect(spy.calls, isEmpty);
      expect(spy.isRecording, isTrue);
    });

    test('upload -> type choice then addUpload(chosen)', () async {
      await buildWith(
        () => QuickCaptureAction.upload,
        chooseUploadType: () async => CaptureType.audioUpload,
      ).handle(ShortcutAction.quickCapture);

      expect(spy.calls, <String>['addUpload(audioUpload)']);
    });

    test('upload with a cancelled type choice does nothing', () async {
      await buildWith(
        () => QuickCaptureAction.upload,
        chooseUploadType: () async => null,
      ).handle(ShortcutAction.quickCapture);

      expect(spy.calls, isEmpty);
    });

    test('photo -> capturePhoto', () async {
      await buildWith(
        () => QuickCaptureAction.photo,
      ).handle(ShortcutAction.quickCapture);

      expect(spy.calls, <String>['capturePhoto']);
    });

    test('video -> captureVideo', () async {
      await buildWith(
        () => QuickCaptureAction.video,
      ).handle(ShortcutAction.quickCapture);

      expect(spy.calls, <String>['captureVideo']);
    });

    test('a null result dispatches nothing', () async {
      await buildWith(() => null).handle(ShortcutAction.quickCapture);

      expect(spy.calls, isEmpty);
    });

    test('the flag is released before the nested dispatch', () async {
      int quickCalls = 0;
      late final ShortcutsCoordinator coordinator;
      coordinator = buildWith(
        () {
          quickCalls++;
          return quickCalls == 1 ? QuickCaptureAction.upload : null;
        },
        chooseUploadType: () async {
          // Runs inside the nested dispatch: a second press must not be dropped.
          await coordinator.handle(ShortcutAction.quickCapture);
          return CaptureType.image;
        },
      );

      await coordinator.handle(ShortcutAction.quickCapture);

      expect(quickCalls, 2);
      expect(spy.calls, <String>['addUpload(image)']);
    });
  });
}
