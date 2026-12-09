import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../domain/session_host.dart';
import 'settings_controller.dart';

/// Where a capture handed off to an agent opens its session.
class SessionHostSection extends StatelessWidget {
  // Not const: the chips paint palette colours (see CLAUDE.md, UI).
  SessionHostSection({super.key, required this.controller});

  final SettingsController controller;

  @override
  Widget build(BuildContext context) {
    final SessionHost current = controller.sessionHost;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionHeader(title: 'SESSION HOST'),
        const SizedBox(height: 12),
        ConsoleCard(
          accent: Console.accent,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Where a capture handed off to an agent opens its session. '
                'HERDR adds a tab to the project\'s space in the Herdr app; '
                'ZELLIJ opens a terminal window. Background handoffs are '
                'unaffected.',
                style: ConsoleText.hint,
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final SessionHost host in SessionHost.values)
                    ConsoleChip(
                      label: host.label.toUpperCase(),
                      selected: current == host,
                      onSelected: () => controller.setSessionHost(host),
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
