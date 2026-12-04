import 'dart:io';

import 'package:augustyniak_capture/app/ui_kit.dart';
import 'package:augustyniak_capture/features/projects/domain/agent_session_launcher.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/data/project_agent_handoff.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/handoff_sheet.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/harness.dart';

class _NoLauncher implements AgentSessionLauncher {
  @override
  Future<AgentSessionLaunchResult> launch(AgentSessionLaunchRequest request) =>
      throw UnimplementedError();
  @override
  Future<void> attach(String sessionName) async {}
}

void main() {
  late Directory appDir;
  late Directory repo;

  setUp(() {
    appDir = Directory.systemTemp.createTempSync('sheet-pre-app-');
    repo = Directory.systemTemp.createTempSync('sheet-pre-repo-');
  });
  tearDown(() {
    appDir.deleteSync(recursive: true);
    repo.deleteSync(recursive: true);
  });

  Future<void> open(
    WidgetTester tester, {
    AgentKind? projectDefault,
    AgentKind? primary,
    String? preselect,
  }) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', transcript: 'Body.'),
      ],
      agentHandoff: ProjectAgentHandoff(
        projectById: (String id) => Project(
          id: 'p1',
          name: 'Acme',
          repoPath: repo.path,
          defaultAgent: projectDefault,
        ),
        launcher: _NoLauncher(),
        primaryAgent: () => primary,
      ),
    );
    await tester.pumpWidget(
      hostTab(
        () => Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => showHandoffSheet(
              context,
              controller: controller,
              recording: controller.recordings.single,
              projectName: 'Acme',
              preselectAgentId: preselect,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  String? selected(WidgetTester tester) {
    final List<String> on = <String>[
      for (final String label in <String>[
        'CODEX',
        'CLAUDE CODE',
        'ANTIGRAVITY',
        'GEMINI CLI',
        'OPENCODE',
      ])
        if (tester
            .widget<ConsoleChip>(find.widgetWithText(ConsoleChip, label))
            .selected)
          label,
    ];
    expect(on, hasLength(1));
    return on.single;
  }

  // AC-7
  testWidgets('AC-7: preselectAgentId wins over the project default', (
    WidgetTester tester,
  ) async {
    await open(
      tester,
      projectDefault: AgentKind.antigravity,
      primary: AgentKind.codex,
      preselect: AgentKind.opencode.name,
    );
    expect(selected(tester), 'OPENCODE');
  });

  // AC-7
  testWidgets('AC-7: an unknown preselectAgentId falls back to the default', (
    WidgetTester tester,
  ) async {
    await open(
      tester,
      projectDefault: AgentKind.antigravity,
      preselect: 'hal9000',
    );
    expect(selected(tester), 'ANTIGRAVITY');
  });

  // AC-7
  testWidgets(
    'AC-7: primaryAgent is preselected with no suggestion or default',
    (WidgetTester tester) async {
      await open(tester, primary: AgentKind.geminiCli);
      expect(selected(tester), 'GEMINI CLI');
    },
  );

  // AC-7
  testWidgets('AC-7: the project default beats primaryAgent', (
    WidgetTester tester,
  ) async {
    await open(
      tester,
      projectDefault: AgentKind.claudeCode,
      primary: AgentKind.codex,
    );
    expect(selected(tester), 'CLAUDE CODE');
  });
}
