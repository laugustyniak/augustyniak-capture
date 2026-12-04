import 'dart:io';
import 'dart:ui' as ui;

import 'package:augustyniak_capture/app/app.dart';
import 'package:augustyniak_capture/app/ui_kit.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/domain/agent_handoff.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_router.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/route_record.dart';
import 'package:augustyniak_capture/features/recordings/domain/suggested_route.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/recordings/presentation/queue_tab.dart';
import 'package:augustyniak_capture/features/settings/domain/app_settings.dart';
import 'package:augustyniak_capture/features/settings/presentation/primary_agent_section.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/harness.dart';

// On-demand headless render of the Switchboard UI in both themes. Skipped
// unless CAPTURE_SWITCHBOARD_PNG_DIR is set, so CI is unaffected. Set
// FLUTTER_ROOT too, or icons draw as boxes.

class _Router implements CaptureRouter {
  @override
  bool canRoute(String? projectId) => true;
  @override
  RouteKind? resolvedKind(RoutedCapture capture) => RouteKind.command;
  @override
  Future<RouteRecord> route(RoutedCapture capture) =>
      throw UnimplementedError();
}

class _Agents implements AgentHandoff {
  @override
  List<HandoffAgent> agentsFor(String? projectId) => const <HandoffAgent>[
    HandoffAgent(id: 'claudeCode', label: 'Claude Code', isDefault: true),
    HandoffAgent(id: 'codex', label: 'Codex', isDefault: false),
  ];
  @override
  String taskPathFor(String captureId) => '.agent-tasks/$captureId.md';
  @override
  String? workspacePathFor(String captureId, String? projectId) => null;
  @override
  Future<void> attach(String sessionName) async {}
  @override
  String promptFor(RoutedCapture capture) => capture.body;
  @override
  Future<AgentHandoffResult> handoff(AgentHandoffRequest request) =>
      throw UnimplementedError();
}

void main() {
  final String? outDir = Platform.environment['CAPTURE_SWITCHBOARD_PNG_DIR'];
  final bool skip = outDir == null;
  const Key boundaryKey = Key('switchboard-render');

  late Directory appDir;
  setUp(() => appDir = Directory.systemTemp.createTempSync('sb_render_'));
  tearDown(() {
    Console.activate(ConsolePalette.dark);
    appDir.deleteSync(recursive: true);
  });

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

  Widget host(ConsolePalette palette, Widget body) {
    Console.activate(palette);
    return RepaintBoundary(
      key: boundaryKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: consoleTheme(palette),
        home: Scaffold(
          backgroundColor: Console.background,
          body: Padding(padding: const EdgeInsets.all(16), child: body),
        ),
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

  final List<(String, ConsolePalette)> themes = <(String, ConsolePalette)>[
    ('dark', ConsolePalette.dark),
    ('light', ConsolePalette.light),
  ];

  for (final (String name, ConsolePalette palette) in themes) {
    testWidgets('renders the SWITCHBOARD chip, $name', skip: skip, (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(900, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadFonts(tester);
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'r1',
            title: 'Wire the thing',
            transcript: 'Wire the thing up.',
            projectId: 'p1',
            suggestedRoute: const SuggestedRoute(
              kind: SuggestedRouteKind.agent,
              ruleId: 'R20',
              agent: 'codex',
            ),
          ),
        ],
        captureRouter: _Router(),
        agentHandoff: _Agents(),
      );
      await tester.pumpWidget(
        host(palette, QueueTab(controller: controller)),
      );
      await tester.pump();
      await snapshot(tester, 'chip-$name');
    });

    testWidgets('renders PrimaryAgentSection, $name', skip: skip, (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(900, 360);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadFonts(tester);
      final controller = buildSettingsController(
        stored: const AppSettings(primaryAgent: AgentKind.codex),
      );
      await controller.initialize();
      await tester.pumpWidget(
        host(palette, PrimaryAgentSection(controller: controller)),
      );
      await tester.pump();
      await snapshot(tester, 'primary-agent-$name');
    });
  }
}
