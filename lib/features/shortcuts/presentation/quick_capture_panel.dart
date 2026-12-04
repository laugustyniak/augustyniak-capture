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
/// A `false` or a throw keeps the panel open with the text intact and a line of
/// error. The route must be opened with `barrierDismissible: false`: only Esc
/// closes the panel, and never while a save is in flight.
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
  bool _failed = false;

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
    setState(() {
      _saving = true;
      _failed = false;
    });
    bool saved = false;
    try {
      saved = await widget.onSave(input.body);
    } catch (_) {
      // Surfaced as the inline error below; the caller owns logging.
    } finally {
      _saving = false;
    }
    if (!mounted) return;
    if (saved) {
      Navigator.pop(context, true);
    } else {
      setState(() => _failed = true);
    }
  }

  /// Handled on one ancestor of both fields. Esc is closed here because a route
  /// with `barrierDismissible: false` disables the default dismiss shortcut;
  /// `maybePop` still honours the [PopScope] that blocks a close mid-save.
  /// Enter without Shift submits and is swallowed, so the field never sees it —
  /// except while an IME composition is open, where Enter commits the candidate.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.maybePop(context);
      return KeyEventResult.handled;
    }
    if (event.logicalKey != LogicalKeyboardKey.enter) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isShiftPressed) return KeyEventResult.ignored;
    if (!_text.value.composing.isCollapsed ||
        !_name.value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    _submit();
    return KeyEventResult.handled;
  }

  void _clearError() {
    if (_failed) setState(() => _failed = false);
  }

  @override
  Widget build(BuildContext context) {
    final bool isLink = QuickCaptureInput.isLink(_text.text);
    return PopScope(
      canPop: !_saving,
      child: Dialog(
        backgroundColor: Console.surface,
        child: Focus(
          onKeyEvent: _onKey,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                TextField(
                  controller: _text,
                  autofocus: true,
                  minLines: 1,
                  maxLines: 6,
                  onChanged: (_) => _clearError(),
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
                if (isLink)
                  TextField(
                    controller: _name,
                    onChanged: (_) => _clearError(),
                    style: TextStyle(color: Console.text, fontSize: 14),
                    decoration: InputDecoration(
                      labelText: 'Name',
                      hintText: 'Optional',
                      hintStyle: TextStyle(
                        color: Console.dimText,
                        fontSize: 14,
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                if (_failed)
                  Text(
                    'Not saved. Try again.',
                    style: TextStyle(color: Console.redSoft, fontSize: 12),
                  ),
                Text(
                  'Enter saves · Shift+Enter new line · Esc cancels',
                  style: ConsoleText.micro,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
