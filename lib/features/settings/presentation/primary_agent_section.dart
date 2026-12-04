import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../../projects/domain/project.dart';
import '../../recordings/data/project_agent_handoff.dart';
import 'settings_controller.dart';

/// The coding agent this device hands a capture to when the project names none.
///
/// Device-local and never synced. A project's own default agent still wins; this
/// only fills the gap, and Switchboard's R20 names whichever agent that yields.
class PrimaryAgentSection extends StatelessWidget {
  // Not const: the chips paint palette colours (see CLAUDE.md, UI).
  PrimaryAgentSection({super.key, required this.controller});

  final SettingsController controller;

  @override
  Widget build(BuildContext context) {
    final AgentKind? primary = controller.primaryAgent;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionHeader(title: 'PRIMARY AGENT'),
        const SizedBox(height: 12),
        ConsoleCard(
          accent: primary != null ? Console.accent : Console.border,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'The agent a capture is handed to when its project sets no '
                'default of its own. Switchboard names it on agent tasks and '
                'the handoff sheet opens on it. Kept on this device only.',
                style: ConsoleText.hint,
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  ConsoleChip(
                    label: 'NONE',
                    selected: primary == null,
                    onSelected: () => controller.setPrimaryAgent(null),
                  ),
                  for (final AgentKind kind in AgentKind.values)
                    ConsoleChip(
                      label: ProjectAgentHandoff.agentLabel(kind).toUpperCase(),
                      selected: primary == kind,
                      onSelected: () => controller.setPrimaryAgent(kind),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
