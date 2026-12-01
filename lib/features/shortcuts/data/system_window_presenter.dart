import 'dart:io';

import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../../clipboard/data/xdotool_auto_paste.dart' show ProcessRun;
import '../domain/window_presenter.dart';

/// The `window_manager` calls the presenter makes, behind a seam so the
/// pre-overlay state and its restore can be tested without a window.
abstract class WindowControls {
  Future<Rect> getBounds();
  Future<void> setBounds(Rect bounds);
  Future<void> setSize(Size size);
  Future<void> center();
  Future<void> setSkipTaskbar(bool value);
  Future<void> setAlwaysOnTop(bool value);
  Future<bool> isVisible();
  Future<bool> isMinimized();
  Future<void> restore();
  Future<void> show();
  Future<void> hide();
  Future<void> minimize();
  Future<void> focus();
}

class WindowManagerControls implements WindowControls {
  const WindowManagerControls();

  @override
  Future<Rect> getBounds() => windowManager.getBounds();
  @override
  Future<void> setBounds(Rect bounds) => windowManager.setBounds(bounds);
  @override
  Future<void> setSize(Size size) => windowManager.setSize(size);
  @override
  Future<void> center() => windowManager.center();
  @override
  Future<void> setSkipTaskbar(bool value) =>
      windowManager.setSkipTaskbar(value);
  @override
  Future<void> setAlwaysOnTop(bool value) =>
      windowManager.setAlwaysOnTop(value);
  @override
  Future<bool> isVisible() => windowManager.isVisible();
  @override
  Future<bool> isMinimized() => windowManager.isMinimized();
  @override
  Future<void> restore() => windowManager.restore();
  @override
  Future<void> show() => windowManager.show();
  @override
  Future<void> hide() => windowManager.hide();
  @override
  Future<void> minimize() => windowManager.minimize();
  @override
  Future<void> focus() => windowManager.focus();
}

/// Desktop implementation via `window_manager`.
///
/// The first three calls are all needed and in this order: `show()` on its own
/// leaves a minimised window minimised, and a shown window still sits behind
/// whatever the user was typing in until `focus()` pulls it forward.
class SystemWindowPresenter implements WindowPresenter {
  SystemWindowPresenter({
    ProcessRun? run,
    WindowControls controls = const WindowManagerControls(),
    MethodChannel nativeChannel = const MethodChannel(
      'ai.augustyniak.capture/window',
    ),
  }) : _run = run ?? Process.run,
       _window = controls,
       _nativeChannel = nativeChannel;

  final ProcessRun _run;
  final MethodChannel _nativeChannel;
  final WindowControls _window;

  /// What the window looked like before [enterOverlay], so [exitOverlay] can
  /// put it back: without this the app is left raised over whatever the user
  /// was doing, and in the next screenshot. Set and cleared together with
  /// [_restoreBounds].
  bool _wasHidden = false;
  bool _wasMinimized = false;

  /// The X window that had focus before the overlay, when it was not ours.
  String? _previousWindow;

  /// The bounds the window had before it became a palette, and the only record
  /// of them. Non-null exactly while an overlay is open, which is also what
  /// makes [enterOverlay] idempotent — a second press while the sheet is up
  /// must not save the palette's own bounds as the thing to restore.
  Rect? _restoreBounds;

  static const String _windowTitle = r'^Augustyniak Capture$';

  @override
  Future<void> present() async {
    if (Platform.isLinux) {
      try {
        final String? backend = await _nativeChannel.invokeMethod<String>(
          'presentWithActivation',
          WindowActivation.token,
        );
        // GTK consumes the compositor-issued activation token on native
        // Wayland. X11 still needs the pager-source `_NET_ACTIVE_WINDOW`
        // request below, including in an XWayland desktop session.
        if (backend == 'wayland') return;
      } on MissingPluginException {
        // A dev build with an older runner still gets the generic fallback.
      } on PlatformException {
        // The window plugin below remains the best available fallback.
      }
    }
    // Unconditional, not gated on `isMinimized()`: that check reads
    // `GDK_WINDOW_STATE_ICONIFIED` off the GDK window and was observed
    // returning false for a window the window manager had genuinely flagged
    // `_NET_WM_STATE_HIDDEN`, which skipped the restore and left the hotkey
    // doing nothing at all. `restore` is only deiconify + present, so calling
    // it on a window that is already up costs nothing and unmaximises nothing.
    await _window.restore();
    await _window.show();
    await _window.focus();
    await _forceToFront();
  }

