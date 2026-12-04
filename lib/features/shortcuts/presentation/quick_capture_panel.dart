import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../domain/quick_capture_input.dart';
import '../domain/window_presenter.dart';

/// What the panel can hand back besides a saved note: the capture the user
/// picked with a chord or a chip. The coordinator runs it once the overlay is
/// gone, so the panel is never in the picture.
enum QuickCaptureAction {
  voice,
  screenshot,
  screenshotWithVoice,
  upload,
  photo,
  video,
}

/// Tall enough for six chips, the Name field and the failed-save line.
const Size quickCaptureOverlaySize = Size(560, 460);

/// Opens the panel as the overlay window and returns the action picked, or null
/// for a saved note or a cancel. [WindowPresenter.exitOverlay] is awaited before
/// returning, so a screenshot dispatched on the result never sees the panel.
Future<QuickCaptureAction?> showQuickCaptureOverlay(
  BuildContext context,
  WindowPresenter presenter, {
  required Future<bool> Function(String body) onSave,
  bool cameraAvailable = false,
}) async {
  await presenter.enterOverlay(quickCaptureOverlaySize);
  try {
    if (!context.mounted) return null;
    final Object? result = await showDialog<Object?>(
      context: context,
      // Only Esc closes the panel (and never mid-save): a stray click on the
      // barrier must not discard what was typed.
      barrierDismissible: false,
      builder: (BuildContext context) => ConsolePaletteScope(
        builder: (BuildContext context) =>
            QuickCapturePanel(onSave: onSave, cameraAvailable: cameraAvailable),
      ),
    );
    return result is QuickCaptureAction ? result : null;
  } finally {
    await presenter.exitOverlay();
  }
}

/// Compact panel behind the `quickCapture` hotkey: one text field, plus an
/// optional Name field once the input is a single http(s) URL.
///
/// Enter saves, Shift+Enter is a newline, Esc closes and persists nothing.
/// [onSave] persists the body and reports whether it landed; the panel pops
/// `true` only after that, so the capture is on disk before the window moves.
/// A chip, or its Ctrl chord, pops a [QuickCaptureAction] instead; a non-empty
/// draft is saved first, and if that save fails the panel stays open.
/// A `false` or a throw keeps the panel open with the text intact and a line of
/// error. The route must be opened with `barrierDismissible: false`: only Esc
/// closes the panel, and never while a save is in flight.
class QuickCapturePanel extends StatefulWidget {
  const QuickCapturePanel({
    required this.onSave,
    this.cameraAvailable = false,
    super.key,
  });

  final Future<bool> Function(String body) onSave;

  /// Photo and video chips (and chords) exist only when a camera does.
  final bool cameraAvailable;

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

  /// Persists [body]; true only when it landed. A failure leaves the inline
  /// error showing, and an unmounted panel reports false without touching state.
  Future<bool> _save(String body) async {
    setState(() {
      _saving = true;
      _failed = false;
    });
    bool saved = false;
    try {
      saved = await widget.onSave(body);
    } catch (_) {
      // Surfaced as the inline error below; the caller owns logging.
    } finally {
      _saving = false;
    }
    if (!mounted) return false;
    if (!saved) setState(() => _failed = true);
    return saved;
  }

  Future<void> _submit() async {
    if (_saving) return;
    final QuickCaptureInput? input = QuickCaptureInput.parse(
      _text.text,
      _name.text,
    );
    if (input == null) return;
    if (!await _save(input.body) || !mounted) return;
    Navigator.pop(context, true);
  }

  /// The one way an action leaves the panel, for chips and chords alike.
  Future<void> _selectAction(QuickCaptureAction action) async {
    if (_saving) return;
    final QuickCaptureInput? input = QuickCaptureInput.parse(
      _text.text,
      _name.text,
    );
    if (input != null && !await _save(input.body)) return;
    if (!mounted) return;
    // `pop`, not `maybePop`: the PopScope built while the save was in flight is
    // stale (`_saving` is cleared without a rebuild) and would veto the close.
    Navigator.pop(context, action);
  }

  QuickCaptureAction? _chordAction(KeyEvent event) {
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    if (!keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return null;
    }
    final bool shift = keyboard.isShiftPressed;
    final LogicalKeyboardKey key = event.logicalKey;
    if (key == LogicalKeyboardKey.keyR && !shift) {
      return QuickCaptureAction.voice;
    }
    if (key == LogicalKeyboardKey.keyS) {
      return shift
          ? QuickCaptureAction.screenshotWithVoice
          : QuickCaptureAction.screenshot;
    }
    if (key == LogicalKeyboardKey.keyU && !shift) {
      return QuickCaptureAction.upload;
    }
    if (!widget.cameraAvailable) return null;
    if (key == LogicalKeyboardKey.keyP && !shift) {
      return QuickCaptureAction.photo;
    }
    if (key == LogicalKeyboardKey.keyV && shift) {
      return QuickCaptureAction.video;
    }
    return null;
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
    final QuickCaptureAction? action = _chordAction(event);
    if (action != null) {
      _selectAction(action);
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

  Widget _chip(QuickCaptureAction action, String label, String hint) {
    return ActionChip(
      key: Key('quick-capture-chip-${action.name}'),
      label: Text('$label · $hint', style: ConsoleText.micro),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onPressed: () => _selectAction(action),
    );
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
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    _chip(QuickCaptureAction.voice, 'Voice', 'Ctrl+R'),
                    _chip(
                      QuickCaptureAction.screenshot,
                      'Screenshot',
                      'Ctrl+S',
                    ),
                    _chip(
                      QuickCaptureAction.screenshotWithVoice,
                      'Screenshot + voice',
                      'Ctrl+Shift+S',
                    ),
                    _chip(QuickCaptureAction.upload, 'Upload', 'Ctrl+U'),
                    if (widget.cameraAvailable) ...<Widget>[
                      _chip(QuickCaptureAction.photo, 'Photo', 'Ctrl+P'),
                      _chip(QuickCaptureAction.video, 'Video', 'Ctrl+Shift+V'),
                    ],
                  ],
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
