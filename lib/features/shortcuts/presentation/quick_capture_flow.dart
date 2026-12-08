import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../domain/window_presenter.dart';
import 'quick_capture_panel.dart';

/// Wide and tall enough for the field, the optional Name row and the strip.
const Size quickCaptureOverlaySize = Size(560, 320);

/// How long to wait after the overlay is gone before a screenshot is taken, so
/// the compositor has dropped the panel's last frame.
const Duration _screenshotSettleDelay = Duration(milliseconds: 80);

/// Opens the quick-capture panel as an overlay and, when the user picked a
/// capture from its strip, starts it.
///
/// The order is fixed: enter the overlay, show the panel, exit the overlay,
/// and only then [dispatch]. A screenshot taken any earlier would contain the
/// panel. An error from [dispatch] is rethrown after the overlay is gone.
Future<void> showQuickCapture({
  required BuildContext context,
  required WindowPresenter windowPresenter,
  required Future<bool> Function(String body) onSave,
  required Future<void> Function(QuickCaptureAction action) dispatch,
  required bool screenshotAvailable,
  required bool cameraAvailable,
  required bool voiceAvailable,
}) async {
  await windowPresenter.enterOverlay(quickCaptureOverlaySize);
  Object? result;
  try {
    if (!context.mounted) return;
    result = await showDialog<Object?>(
      context: context,
      // Only Esc closes the panel (and never mid-save): a stray click on the
      // barrier must not discard what was typed.
      barrierDismissible: false,
      builder: (BuildContext context) => ConsolePaletteScope(
        builder: (BuildContext context) => QuickCapturePanel(
          onSave: onSave,
          screenshotAvailable: screenshotAvailable,
          cameraAvailable: cameraAvailable,
          voiceAvailable: voiceAvailable,
        ),
      ),
    );
  } finally {
    await windowPresenter.exitOverlay();
  }
  if (result is! QuickCaptureAction) return;
  if (result == QuickCaptureAction.screenshot ||
      result == QuickCaptureAction.screenshotVoice) {
    await Future<void>.delayed(_screenshotSettleDelay);
  }
  await dispatch(result);
}
