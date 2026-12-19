import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import 'settings_controller.dart';

/// Marks this device as the dispatcher: the one that pulls the cloud on a timer
/// and finishes captures other devices left unfinished.
///
/// Device-local and never synced, so each machine decides for itself.
class DispatcherDeviceSection extends StatelessWidget {
  // Not const: the card paints palette colours (see CLAUDE.md, UI).
  DispatcherDeviceSection({super.key, required this.controller});

  final SettingsController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? child) {
        final bool on = controller.dispatcherDevice;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(title: 'DISPATCHER DEVICE'),
            const SizedBox(height: 12),
            ConsoleCard(
              accent: on ? Console.accent : Console.border,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Dispatcher device',
                          style: ConsoleText.fieldLabel,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Only this device pulls the cloud every 2 minutes '
                          'while the app runs and finishes captures other '
                          'devices left unfinished. Desktop only.',
                          style: ConsoleText.hint,
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    key: const ValueKey<String>('dispatcher-device'),
                    value: on,
                    onChanged: controller.setDispatcherDevice,
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
