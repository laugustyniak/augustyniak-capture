# Capture for Wear OS

This is a separate, standalone watch APK. Its application id is
`ai.augustyniak.capture`, the same as the phone app, on purpose: the Wear Data
Layer pairs a watch app with a phone app by application id **and** signing
certificate. The Gradle `namespace` stays `ai.augustyniak.capture.wear`; it only
names `R` and the Kotlin package, and keeps the two modules' generated classes
apart. It records with the watch microphone and keeps completed `.m4a` files in
the watch's app-private `files/recordings/` directory. Recording needs neither
the phone nor a network. Uninstalling this app deletes the recordings still on
the watch.

## Sending to the phone

Each finished take is sent to the paired phone over a Data Layer channel
(`SendWorker`, WorkManager) and lands in the phone app's inbox, which the app
ingests when next opened (`docs/architecture/capture-pipeline.md`, "The watch as
a producer"). The phone acknowledges a take only after it has verified the file
on disk; the watch then writes `<uuid>.sent` beside it and deletes the take seven
days later. A take without an ack stays and is resent when the app opens, when
the phone comes into range and by a 15-minute sweep. Nothing is ever deleted
unsent. The queue shows `sent` or `not sent` per take.

**Same signing key.** `android/wear/build.gradle.kts` signs with
`android/key.properties`, the file the phone build uses, and refuses a release
without it unless `-PallowDebugSigning`. A watch build signed with another key
installs and never reaches the phone. Compare
`apksigner verify --print-certs` on both APKs.

**Version code.** `versionCode` is explicit (`2`) and independent of the phone's
Flutter-derived one, since the two APKs never share a device. Raise it by one per
watch release.

**Uninstall by hand once, before the first install of this id:** the earlier
standalone `ai.augustyniak.capture.wear` app (its takes are separate and are lost
with it, so back them up first), and any phone APK that was ever pushed to the
watch (`adb -s WATCH uninstall ai.augustyniak.capture`; `tool/deploy.sh`
never uninstalls). `tool/deploy.sh --android` now builds
`build/wear/outputs/apk/release/wear-release.apk` and installs it on watches
only, and never installs the phone APK on a watch.

## Screens

The UI follows the *Capture Wear OS* design (claude.ai/design, project
"Capture"), built in Wear Compose Material 3 on pure black:

- **Home** — the tile's layout in the app: one large accent button records,
  below it the count on the watch and what is still unsent (`3 not sent` with an
  amber dot, `all sent` with a green one).
- **Recording** — big timer, a waveform from the microphone level, a red ring
  on the edge that fills once a minute, stop under the thumb. Haptic tick at
  start and stop.
- **Saved** — a check, the duration and "on this watch" for 2 s, then back
  home. The send happens in the background; there is no progress screen.
- **Queue** — tap the count on Home. A scaling list (rows narrow and dim at
  the edge, crown scrolls): dot (green once sent), title, duration, day and `sent` / `not sent`. A red dot marks a
  `.pending` file the recorder never finished; it is listed, never deleted.
- **Detail** — label, title, date and size, and playback.
- **Empty queue** — the count and the record button straight away.
- **Tile** — the Home layout; one tap starts, a second stops.
- **Complications** — *Record* (small/monochromatic image, short text) toggles
  recording; *Capture queue* (short text) shows the count and opens the queue.
  Both open the activity rather than starting the microphone themselves,
  because Android does not allow a microphone service from the background.

Not built, because each needs the server: the analysis result notification and
the Done / Enrich / To agent / Add more actions. Long-press of the hardware button is a system setting,
not something the app can claim.

Wear Compose 1.7 needs compileSdk 37 and AGP 9.1; the project pins AGP 8.x, so
the module stays on the 1.6 line. Font licences ship in `assets/licenses/`.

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
  --es operation add-tile --ecn component ai.augustyniak.capture/ai.augustyniak.capture.wear.CaptureTileService
adb shell am broadcast -a com.google.android.wearable.app.DEBUG_SYSUI \
  --es operation show-tile --ei index 0
``` Device validation also needs a playback check: pull the resulting
`.m4a` from app-private storage with `run-as` on a debug build and play it.