  @override
  Future<void> enterOverlay(Size size) async {
    if (_restoreBounds != null) return;
    // Read before anything below raises the window.
    final bool visible = await _window.isVisible();
    final bool minimized = await _window.isMinimized();
    final String? previous = await _previousActiveWindow();
    _restoreBounds = await _window.getBounds();
    _wasHidden = !visible;
    _wasMinimized = visible && minimized;
    _previousWindow = previous;
    // Flags before geometry: a taskbar entry that appears for a fraction of a
    // second and then vanishes is more distracting than one that never shows.
    await _window.setSkipTaskbar(true);
    await _window.setAlwaysOnTop(true);
    await _window.setSize(size);
    // Centred rather than placed at the pointer. Reading the cursor position
    // needs `screen_retriever`, which is only a transitive dependency here, and
    // a palette that lands in the same place every time is easier to aim at
    // than one that chases the mouse.
    await _window.center();
    await present();
  }

  @override
  Future<void> exitOverlay() async {
    final Rect? previous = _restoreBounds;
    if (previous == null) return;
    // Geometry before flags, the mirror of `enterOverlay`: dropping
    // always-on-top first would let the full-size window be reordered behind
    // something while it is still the wrong size.
    await _window.setBounds(previous);
    await _window.setAlwaysOnTop(false);
    await _window.setSkipTaskbar(false);
    // Cleared **last, and only on success**. It is the sole record of the
    // window's real size, and clearing it up front meant a failing `setBounds`
    // threw with the record already gone: the window stayed a palette, and the
    // next `enterOverlay` saved *those* bounds as the thing to go back to,
    // trapping it at 880x560 and always-on-top for the rest of the session.
    // Left set, the failure is recoverable instead — the shell's `finally`
    // retries, and until one succeeds `enterOverlay` refuses to overwrite it.
    _restoreBounds = null;
    // Best effort from here on: the bounds are already back, and a failing
    // hide or `xdotool` must not turn a finished overlay into an exception.
    try {
      if (_wasHidden) {
        await _window.hide();
      } else if (_wasMinimized) {
        await _window.minimize();
      }
    } catch (_) {}
    final String? previousWindow = _previousWindow;
    _previousWindow = null;
    if (previousWindow == null) return;
    try {
      await _run('xdotool', <String>['windowactivate', previousWindow]);
    } catch (_) {
      // Missing binary or a window that has gone away.
    }
  }

  /// The id of the window that has focus, unless it is ours or nothing could be
  /// read (no `xdotool`, Wayland, a bare desktop). Null then means "leave focus
  /// alone" rather than an error.
  Future<String?> _previousActiveWindow() async {
    if (!Platform.isLinux) return null;
    try {
      final ProcessResult active = await _run('xdotool', <String>[
        'getactivewindow',
      ]);
      if (active.exitCode != 0) return null;
      final String id = (active.stdout as String).trim();
      if (!RegExp(r'^\d+$').hasMatch(id) || id == '0') return null;
      final ProcessResult ours = await _run('xdotool', <String>[
        'search',
        '--pid',
        '$pid',
        '--name',
        _windowTitle,
      ]);
      final List<String> ownIds = (ours.stdout as String)
          .split('\n')
          .map((String l) => l.trim())
          .toList();
      return ownIds.contains(id) ? null : id;
    } catch (_) {
      return null;
    }
  }

  /// GNOME under X11 refuses a raise that carries no user-interaction
  /// timestamp, and `window_manager`'s `focus`/`restore` both call
  /// `gtk_window_present` without one. The observed result is not an error but
  /// a no-op with a consolation prize: the window keeps `_NET_WM_STATE_HIDDEN`
  /// and picks up `_NET_WM_STATE_DEMANDS_ATTENTION`, so the taskbar entry
  /// blinks and the window the user asked for stays exactly where it was —
  /// which is the whole feature failing, since a global hotkey is *only* useful
  /// from another application.
  ///
  /// `xdotool` sends `_NET_ACTIVE_WINDOW` with the pager source indication,
  /// which mutter honours unconditionally, and that clears `_HIDDEN`. Shelling
  /// out to a system binary is the same seam `FfmpegVideoAudioExtractor` and
  /// `FfmpegAudioSplitter` already use, with the same degradation: no
  /// `xdotool` installed means the window merely blinks in the taskbar, and
  /// everything else — the capture itself — is unaffected.
  ///
  /// Matched on pid *and* title so a second Augustyniak Capture window, or an unrelated
  /// window that happens to share the name, cannot be yanked forward instead.
  /// The title is the `MaterialApp` title in `app/app.dart`; changing it there
  /// silently costs the raise (the shortcut still captures), so keep the two in
  /// step.
  Future<void> _forceToFront() async {
    if (!Platform.isLinux) return;
    try {
      await _run('xdotool', <String>[
        'search',
        '--pid',
        '$pid',
        '--name',
        _windowTitle,
        'windowactivate',
        '%@',
      ]);
    } catch (_) {
      // Missing binary or a refusing window manager. Nothing to recover: the
      // window_manager calls above have already done what they can.
    }
  }
}
