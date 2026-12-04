import 'dart:io';
import 'dart:ui' as ui;

import 'package:augustyniak_capture/app/app.dart';
import 'package:augustyniak_capture/app/ui_kit.dart';
import 'package:augustyniak_capture/features/shortcuts/presentation/quick_capture_flow.dart';
import 'package:augustyniak_capture/features/shortcuts/presentation/quick_capture_panel.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// On-demand headless render of the quick-capture panel at the real overlay
// size. Skipped unless CAPTURE_QUICK_PNG_DIR is set, so CI is unaffected. Set
// FLUTTER_ROOT too, or icons draw as boxes.

void main() {
  final String? outDir = Platform.environment['CAPTURE_QUICK_PNG_DIR'];
  final bool skip = outDir == null;
  const Key boundaryKey = Key('quick-capture-render');

  tearDown(() => Console.activate(ConsolePalette.dark));

  Future<void> loadFonts(WidgetTester tester) => tester.runAsync(() async {
    // The test binding draws text as boxes; load the real faces.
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

  Future<void> render(
    WidgetTester tester,
    String name,
    ConsolePalette palette, {
    bool cameraAvailable = true,
  }) async {
    tester.view.physicalSize = quickCaptureOverlaySize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await loadFonts(tester);
    Console.activate(palette);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: consoleTheme(palette),
          home: Scaffold(
            backgroundColor: Console.background,
            body: QuickCapturePanel(
              screenshotAvailable: true,
              cameraAvailable: cameraAvailable,
              voiceAvailable: true,
              onSave: (String body) async => true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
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

  testWidgets('renders the panel, dark', skip: skip, (tester) async {
    await render(tester, 'panel-dark', ConsolePalette.dark);
  });

  testWidgets('renders the panel, light', skip: skip, (tester) async {
    await render(tester, 'panel-light', ConsolePalette.light);
  });

  testWidgets('renders the panel without a camera, dark', skip: skip, (
    tester,
  ) async {
    await render(
      tester,
      'panel-nocamera-dark',
      ConsolePalette.dark,
      cameraAvailable: false,
    );
  });
}
