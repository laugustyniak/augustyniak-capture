import 'dart:io';
import 'dart:ui' as ui;

import 'package:augustyniak_capture/app/app.dart';
import 'package:augustyniak_capture/app/ui_kit.dart';
import 'package:augustyniak_capture/features/recordings/data/capture_draft_store.dart';
import 'package:augustyniak_capture/features/recordings/data/media_picker.dart';
import 'package:augustyniak_capture/features/recordings/presentation/capture_draft_controller.dart';
import 'package:augustyniak_capture/features/recordings/presentation/capture_draft_panel.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recording_view.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:audioplayers/audioplayers.dart';
import 'package:record/record.dart';

import '../support/harness.dart';

// On-demand headless render of the capture screen with a draft, and of the
// queue's DRAFT banner, in both themes. Skipped unless
// CAPTURE_DRAFT_PNG_DIR is set, so CI is unaffected. Set FLUTTER_ROOT too,
// or icons draw as boxes.

class _GrantingRecorder implements AudioRecorder {
  @override
  Future<bool> hasPermission({bool request = true}) async => true;

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    File(path).writeAsBytesSync(<int>[1, 2, 3], flush: true);
    _path = path;
  }

  @override
  Future<String?> stop() async => _path;

  String? _path;

  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

class _FakePlayer implements AudioPlayer {
  @override
  Stream<void> get onPlayerComplete => const Stream<void>.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

void main() {
  final String? outDir = Platform.environment['CAPTURE_DRAFT_PNG_DIR'];
  final bool skip = outDir == null;
  const Key boundaryKey = Key('draft-render');

  late Directory appDir;
  setUp(() => appDir = Directory.systemTemp.createTempSync('draft_render_'));
  tearDown(() {
    Console.activate(ConsolePalette.dark);
    appDir.deleteSync(recursive: true);
  });

  Future<void> loadFonts(WidgetTester tester) => tester.runAsync(() async {
    Future<void> load(String family, List<String> paths) async {
      final FontLoader loader = FontLoader(family);
      for (final String path in paths) {
        if (!File(path).existsSync()) continue;
        final Uint8List bytes = File(path).readAsBytesSync();
        loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      }
      await loader.load();
    }

    const List<String> weights = <String>[
      'Regular',
      'Medium',
      'SemiBold',
      'Bold',
    ];
    await load('SpaceGrotesk', <String>[
      for (final String w in weights) 'assets/fonts/SpaceGrotesk-$w.ttf',
    ]);
    await load('JetBrainsMono', <String>[
      for (final String w in weights) 'assets/fonts/JetBrainsMono-$w.ttf',
    ]);
    final String? root = Platform.environment['FLUTTER_ROOT'];
    if (root != null) {
      await load('MaterialIcons', <String>[
        '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
      ]);
    }
  });

  /// A real PNG, so the thumbnail path is exercised rather than its fallback.
  Future<File> photo() async {
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 64, 64),
      Paint()..color = const Color(0xFF3B82F6),
    );
    canvas.drawCircle(
      const Offset(32, 32),
      18,
      Paint()..color = const Color(0xFFF59E0B),
    );
    final ui.Image image = await recorder.endRecording().toImage(64, 64);
    final ByteData? bytes = await image.toByteData(
      format: ui.ImageByteFormat.png,
    );
    return File(p.join(appDir.path, 'whiteboard.png'))
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  }

  Future<CaptureDraftController> seededDraft(WidgetTester tester) async {
    late CaptureDraftController draft;
    await tester.runAsync(() async {
      draft = CaptureDraftController(
        FileCaptureDraftStore(
          () async => Directory(p.join(appDir.path, 'capture-draft')),
        ),
      );
      await draft.load();
      await draft.addText(
        'Context: this is for the Q3 budget review, keep it short.',
      );
      await draft.addText('https://example.com/specs/budget-q3');
      await draft.addFiles(<PickedMedia>[
        PickedMedia(file: await photo(), mimeType: 'image/png'),
      ]);
      final File pdf = File(p.join(appDir.path, 'brief.pdf'))
        ..writeAsBytesSync(<int>[1, 2, 3]);
      await draft.addFiles(<PickedMedia>[PickedMedia(file: pdf)]);
    });
    return draft;
  }

  Widget host(ConsolePalette palette, Widget body) {
    Console.activate(palette);
    return RepaintBoundary(
      key: boundaryKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: consoleTheme(palette),
        home: Scaffold(backgroundColor: Console.background, body: body),
      ),
    );
  }

  Future<void> snapshot(WidgetTester tester, String name) async {
    final RenderRepaintBoundary boundary = tester
        .renderObject<RenderRepaintBoundary>(find.byKey(boundaryKey));
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage(pixelRatio: 2);
      final ByteData? bytes = await image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      Directory(outDir!).createSync(recursive: true);
      File('$outDir/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  /// Image.file decodes off the fake clock; give it real time, then a frame.
  Future<void> settleImages(WidgetTester tester) async {
    for (int i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  final List<(String, ConsolePalette)> themes = <(String, ConsolePalette)>[
    ('dark', ConsolePalette.dark),
    ('light', ConsolePalette.light),
  ];

  for (final (String name, ConsolePalette palette) in themes) {
    testWidgets('renders the capture screen with a draft, $name', skip: skip, (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadFonts(tester);
      final CaptureDraftController draft = await seededDraft(tester);
      final RecordingsController controller = RecordingsController(
        repository: FakeRecordingsRepository(appDir),
        transcriptionService: const DisabledTranscriptionService(),
        recorder: _GrantingRecorder(),
        player: _FakePlayer(),
      );
      await tester.runAsync(controller.initialize);
      await tester.runAsync(controller.startRecording);
      await tester.pumpWidget(
        host(palette, RecordingView(controller: controller, draft: draft)),
      );
      await settleImages(tester);
      await snapshot(tester, 'capture-screen-$name');
      await tester.runAsync(controller.discardRecording);
      await tester.pump();
      controller.dispose();
      draft.dispose();
    });

    testWidgets('renders the DRAFT banner, $name', skip: skip, (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(420, 120);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadFonts(tester);
      final CaptureDraftController draft = await seededDraft(tester);
      await tester.pumpWidget(
        host(
          palette,
          CaptureDraftBanner(
            draft: draft,
            picker: FakePicker(),
            onSave: () async => true,
          ),
        ),
      );
      await tester.pump();
      await snapshot(tester, 'draft-banner-$name');
      draft.dispose();
    });
  }
}
