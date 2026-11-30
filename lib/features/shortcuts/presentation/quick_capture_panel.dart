import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../domain/quick_capture_input.dart';

/// Compact panel behind the `quickCapture` hotkey: one text field, plus an
/// optional Name field once the input is a single http(s) URL.
///
/// Enter saves, Shift+Enter is a newline, Esc closes and persists nothing.
/// [onSave] persists the body and reports whether it landed; the panel pops
/// `true` only after that, so the capture is on disk before the window moves.
class QuickCapturePanel extends StatefulWidget {
  const QuickCapturePanel({required this.onSave, super.key});

  final Future<bool> Function(String body) onSave;

  @override
  State<QuickCapturePanel> createState() => _QuickCapturePanelState();
}

class _QuickCapturePanelState extends State<QuickCapturePanel> {
  final TextEditingController _text = TextEditingController();
  final TextEditingController _name = TextEditingController();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    final QuickCaptureInput? input = QuickCaptureInput.parse(
      _text.text,
      _name.text,
    );
    if (input == null) return;
    _saving = true;
    final bool saved = await widget.onSave(input.body);
    _saving = false;
    if (saved && mounted) Navigator.pop(context, true);
  }

  /// Enter without Shift submits and is swallowed, so the field never sees it.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.enter) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isShiftPressed) return KeyEventResult.ignored;
    _submit();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final bool isLink = QuickCaptureInput.isLink(_text.text);
    return Dialog(
      backgroundColor: Console.surface,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Focus(
              onKeyEvent: _onKey,
              child: TextField(
                controller: _text,
                autofocus: true,
                minLines: 1,
                maxLines: 6,
                style: TextStyle(
                  color: Console.text,
                  fontSize: 14,
                  height: 1.5,
                ),
                decoration: InputDecoration(
                  hintText: 'Type a thought or paste a link…',
                  hintStyle: TextStyle(color: Console.dimText, fontSize: 14),
                  border: InputBorder.none,
                ),
              ),
            ),
            if (isLink)
              Focus(
                onKeyEvent: _onKey,
                child: TextField(
                  controller: _name,
                  style: TextStyle(color: Console.text, fontSize: 14),
                  decoration: InputDecoration(
                    labelText: 'Name',
                    hintText: 'Optional',
                    hintStyle: TextStyle(color: Console.dimText, fontSize: 14),
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Text(
              'Enter saves · Shift+Enter new line · Esc cancels',
              style: ConsoleText.micro,
            ),
          ],
        ),
      ),
    );
  }
}
