import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../domain/quick_capture_input.dart';

/// A capture the panel hands back to its caller instead of starting itself.
/// The panel is never a second capture path: it pops one of these and the
/// caller dispatches it through the same entry point the hotkeys use.
enum QuickCaptureAction {
  voice('Voice note', 'Ctrl+R'),
  screenshot('Screenshot', 'Ctrl+S'),
  screenshotVoice('Screenshot + voice', 'Ctrl+Shift+S'),
  upload('Upload', 'Ctrl+U'),
  photo('Photo', 'Ctrl+P'),
  video('Video', 'Ctrl+Shift+V');

  const QuickCaptureAction(this.label, this.hint);

  final String label;
  final String hint;
}

/// Compact panel behind the `quickCapture` hotkey: one text field, plus an
/// optional Name field once the input is a single http(s) URL.
///
/// Enter saves, Shift+Enter is a newline, Esc closes and persists nothing.
/// [onSave] persists the body and reports whether it landed; the panel pops
/// `true` only after that, so the capture is on disk before the window moves.
/// A `false` or a throw keeps the panel open with the text intact and a line of
/// error. The route must be opened with `barrierDismissible: false`: only Esc
/// closes the panel, and never while a save is in flight.
///
/// Under the field a strip of chips starts any other capture: Ctrl (or Meta)
/// plus a letter, no Alt. The strip is inert while a draft is typed or a save
/// is in flight, and an unavailable action is neither shown nor bound. The
/// panel pops the chosen [QuickCaptureAction]; a save still pops `true`.
class QuickCapturePanel extends StatefulWidget {
  // Not const: the strip paints palette colours (see CLAUDE.md, UI).
  QuickCapturePanel({
    required this.onSave,
    this.screenshotAvailable = false,
    this.cameraAvailable = false,
    this.voiceAvailable = true,
    super.key,
  });

  final Future<bool> Function(String body) onSave;
  final bool screenshotAvailable;
  final bool cameraAvailable;
  final bool voiceAvailable;

  @override
  State<QuickCapturePanel> createState() => _QuickCapturePanelState();
}

class _QuickCapturePanelState extends State<QuickCapturePanel> {
  final TextEditingController _text = TextEditingController();
  final TextEditingController _name = TextEditingController();
  final FocusNode _textFocus = FocusNode();
  final FocusNode _nameFocus = FocusNode();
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
    _textFocus.dispose();
    _nameFocus.dispose();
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
    final QuickCaptureAction? chord = _chordAction(event);
    if (chord != null) {
      // Swallowed even when unavailable or inert, so Ctrl+S in the field never
      // reaches it; the action itself is gated in _choose.
      _choose(chord);
      return KeyEventResult.handled;
    }
    if (event.logicalKey != LogicalKeyboardKey.enter) {
      return KeyEventResult.ignored;
    }
    // A focused chip activates on Enter itself; only the fields submit.
    if (!_textFocus.hasFocus && !_nameFocus.hasFocus) {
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

  bool _available(QuickCaptureAction a) => switch (a) {
    QuickCaptureAction.voice => widget.voiceAvailable,
    QuickCaptureAction.screenshot ||
    QuickCaptureAction.screenshotVoice => widget.screenshotAvailable,
    QuickCaptureAction.upload => true,
    QuickCaptureAction.photo ||
    QuickCaptureAction.video => widget.cameraAvailable,
  };

  bool get _stripActive => !_saving && _text.text.isEmpty;

  void _choose(QuickCaptureAction action) {
    if (!_stripActive || !_available(action)) return;
    Navigator.pop(context, action);
  }

  QuickCaptureAction? _chordAction(KeyEvent event) {
    final HardwareKeyboard kb = HardwareKeyboard.instance;
    if (!(kb.isControlPressed || kb.isMetaPressed) || kb.isAltPressed) {
      return null;
    }
    final bool shift = kb.isShiftPressed;
    final LogicalKeyboardKey key = event.logicalKey;
    if (key == LogicalKeyboardKey.keyR && !shift) {
      return QuickCaptureAction.voice;
    }
    if (key == LogicalKeyboardKey.keyS) {
      return shift
          ? QuickCaptureAction.screenshotVoice
          : QuickCaptureAction.screenshot;
    }
    if (key == LogicalKeyboardKey.keyU && !shift) {
      return QuickCaptureAction.upload;
    }
    if (key == LogicalKeyboardKey.keyP && !shift) {
      return QuickCaptureAction.photo;
    }
    if (key == LogicalKeyboardKey.keyV && shift) {
      return QuickCaptureAction.video;
    }
    return null;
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
                  focusNode: _textFocus,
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
                    focusNode: _nameFocus,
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
                _strip(),
                const SizedBox(height: 8),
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

  Widget _strip() {
    final bool active = _stripActive;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        for (final QuickCaptureAction a in QuickCaptureAction.values)
          if (_available(a))
            _ActionChip(
              key: ValueKey<String>('quick-capture-${a.name}'),
              action: a,
              onPressed: active ? () => _choose(a) : null,
            ),
      ],
    );
  }
}

/// One focusable chip: label plus its key hint. Tab reaches it, Enter and
/// Space activate it (InkWell's default activators).
class _ActionChip extends StatelessWidget {
  _ActionChip({required this.action, required this.onPressed, super.key});

  final QuickCaptureAction action;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onPressed != null;
    return Opacity(
      opacity: enabled ? 1 : 0.4,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            border: Border.all(color: Console.border),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                action.label,
                style: TextStyle(color: Console.text, fontSize: 12),
              ),
              const SizedBox(width: 6),
              Text(action.hint, style: ConsoleText.micro),
            ],
          ),
        ),
      ),
    );
  }
}
