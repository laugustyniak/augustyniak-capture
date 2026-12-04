import 'package:flutter/foundation.dart';

import '../../logs/domain/log_event.dart';
import '../../recordings/domain/capture_type.dart';
import '../../recordings/domain/upload_grouping.dart';
import '../../recordings/presentation/recordings_controller.dart';
import '../../timer/presentation/focus_timer_controller.dart';
import '../domain/hotkey_binding.dart';
import '../domain/hotkey_registrar.dart';
import '../domain/shortcut_action.dart';
import '../domain/window_presenter.dart';
import 'quick_capture_panel.dart';

/// Turns a global hotkey press into exactly one capture action, and owns the
/// lifecycle of the OS registrations.
///
/// Deliberately thin on capture. It has no capture logic of its own: every
/// action calls the same `RecordingsController` entry point the FAB calls, so
/// the persist-before-process ordering stays defined in one place and a shortcut
/// can never become a second, divergent capture path.
class ShortcutsCoordinator {
  ShortcutsCoordinator({
    required RecordingsController recordings,
    required Future<void> Function() composeTextNote,
    UploadGroupingChooser? chooseUploadGrouping,
    Future<void> Function()? onToggleClipboardHistory,
    Future<dynamic> Function()? onQuickCapture,
    Future<CaptureType?> Function()? chooseUploadType,
    FocusTimerController? focusTimer,
    Future<void> Function()? revealQueue,
    Future<void> Function()? revealTimer,
    HotkeyRegistrar registrar = const NoopHotkeyRegistrar(),
    WindowPresenter windowPresenter = const NoopWindowPresenter(),
    LogSink logSink = const NoopLogSink(),
  }) : _recordings = recordings,
       _composeTextNote = composeTextNote,
       _chooseUploadGrouping = chooseUploadGrouping,
       _onToggleClipboardHistory = onToggleClipboardHistory,
       _onQuickCapture = onQuickCapture,
       _chooseUploadType = chooseUploadType,
       _focusTimer = focusTimer,
       _revealQueue = revealQueue,
       _revealTimer = revealTimer,
       _registrar = registrar,
       _windowPresenter = windowPresenter,
       _logSink = logSink;

  final RecordingsController _recordings;
  final Future<void> Function() _composeTextNote;

  /// Null in a host without a sheet to ask with; several picked files then
  /// import as separate captures.
  final UploadGroupingChooser? _chooseUploadGrouping;
  final Future<void> Function()? _onToggleClipboardHistory;

  /// Resolves to the [QuickCaptureAction] the panel returned, or anything else
  /// (null, a plain `void` future) when nothing was picked. Typed loosely so a
  /// host that has nothing to return can still pass a `Future<void>` closure.
  final Future<dynamic> Function()? _onQuickCapture;

  /// The + menu's audio/image/video choice, for the quick-capture Upload chip.
  /// Null result means cancelled.
  final Future<CaptureType?> Function()? _chooseUploadType;

  /// Null in a host with no timer — every pure-Dart shortcut test, and any
  /// build where the tab is absent. The action then does nothing rather than
  /// throwing, on the same rule as a missing `revealQueue`.
  final FocusTimerController? _focusTimer;

  /// Switches the shell to the Queue tab. Optional so the pure-Dart tests can
  /// build a coordinator without a navigation shell behind it.
  final Future<void> Function()? _revealQueue;

  /// Switches the shell to the Timer tab, so a session started from a hotkey is
  /// visible on the tab that owns it rather than behind whichever one was open.
  final Future<void> Function()? _revealTimer;
  final HotkeyRegistrar _registrar;
  final WindowPresenter _windowPresenter;
  final LogSink _logSink;

  Map<ShortcutAction, HotkeyBinding>? _applied;
  Set<ShortcutAction> _rejected = const <ShortcutAction>{};
  bool _composingNote = false;
  bool _showingClipboard = false;
  bool _showingQuickCapture = false;
  bool _suspended = false;
  bool _disposed = false;

  /// Every registrar call is chained onto this so two overlapping operations can
  /// never interleave. `SystemHotkeyRegistrar.apply` starts by unregistering
  /// everything, so a concurrent second apply could otherwise wipe the first
  /// one's registrations halfway through its loop and leave a mixed OS state.
  Future<void> _queue = Future<void>.value();

  /// Bindings the OS refused, surfaced in the Config tab so an unavailable
  /// combination is visible rather than mysteriously dead.
  Set<ShortcutAction> get rejected => _rejected;

