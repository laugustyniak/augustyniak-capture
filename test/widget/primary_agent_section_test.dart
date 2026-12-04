import 'package:augustyniak_capture/app/ui_kit.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/data/project_agent_handoff.dart';
import 'package:augustyniak_capture/features/settings/domain/app_settings.dart';
import 'package:augustyniak_capture/features/settings/presentation/primary_agent_section.dart';
import 'package:augustyniak_capture/features/settings/presentation/settings_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/harness.dart';

String _label(AgentKind kind) =>
    ProjectAgentHandoff.agentLabel(kind).toUpperCase();

void main() {
  Future<SettingsController> pumpSection(
    WidgetTester tester, {
    AppSettings? stored,
  }) async {
    final SettingsController controller = buildSettingsController(
      stored: stored,
    );
    await controller.initialize();
    await tester.pumpWidget(
      hostTab(
        () => SingleChildScrollView(
          child: PrimaryAgentSection(controller: controller),
        ),
        listenable: controller,
      ),
    );
    await tester.pump();
    return controller;
  }

  bool selected(WidgetTester tester, String label) => tester
      .widget<ConsoleChip>(find.widgetWithText(ConsoleChip, label))
      .selected;

  // AC-8
  testWidgets('AC-8: offers NONE and every agent, NONE selected by default', (
    WidgetTester tester,
  ) async {
    await pumpSection(tester);
    expect(
      find.byType(ConsoleChip),
      findsNWidgets(AgentKind.values.length + 1),
    );
    expect(selected(tester, 'NONE'), isTrue);
    for (final AgentKind kind in AgentKind.values) {
      expect(selected(tester, _label(kind)), isFalse);
    }
  });

  // AC-8
  testWidgets('AC-8: shows the stored primary agent', (
    WidgetTester tester,
  ) async {
    await pumpSection(
      tester,
      stored: const AppSettings(primaryAgent: AgentKind.opencode),
    );
    expect(selected(tester, _label(AgentKind.opencode)), isTrue);
    expect(selected(tester, 'NONE'), isFalse);
  });

  // AC-8
  testWidgets('AC-8: tapping a chip persists the agent', (
    WidgetTester tester,
  ) async {
    final SettingsController controller = await pumpSection(tester);
    await tester.tap(find.widgetWithText(ConsoleChip, _label(AgentKind.codex)));
    await tester.pump();
    await tester.pump();
    expect(controller.settings.primaryAgent, AgentKind.codex);
    expect(selected(tester, _label(AgentKind.codex)), isTrue);
  });

  // AC-8
  testWidgets('AC-8: NONE clears it', (WidgetTester tester) async {
    final SettingsController controller = await pumpSection(
      tester,
      stored: const AppSettings(primaryAgent: AgentKind.codex),
    );
    await tester.tap(find.widgetWithText(ConsoleChip, 'NONE'));
    await tester.pump();
    await tester.pump();
    expect(controller.settings.primaryAgent, isNull);
    expect(selected(tester, 'NONE'), isTrue);
  });
}
