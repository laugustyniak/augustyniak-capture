/// What a global hotkey can trigger.
///
/// Every value maps onto an entry point the capture FAB already calls, so a
/// shortcut never gets its own path through the capture pipeline — it only
/// pulls the same lever from outside the window.
enum ShortcutAction {
  /// Restore, raise and focus the Augustyniak Capture window.
  showWindow,

  /// Start recording, or stop the one in progress.
  toggleRecording,

  /// Open the note compose sheet.
  newTextNote,

  /// Open the file picker for an audio upload.
  uploadAudio,

  /// Open the file picker for an image upload.
  uploadImage,

  /// Open the file picker for a video upload.
  uploadVideo,

  /// Start a focus session, or pause the one running.
  ///
  /// The one action here that does not touch the capture pipeline — it pulls the
  /// same lever the Timer tab's primary button pulls, for the same reason every
  /// other value does: a shortcut must never become a second path into a
  /// feature's state machine.
  toggleTimer,

  /// Open the clipboard history sheet.
  toggleClipboardHistory,

  /// Open the compact quick-capture panel: a thought, a link, or a named link.
  quickCapture,

  /// Select a region or window of the screen and save it as an image capture.
  screenshotCapture,

  /// The same screenshot, then a spoken comment recorded into that capture.
  screenshotWithVoiceComment;

  /// Unknown names come from a `settings.json` written by a different build.
  /// Unlike `CaptureType.fromName` there is no sensible legacy value to fall
  /// back to — an action that no longer exists is dropped, and its binding with
  /// it.
  static ShortcutAction? fromName(String? name) =>
      ShortcutAction.values.asNameMap()[name];

  String get label => switch (this) {
    ShortcutAction.showWindow => 'Show window',
    ShortcutAction.toggleRecording => 'Start/stop recording',
    ShortcutAction.newTextNote => 'New note',
    ShortcutAction.uploadAudio => 'Upload audio file',
    ShortcutAction.uploadImage => 'Upload image',
    ShortcutAction.uploadVideo => 'Upload video',
    ShortcutAction.toggleTimer => 'Start/pause focus timer',
    ShortcutAction.toggleClipboardHistory => 'Show clipboard history',
    ShortcutAction.quickCapture => 'Quick capture',
    ShortcutAction.screenshotCapture => 'Screenshot',
    ShortcutAction.screenshotWithVoiceComment =>
      'Screenshot with voice comment',
  };

  /// Whether the action opens UI (a sheet or a file dialog) and therefore needs
  /// the window raised *before* it runs.
  ///
  /// [toggleRecording] and [toggleTimer] are excluded because neither may pay
  /// for the window *before* it acts — not because they never show it. A record
  /// hotkey that spends a window-manager round trip before opening the mic loses
  /// the first word, and a focus session started from inside the editor should
  /// not drag the app over the work it was started for. The coordinator raises
  /// the window *after* a successful start for both, so the user sees that it
  /// ran, and leaves it alone when they stop or pause — that half is deliberate
  /// too: the state is already recorded, and pulling the window forward would
  /// interrupt whatever they went back to.
  ///
  /// [toggleClipboardHistory] is excluded for a third reason: it does show a
  /// window, but not this one. The shell opens it as a compact always-on-top
  /// palette (`WindowPresenter.enterOverlay`) and, before doing so, writes down
  /// the window that had focus so the chosen entry can be pasted back into it.
  /// A generic `present()` here would raise the whole application first and
  /// destroy both — the palette would already be the full app, and the paste
  /// target would already be us.
  ///
  /// [quickCapture] is excluded on the same rule: the shell presents it as a
  /// compact overlay (`WindowPresenter.enterOverlay`), and a generic `present()`
  /// would raise the whole application first.
  ///
  /// The two screenshot actions are excluded because the window is the one
  /// thing that must not be on screen yet: raising it first would photograph
  /// the app instead of whatever the user pressed the key over.
  bool get needsWindow =>
      this != ShortcutAction.toggleRecording &&
      this != ShortcutAction.toggleTimer &&
      this != ShortcutAction.toggleClipboardHistory &&
      this != ShortcutAction.quickCapture &&
      this != ShortcutAction.screenshotCapture &&
      this != ShortcutAction.screenshotWithVoiceComment;
}
