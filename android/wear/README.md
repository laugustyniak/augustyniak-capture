# Capture for Wear OS

This is a separate, standalone watch APK (`ai.augustyniak.capture.wear`). It
records with the watch microphone and keeps completed `.m4a` files in the
watch's app-private `files/recordings/` directory. The phone and a network are
not required. Server upload is a later slice; uninstalling this app currently
deletes its local recordings.

## Screens

The UI follows the *Capture Wear OS* design (claude.ai/design, project
"Capture"), built in Wear Compose Material 3 on pure black:

- **Home** — the tile's layout in the app: one large accent button records,
  below it the count on the watch and its state. The state reads `local`
  (amber) because nothing leaves the watch yet; the design's `sync` dot
  arrives with upload.
- **Recording (masked)** — while a take runs the screen shows nothing but a
  plain clock (HH:MM), so a glance at the wrist does not announce that a
  conversation is being captured. A deliberate **long-press** reveals the real
  elapsed time and a red Stop button; the reveal hides itself again after five
  seconds, and a stray tap on the clock does nothing, so the take is never
  stopped by accident. Haptic tick at start and stop. The recording continues
  in the background exactly as before — only the painting is masked.
- **Saved** — a check, the duration and "on this watch" for 2 s, then back
  home. No upload progress, for the same reason.
- **Queue** — tap the count on Home. A scaling list (rows narrow and dim at
  the edge, crown scrolls): dot, title, duration and day. A red dot marks a
  `.pending` file the recorder never finished; it is listed, never deleted.
- **Detail** — label, title, date and size, and playback.
- **Empty queue** — the count and the record button straight away.
- **Tile** — the Home layout; one tap starts, a second stops. It is masked the
  same way: it shows the idle "Capture" layout even while a take runs, so
  raising it never announces recording. The content description stays accurate
  for a screen reader.
- **Complications** — *Record* (small/monochromatic image, short text) toggles
  recording; *Capture queue* (short text) shows the count and opens the queue.
  Both open the activity rather than starting the microphone themselves,
  because Android does not allow a microphone service from the background.

Not built, because each needs the phone link or the server: the analysis
result notification, the Done / Enrich / To agent / Add more actions, and the
design's sync state. Long-press of the hardware button is a system setting,
not something the app can claim.

Wear Compose 1.7 needs compileSdk 37 and AGP 9.1; the project pins AGP 8.x, so
the module stays on the 1.6 line. Font licences ship in `assets/licenses/`.

## Masking and long recordings

The watch is meant to capture a long conversation (an hour-scale meeting)
discreetly. Two things make that work, and one hard limit bounds it.

- **Masking is app-deep only.** The decoy clock, the masked tile and the
  generic "Capture" notification title hide recording across every surface the
  app controls. They do **not** hide it at the OS level: a microphone
  foreground service must post an ongoing notification, and Wear OS shows a
  green microphone privacy dot that no app can suppress. That is deliberate —
  the ongoing notification and the green dot are the honest, user-checkable
  signal that a take is live. The goal here is "not obvious at a glance", not
  "undetectable".
- **A long take survives a sleeping screen.** `RecordingService` holds a
  `PARTIAL_WAKE_LOCK` for the duration of a take (released on stop and on
  destroy, with a three-hour safety ceiling) so an hour with the screen off is
  not throttled or killed. A `MediaRecorder` error part way through is salvaged
  by a clean stop+rename rather than left as an unplayable `.pending`.
- **Still a follow-up:** MPEG-4 writes its index at `stop()`, so a process the
  OS kills mid-take leaves a `.pending` that will not play. Recording into an
  ADTS stream (which stays playable when truncated) would remove that last
  failure mode; it changes the container, so it is a separate slice.

## Build

Build from the repository root after Flutter has generated `android/gradlew`
and `android/local.properties` (a normal `flutter build apk --debug` does both):

```bash
cd android
JAVA_HOME=/opt/android-studio/jbr ./gradlew :wear:testDebugUnitTest :wear:assembleDebug :wear:lintDebug
```

The APK is `build/wear/outputs/apk/debug/wear-debug.apk` relative to the
repository root. To install it on a connected watch, use that watch's serial
from `adb devices -l`:

```bash
adb -s WATCH_SERIAL install -r build/wear/outputs/apk/debug/wear-debug.apk
```

On the watch, grant microphone permission, record for several seconds, let the
screen sleep, reopen Capture, and tap the stop button. The count on Home should
increase. To try the tile on an emulator without the picker:

```bash
adb shell am broadcast -a com.google.android.wearable.app.DEBUG_SURFACE \
  --es operation add-tile --ecn component ai.augustyniak.capture.wear/.CaptureTileService
adb shell am broadcast -a com.google.android.wearable.app.DEBUG_SYSUI \
  --es operation show-tile --ei index 0
``` Device validation also needs a playback check: pull the resulting
`.m4a` from app-private storage with `run-as` on a debug build and play it.
