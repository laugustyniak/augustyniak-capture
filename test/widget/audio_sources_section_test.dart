import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:augustyniak_capture/app/app.dart';
import 'package:augustyniak_capture/app/ui_kit.dart';
import 'package:augustyniak_capture/features/audio_sources/data/audio_source_repository.dart';
import 'package:augustyniak_capture/features/audio_sources/domain/audio_source.dart';
import 'package:augustyniak_capture/features/audio_sources/domain/audio_source_service.dart';
import 'package:augustyniak_capture/features/audio_sources/presentation/audio_sources_controller.dart';
import 'package:augustyniak_capture/features/audio_sources/presentation/audio_sources_section.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(() async {
    await _loadFont('SpaceGrotesk', 'assets/fonts/SpaceGrotesk-Regular.ttf');
    await _loadFont('JetBrainsMono', 'assets/fonts/JetBrainsMono-Regular.ttf');
    await _loadFont('MaterialIcons', 'fonts/MaterialIcons-Regular.otf');
  });

  const AudioSourceSnapshot inventory = AudioSourceSnapshot(
    microphones: <AudioSource>[
      AudioSource(
        id: 'built-in',
        label: 'Built-in microphone',
        isMonitor: false,
      ),
      AudioSource(id: 'usb', label: 'Studio USB microphone', isMonitor: false),
    ],
    outputs: <AudioSource>[
      AudioSource(
        id: 'speakers.monitor',
        label: 'Built-in speakers',
        isMonitor: true,
      ),
    ],
    defaultMicrophoneId: 'built-in',
  );

  Future<({AudioSourcesController controller, _FakeService service})>
  controllerWith({
    AudioSourceSelection selection = const AudioSourceSelection(),
    AudioSourceSnapshot snapshot = inventory,
    bool supported = true,
    bool recordingLocked = false,
    AudioSourceRepository? repository,
  }) async {
    final _FakeService service = _FakeService(
      snapshot: snapshot,
      supported: supported,
    );
    final AudioSourcesController controller = AudioSourcesController(
      service: service,
      repository: repository ?? _MemoryRepository(selection),
      recordingLocked: () => recordingLocked,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    return (controller: controller, service: service);
  }

  Future<void> pumpSection(
    WidgetTester tester,
    AudioSourcesController controller, {
    bool recordingLocked = false,
    bool active = true,
    Size size = const Size(900, 900),
    bool screenshotBoundary = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: consoleTheme(ConsolePalette.dark),
        home: ConsolePaletteScope(
          builder: (BuildContext context) => Scaffold(
            body: SingleChildScrollView(
              child: RepaintBoundary(
                key: screenshotBoundary
                    ? const ValueKey<String>('audio-sources-screenshot')
                    : null,
                child: AudioSourcesSection(
                  controller: controller,
                  recordingLocked: recordingLocked,
                  active: active,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('does not enumerate or open audio before an explicit action', (
    WidgetTester tester,
  ) async {
    final value = await controllerWith();

    await pumpSection(tester, value.controller);

    expect(find.text('AUDIO SOURCES'), findsOneWidget);
    expect(find.text('System default microphone'), findsOneWidget);
    expect(find.text('Off'), findsOneWidget);
    expect(find.text('REFRESH DEVICES'), findsOneWidget);
    expect(value.service.loadCalls, 0);
    expect(value.service.previewCalls, 0);
  });

  testWidgets('refresh reveals devices and test reports both live levels', (
    WidgetTester tester,
  ) async {
    final value = await controllerWith();
    await pumpSection(tester, value.controller);

    await tester.tap(find.text('REFRESH DEVICES'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('microphone-picker')));
    await tester.pumpAndSettle();
    expect(find.text('Studio USB microphone'), findsOneWidget);
    await tester.tap(find.text('System default microphone').last);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('system-audio-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Built-in speakers').last);
    await tester.pump();
    await tester.tap(find.text('TEST SOURCES'));
    await tester.pump();

    value.service.microphone.levelsController.add(0.24);
    value.service.output.levelsController.add(0.78);
    await tester.pump();

    expect(find.text('24%'), findsOneWidget);
    expect(find.text('78%'), findsOneWidget);
    expect(find.text('STOP TEST'), findsOneWidget);
    expect(value.service.previewCalls, 2);
  });

  testWidgets('recording lock disables refresh, selection and signal test', (
    WidgetTester tester,
  ) async {
    final value = await controllerWith();
    await value.controller.refresh();

    await pumpSection(tester, value.controller, recordingLocked: true);

    expect(
      tester
          .widget<DropdownButton<String?>>(
            find.descendant(
              of: find.byKey(const ValueKey<String>('microphone-picker')),
              matching: find.byType(DropdownButton<String?>),
            ),
          )
          .onChanged,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'REFRESH DEVICES'),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'TEST SOURCES'),
          )
          .onPressed,
      isNull,
    );
    expect(find.textContaining('Stop the current recording'), findsOneWidget);
  });

  testWidgets('a failed save restores both controlled source pickers', (
    WidgetTester tester,
  ) async {
    final _MemoryRepository repository = _MemoryRepository(
      const AudioSourceSelection(),
    )..failSave = true;
    final value = await controllerWith(repository: repository);
    await value.controller.refresh();
    await pumpSection(tester, value.controller);

    await tester.tap(find.byKey(const ValueKey<String>('microphone-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Studio USB microphone').last);
    await tester.pumpAndSettle();

    expect(find.text('System default microphone'), findsOneWidget);
    expect(value.controller.selection.microphoneId, isNull);
    expect(find.textContaining('Could not save'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('system-audio-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Built-in speakers').last);
    await tester.pumpAndSettle();

    expect(find.text('Off'), findsOneWidget);
    expect(value.controller.selection.systemAudioId, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keeps a missing saved source visible after refresh', (
    WidgetTester tester,
  ) async {
    final value = await controllerWith(
      selection: const AudioSourceSelection(
        microphoneId: 'desk-mic',
        systemAudioId: 'old-output',
      ),
    );
    await value.controller.refresh();

    await pumpSection(tester, value.controller);

    expect(find.text('Missing microphone · desk-mic'), findsOneWidget);
    expect(find.text('Missing output · old-output'), findsOneWidget);
    expect(find.textContaining('no longer available'), findsNWidgets(2));
  });

  testWidgets('unsupported platforms explain why controls are unavailable', (
    WidgetTester tester,
  ) async {
    final value = await controllerWith(supported: false);

    await pumpSection(tester, value.controller);

    expect(find.textContaining('Linux with PulseAudio'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'REFRESH DEVICES'),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('shows refresh progress and reports inventory failures', (
    WidgetTester tester,
  ) async {
    final value = await controllerWith();
    final Completer<AudioSourceSnapshot> load =
        Completer<AudioSourceSnapshot>();
    value.service.pendingLoad = load;
    await pumpSection(tester, value.controller);

    await tester.tap(find.text('REFRESH DEVICES'));
    await tester.pump();
    expect(find.text('Refreshing audio devices…'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'REFRESH DEVICES'),
          )
          .onPressed,
      isNull,
    );

    load.completeError(const FormatException('broken inventory'));
    await tester.pump();
    await tester.pump();
    expect(
      find.textContaining('Could not refresh audio sources'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'active preview stops when hidden, locked, inactive or unmounted',
    (WidgetTester tester) async {
      final value = await controllerWith();
      await value.controller.refresh();
      await pumpSection(tester, value.controller);
      await tester.tap(find.text('TEST SOURCES'));
      await tester.pump();
      expect(value.controller.checking, true);

      await pumpSection(tester, value.controller, active: false);
      await tester.pump();
      expect(value.controller.checking, false);
      expect(value.service.microphone.stopCalls, 1);

      await pumpSection(tester, value.controller);
      await tester.tap(find.text('TEST SOURCES'));
      await tester.pump();
      await pumpSection(tester, value.controller, recordingLocked: true);
      await tester.pump();
      expect(value.controller.checking, false);

      await pumpSection(tester, value.controller);
      await tester.tap(find.text('TEST SOURCES'));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(value.controller.checking, false);

      await pumpSection(tester, value.controller);
      await tester.tap(find.text('TEST SOURCES'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(value.controller.checking, false);
    },
  );

  testWidgets('narrow layout has no overflow and keeps the test-only warning', (
    WidgetTester tester,
  ) async {
    final value = await controllerWith();
    await value.controller.refresh();

    await pumpSection(tester, value.controller, size: const Size(390, 1000));

    expect(tester.takeException(), isNull);
    expect(
      find.text('Test only — system audio is not recorded yet'),
      findsOneWidget,
    );
  });

  Future<void> captureReference(
    WidgetTester tester, {
    required String name,
    required Size size,
  }) async {
    final String? directory =
        Platform.environment['CAPTURE_AUDIO_SCREENSHOT_DIR'];
    if (directory == null) return;
    final value = await controllerWith();
    await value.controller.refresh();
    await pumpSection(
      tester,
      value.controller,
      size: size,
      screenshotBoundary: true,
    );
    final RenderRepaintBoundary boundary = tester.renderObject(
      find.byKey(const ValueKey<String>('audio-sources-screenshot')),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage(pixelRatio: 1);
      final ByteData data = (await image.toByteData(
        format: ui.ImageByteFormat.png,
      ))!;
      Directory(directory).createSync(recursive: true);
      File('$directory/$name').writeAsBytesSync(data.buffer.asUint8List());
      image.dispose();
    });
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }

  testWidgets('captures desktop rendered reference when requested', (
    WidgetTester tester,
  ) async {
    await captureReference(
      tester,
      name: 'audio-sources-desktop-1100.png',
      size: const Size(1100, 900),
    );
  });

  testWidgets('captures narrow rendered reference when requested', (
    WidgetTester tester,
  ) async {
    await captureReference(
      tester,
      name: 'audio-sources-narrow-390.png',
      size: const Size(390, 1000),
    );
  });
}

Future<void> _loadFont(String family, String asset) async {
  final FontLoader loader = FontLoader(family)..addFont(rootBundle.load(asset));
  await loader.load();
}

class _MemoryRepository extends AudioSourceRepository {
  _MemoryRepository(this.selection);

  AudioSourceSelection selection;
  bool failSave = false;

  @override
  Future<AudioSourceSelection> load() async => selection;

  @override
  Future<void> save(AudioSourceSelection selection) async {
    if (failSave) throw const FileSystemException('read-only');
    this.selection = selection;
  }
}

class _FakeService implements AudioSourceService {
  _FakeService({required this.snapshot, required this.supported});

  final AudioSourceSnapshot snapshot;
  final bool supported;
  final _FakePreview microphone = _FakePreview();
  final _FakePreview output = _FakePreview();
  int loadCalls = 0;
  int previewCalls = 0;
  Completer<AudioSourceSnapshot>? pendingLoad;

  @override
  bool get isSupported => supported;

  @override
  String? get unavailableReason => supported
      ? null
      : 'Audio source selection requires Linux with PulseAudio or PipeWire.';

  @override
  Future<AudioSourceSnapshot> load() async {
    loadCalls += 1;
    if (pendingLoad != null) return pendingLoad!.future;
    return snapshot;
  }

  @override
  Future<AudioLevelPreview> preview(AudioSource source) async {
    previewCalls += 1;
    return source.isMonitor ? output : microphone;
  }
}

class _FakePreview implements AudioLevelPreview {
  final StreamController<double> levelsController =
      StreamController<double>.broadcast();
  int stopCalls = 0;

  @override
  Stream<double> get levels => levelsController.stream;

  @override
  Future<void> stop() async {
    stopCalls += 1;
  }
}