  Future<T> _serial<T>(Future<T> Function() operation) {
    final Future<T> next = _queue.then((_) => operation());
    // Swallow here only: the caller still sees the original future's error.
    _queue = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  /// (Re)registers the whole set. Cheap to call on every settings notification:
  /// an unchanged map short-circuits, so unrelated changes (a provider swap, an
  /// audio parameter) never churn the OS hotkey table.
  Future<Set<ShortcutAction>> apply(
    Map<ShortcutAction, HotkeyBinding> bindings,
  ) => _serial(() => _apply(bindings));

  Future<Set<ShortcutAction>> _apply(
    Map<ShortcutAction, HotkeyBinding> bindings,
  ) async {
    if (_disposed) return _rejected;
    if (_applied != null && mapEquals(_applied, bindings)) return _rejected;
    _applied = Map<ShortcutAction, HotkeyBinding>.from(bindings);
    // While the capture sheet is open nothing may be registered; `resume` picks
    // the new map up.
    if (_suspended) return _rejected;
    await _register();
    return _rejected;
  }

  /// Releases every registration until [resume].
  ///
  /// Required while the key-capture sheet is open: a system-scope hotkey is
  /// consumed by the OS *before* the focused window sees the event, so trying to
  /// rebind the combination that is currently bound would fire its action
  /// instead of being captured.
  Future<void> suspend() => _serial(() async {
    if (_disposed || _suspended) return;
    _suspended = true;
    try {
      await _registrar.unregisterAll();
    } catch (exception) {
      _logSink.log(
        'Failed to release shortcuts: $exception',
        level: LogLevel.error,
      );
    }
  });

  Future<void> resume() => _serial(() async {
    if (_disposed || !_suspended) return;
    _suspended = false;
    await _register();
  });

  Future<void> _register() async {
    final Map<ShortcutAction, HotkeyBinding>? bindings = _applied;
    if (bindings == null) return;
    try {
      _rejected = await _registrar.apply(bindings, handle);
      for (final ShortcutAction action in _rejected) {
        _logSink.log(
          'Shortcut taken by another app: ${action.label}.',
          level: LogLevel.warn,
        );
      }
    } catch (exception) {
      // Clearing `_applied` matters: leaving it set would make every later
      // identical apply short-circuit, wedging the feature off permanently
      // after one transient platform failure.
      _applied = null;
      _rejected = const <ShortcutAction>{};
      _logSink.log(
        'Shortcut registration failed: $exception',
        level: LogLevel.error,
      );
    }
  }

  /// Public so a test can fire an action without going through the OS.
  ///
  /// Swallows every error on the same rule as logging: a shortcut is a
  /// convenience layer and must never surface an exception into the capture
  /// pipeline, which does its own error handling and marks items `failed`.
  Future<void> handle(ShortcutAction action) async {
    // Synchronous kill switch. `dispose` cannot await the OS before the shell
    // disposes the controller, so a press landing in that window must stop here
    // rather than reach a disposed controller.
    if (_disposed) return;

    // The two sheet actions need a re-entrancy guard: the controller's `_isBusy`
    // flag already serialises recording and uploads, but a sheet is pure UI and
    // a second press would stack a second one on top of the first.
    //
    // For the clipboard palette it costs more than a duplicate sheet. The
    // second press would re-run `rememberPasteTarget` while the palette itself
    // holds the focus, so the recorded paste target becomes *this* window and
    // the chosen entry is typed back into the palette the user is standing in.
    //
    // Claimed here, before the first `await` — checking it after raising the
    // window would leave a gap wide enough for a second press to slip through.
    final bool isNote = action == ShortcutAction.newTextNote;
    final bool isClipboard = action == ShortcutAction.toggleClipboardHistory;
    if (isNote) {
      if (_composingNote) return;
      _composingNote = true;
    }
    if (isClipboard) {
      if (_showingClipboard || _showingQuickCapture) return;
      _showingClipboard = true;
    }
    // The two overlays are one window wearing different geometry, so a second
    // one opened over the first would save and restore the wrong bounds. Each
    // press is therefore dropped while the other is open.
    final bool isQuickCapture = action == ShortcutAction.quickCapture;
    // True once the nested dispatch took the lock back, so `finally` leaves a
    // lock a later overlay may own alone.
    var released = false;
    if (isQuickCapture) {
      if (_showingQuickCapture || _showingClipboard) return;
      _showingQuickCapture = true;
    }

    // Logged before dispatch, not after: a cancelled file dialog and a capture
    // that failed inside the controller both return normally, so a trailing
    // "done" line would claim a success that never happened.
    _logSink.log('Global shortcut: ${action.label}.');

    try {
      if (action.needsWindow) {
        await _windowPresenter.present();
      }

      switch (action) {
        case ShortcutAction.showWindow:
          break; // Presenting the window *was* the action.
        case ShortcutAction.toggleRecording:
          if (_recordings.isRecording) {
            // Stopping stays silent on purpose: the capture is already persisted
            // and yanking the window forward would interrupt whatever the user
            // went back to.
            await _recordings.stopRecording();
          } else {
            // Capture first, surface second. Raising the window costs a
            // window-manager round trip, and a record hotkey that spends it
            // before opening the mic loses the first word.
            await _recordings.startRecording();
            // Unconditional, including the microphone-denied path: the Queue tab
            // is where both the running `SAVE mm:ss` timer and the error banner
            // are drawn, so it is the answer either way.
            await _windowPresenter.present();
            await _revealQueue?.call();
          }
        case ShortcutAction.newTextNote:
          await _composeTextNote();
        case ShortcutAction.uploadAudio:
          await _recordings.addUpload(
            CaptureType.audioUpload,
            chooseGrouping: _chooseUploadGrouping,
          );
        case ShortcutAction.uploadImage:
          await _recordings.addUpload(
            CaptureType.image,
            chooseGrouping: _chooseUploadGrouping,
          );
        case ShortcutAction.uploadVideo:
          await _recordings.addUpload(
            CaptureType.video,
            chooseGrouping: _chooseUploadGrouping,
          );
        case ShortcutAction.toggleTimer:
          final FocusTimerController? timer = _focusTimer;
          if (timer == null) break;
          timer.toggle();
          // Surfaced only when the press *started* something. A session that was
          // just paused needs no window: pausing is a decision already taken,
          // and raising the app over the work would undo the point of a global
          // hotkey. Exactly the asymmetry `toggleRecording` uses above.
          if (timer.isRunning) {
            await _windowPresenter.present();
            await _revealTimer?.call();
          }
        case ShortcutAction.toggleClipboardHistory:
          // No `present()` above this one — `needsWindow` is false for it. The
          // callback opens the compact overlay itself, after recording the
          // window it will paste back into; raising the app here would take
          // that focus before anything could write it down.
          await _onToggleClipboardHistory?.call();
        case ShortcutAction.quickCapture:
          // No `present()` either: the callback opens the compact overlay
          // itself. Unlike the clipboard palette nothing is pasted back, so
          // there is no paste target to record first.
          final dynamic picked = await _onQuickCapture?.call();
          if (picked is! QuickCaptureAction) break;
          // Released before the nested dispatch: the overlay is already gone,
          // and the chosen capture must not be dropped as a re-entrant press.
          _showingQuickCapture = false;
          released = true;
          await _runQuickCaptureAction(picked);
        case ShortcutAction.screenshotCapture:
          // No window either side: before, it would be in the picture; after,
          // the capture is already persisted and raising the app would pull
          // the user off the screen they were pointing at.
          await _recordings.captureScreenshot();
        case ShortcutAction.screenshotWithVoiceComment:
          final String? id = await _recordings.captureScreenshot(
            withVoiceComment: true,
          );
          // Surfaced once the comment is being recorded, on the rule
          // `toggleRecording` follows: the running SAVE control lives on the
          // Queue tab. A cancelled selection raises nothing.
          if (id != null && _recordings.isRecording) {
            await _windowPresenter.present();
            await _revealQueue?.call();
          }
      }
    } catch (exception) {
      _logSink.log(
        'Shortcut failed (${action.label}): $exception',
        level: LogLevel.error,
      );
    } finally {
      // Scoped to the action that took it, so an upload finishing mid-sheet
      // cannot release a lock it never took.
      if (isNote) _composingNote = false;
      if (isClipboard) _showingClipboard = false;
      if (isQuickCapture && !released) _showingQuickCapture = false;
    }
  }

  /// Lets the compositor drop the panel's frame before a screenshot is taken.
  static const Duration _overlaySettle = Duration(milliseconds: 80);

  Future<void> _runQuickCaptureAction(QuickCaptureAction action) async {
    switch (action) {
      case QuickCaptureAction.screenshot:
        await Future<void>.delayed(_overlaySettle);
        await handle(ShortcutAction.screenshotCapture);
      case QuickCaptureAction.screenshotWithVoice:
        await Future<void>.delayed(_overlaySettle);
        await handle(ShortcutAction.screenshotWithVoiceComment);
      case QuickCaptureAction.voice:
        // Start only: a running recording is never stopped from the panel.
        if (_recordings.isRecording) return;
        await _recordings.startRecording();
        await _windowPresenter.present();
        await _revealQueue?.call();
      case QuickCaptureAction.upload:
        final CaptureType? type = await _chooseUploadType?.call();
        if (type == null) return;
        await _recordings.addUpload(
          type,
          chooseGrouping: _chooseUploadGrouping,
        );
      case QuickCaptureAction.photo:
        await _recordings.capturePhoto();
      case QuickCaptureAction.video:
        await _recordings.captureVideo();
    }
  }

  Future<void> dispose() {
    // Set synchronously so `handle` starts refusing immediately, before the
    // unregister round-trip completes.
    _disposed = true;
    return _serial(() => _registrar.unregisterAll());
  }
}
