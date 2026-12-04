import 'dart:io';

import 'package:augustyniak_capture/features/recordings/domain/agent_handoff.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_router.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/route_record.dart';
import 'package:augustyniak_capture/features/recordings/domain/suggested_route.dart';
import 'package:augustyniak_capture/features/recordings/presentation/capture_result_header.dart';
import 'package:augustyniak_capture/features/recordings/presentation/queue_tab.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/app/ui_kit.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/harness.dart';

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
    HandoffAgent(id: 'opencode', label: 'OpenCode', isDefault: false),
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
  late Directory appDir;
  setUp(() => appDir = Directory.systemTemp.createTempSync('sb_chip_'));
  tearDown(() => appDir.deleteSync(recursive: true));

  Future<RecordingsController> pump(
    WidgetTester tester,
    SuggestedRoute suggestion,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'r1',
          title: 'Wire the thing',
          transcript: 'Wire the thing up.',
          projectId: 'p1',
          suggestedRoute: suggestion,
        ),
      ],
      captureRouter: _Router(),
      agentHandoff: _Agents(),
    );
    await tester.pumpWidget(
      hostTab(() => QueueTab(controller: controller), listenable: controller),
    );
    await tester.pump();
    return controller;
  }

  // AC-6
  testWidgets('AC-6: a rule-stamped agent suggestion names rule and agent', (
    WidgetTester tester,
  ) async {
    await pump(
      tester,
      const SuggestedRoute(
        kind: SuggestedRouteKind.agent,
        ruleId: 'R20',
        agent: 'codex',
      ),
    );
    // Uppercase like every other chip label on the card.
    expect(find.textContaining('SWITCHBOARD → CODEX (R20)'), findsOneWidget);
    expect(find.textContaining('HAND OFF TO'), findsNothing);
  });

  // AC-6
  testWidgets('AC-6: a suggestion without ruleId keeps HAND OFF TO', (
    WidgetTester tester,
  ) async {
    await pump(tester, const SuggestedRoute(kind: SuggestedRouteKind.agent));
    expect(find.textContaining('HAND OFF TO CLAUDE CODE'), findsOneWidget);
    expect(find.textContaining('SWITCHBOARD'), findsNothing);
  });

  // AC-6
  testWidgets(
    'AC-6: only the agent kind changes wording, not a ruled command',
    (WidgetTester tester) async {
      await pump(
        tester,
        const SuggestedRoute(kind: SuggestedRouteKind.command, ruleId: 'R10'),
      );
      expect(find.textContaining('SEND TO COMMAND'), findsOneWidget);
      expect(find.textContaining('SWITCHBOARD'), findsNothing);
    },
  );

  // AC-7
  testWidgets('AC-7: tapping the chip opens the sheet on the suggested agent', (
    WidgetTester tester,
  ) async {
    await pump(
      tester,
      const SuggestedRoute(
        kind: SuggestedRouteKind.agent,
        ruleId: 'R20',
        agent: 'opencode',
      ),
    );
    await tester.tap(find.textContaining('SWITCHBOARD'));
    await tester.pumpAndSettle();
    bool selected(String label) => tester
        .widget<ConsoleChip>(find.widgetWithText(ConsoleChip, label))
        .selected;
    expect(selected('OPENCODE'), isTrue);
    expect(selected('CLAUDE CODE'), isFalse);
  });

  // AC-6
  test('AC-6: the result header uses the same wording', () {
    expect(
      CaptureResultHeader.routeLabelFor(
        const SuggestedRouteAction(
          kind: SuggestedRouteKind.agent,
          agentLabel: 'Codex',
          agentId: 'codex',
          ruleId: 'R20',
        ),
      ),
      'Switchboard → Codex (R20)',
    );
    expect(
      CaptureResultHeader.routeLabelFor(
        const SuggestedRouteAction(
          kind: SuggestedRouteKind.agent,
          agentLabel: 'Codex',
        ),
      ),
      'Hand off to Codex',
    );
  });
}
