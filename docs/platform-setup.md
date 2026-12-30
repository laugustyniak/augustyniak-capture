# Platform build and CI

Every pin and failure mode below was found by building on a clean machine; none is discoverable from the code. Read this before the first build of a platform, before touching `android/`, `ios/`, `macos/`, the signing configuration or `.github/workflows/ci.yml`.

**The mobile toolchain has two pins that are not optional.** Both were found by
building on a clean machine; neither is discoverable from the code.

- **AGP must stay on 8.x** (`android/settings.gradle.kts`), even though
  `flutter create` generates 9.0.1. Under AGP 9 the plugin set deadlocks:
  `file_picker` 11 deliberately skips applying KGP (it expects AGP 9's
  `android.builtInKotlin`, which the Flutter template sets to `false`), while
  `audioplayers_android` 5.3.0 applies `kotlin-android` unconditionally, which
  AGP 9 rejects outright. No value of the flag satisfies both. The first half
  fails **silently**: Gradle reports `BUILD SUCCESSFUL` and emits an AAR whose
  `classes.jar` is 22 bytes, and the failure only surfaces later as
  `cannot find symbol: class FilePickerPlugin` from `GeneratedPluginRegistrant`.
  Revisit when `audioplayers_android` ships an AGP 9 build — it is the only
  blocker, and 5.3.0 is currently its newest release.
- **Gradle must run on JDK 21, not on Android Studio's bundled JBR.** Current
  Android Studio ships Java 25, and the older KGP versions the plugins pull in
  (`audioplayers` declares Kotlin 1.7.10) cannot parse a two-digit Java version —
  the build dies on `IllegalArgumentException: 25.0.2` inside the Kotlin
  compiler, with no mention of Java in the message. Install Temurin 21 and point
  Flutter at it once per machine:

```bash
brew install --cask temurin@21
flutter config --jdk-dir "/Library/Java/JavaVirtualMachines/temurin-21.jdk/Contents/Home"
```

**`ios/Runner/Info.plist` is hand-maintained and must stay complete.** It is not
regenerated, so a missing key is invisible until deploy time: without
`CFBundleIdentifier` the app still builds and `flutter build ios` reports
success, but the product has no bundle identity and `simctl install` refuses it
with _"Missing bundle ID"_. It also carries `NSMicrophoneUsageDescription` (the
mic is the whole app) and the `UIApplicationSceneManifest` that wires up
`SceneDelegate.swift` — drop the latter and Flutter warns about the UIScene
migration on every build.

**The iOS keyboard extension is not shipped.** The `CaptureKeyboard` target
stays in `ios/Runner.xcodeproj`, but the Runner neither depends on it nor embeds
it, pinned by `test/ios_keyboard_full_access_test.dart` (#343). Its one feature,
a strip of recent clipboard entries inserted with `textDocumentProxy.insertText`,
reads `clipboard_history.json` from the `group.ai.augustyniak.capture`
container. The host stopped writing that file when the history moved to SQLite
in Application Support (`SqliteClipboardRepository`; `LocalJsonClipboardRepository`
is the only writer and nothing wires it). A keyboard that is installed and
shows nothing is worse than none. `RequestsOpenAccess` in
`ios/CaptureKeyboard/Info.plist` is `false` (#312), pinned by the same test.
Full Access is what lets a keyboard reach the network and the App Group, and it
is the permission iOS warns about as "could transmit anything you type".

To bring the keyboard back, the host must first publish its newest text clips
into the group on every clipboard write. Then restore the embed phase and the
target dependency (revert the #343 change to `project.pbxproj`), flip
`RequestsOpenAccess` to `true`, name the reason here and update the test. The
keyboard must still never touch `URLSession` or `UIPasteboard`, which the same
test guards.

**Recording in the background is a platform declaration on both phones, and
neither failure says anything.** This is not an optimisation: without them a
locked screen ends a capture mid-sentence, with no exception, no status change
and an elapsed timer still counting against a file that stopped growing. It
shipped that way, and no test in this repo can see it — both halves live
entirely outside Dart.

- **Android**: microphone access has been _while-in-use_ since 9, so the system
  takes the input away the moment the activity stops being visible. The manifest
  therefore declares `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_MICROPHONE`,
  `POST_NOTIFICATIONS`, and `CaptureForegroundService` with
  `foregroundServiceType="microphone"`. **Android 14 checks the type in the
  manifest _and_ the one passed to `startForeground()`** — both are required.
  The notification is the price of the exemption, not decoration: the system
  will not grant one without it. Denying `POST_NOTIFICATIONS` suppresses the
  notification but not the service, so the capture still survives.
- **iOS**: `UIBackgroundModes: audio` in `Info.plist`, and that is the whole of
  it — `record_ios` already sets a `.playAndRecord` session and activates it, so
  the only thing missing was permission to keep running off-screen.
- **Android camera**: `CAMERA` (beside `RECORD_AUDIO`, which video sound
  needs) is declared in `AndroidManifest.xml`; the `camera` plugin asks at
  first use, and a refusal shows the Queue's "Camera permission denied."
  banner. The plugin's Android implementation is `camera_android_camerax`
  (CameraX), so it needs the same AGP 8.x / JDK 21 pins as the rest. The
  official plugin has **no Linux, macOS or Windows implementation**: the
  dependency still resolves and `flutter build linux` still links, because
  every camera call sits behind `CameraCapture` and only Android constructs
  `AndroidCameraCapture`. Linux uses `LinuxCameraCapture` (system `ffmpeg`
  plus a v4l2 device, no plugin). iOS is not wired (it would need
  `NSCameraUsageDescription` in `Info.plist`).
- Verify Android by grepping the **merged** manifest after a build
  (`build/app/intermediates/merged_manifests/.../AndroidManifest.xml`) rather
  than the source one; a service the merge dropped looks identical from here.
  Neither platform can be verified without a device: record, lock the screen,
  wait, unlock. `recoverOrphans()` softens a killed capture by re-adopting the
  partial `.m4a`, but an AAC file whose container was never finalised is not
  reliably playable — what comes back is a row, not the words.

**Nothing the app stores is eligible for an OS backup, and the keyring entries stay on the device.** Both are decisions against the platform default, taken in #300 and pinned by `test/mobile_at_rest_test.dart`, because none of the suite can otherwise see them.

- **Android:** `AndroidManifest.xml` sets `android:allowBackup="false"`, and the two rule files it names — `res/xml/backup_rules.xml` (`fullBackupContent`, pre-API-31) and `res/xml/data_extraction_rules.xml` (`dataExtractionRules`, API 31+, cloud backup _and_ device-to-device transfer) — exclude every domain, so a later flip of the flag still ships nothing by default. The default (`true`) would put the SQLite database (sealed provider tokens, and plaintext ones whenever the keyring is down), the recordings and the clipboard history into Google auto-backup, and into `adb backup` on older API levels. The app's own backup feature (`docs/architecture/backup.md`) is the documented answer to a reinstall; the OS copy added exposure without adding recovery. Verify on the **merged** manifest after a build, as with the services above.
- **Secure storage** (`lib/core/security/app_secure_storage.dart`, one configuration for the token master key, the Supabase session and the dashboard credential): Android uses `encryptedSharedPreferences: true`, so the entries sit under a Keystore key that cannot leave the device rather than under the plugin's own cipher in plain `SharedPreferences`; iOS uses `KeychainAccessibility.first_unlock_this_device` (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) rather than the default `WhenUnlocked`, which is eligible for migration to another device inside an encrypted backup. A master key that moves with the database it opens protects nothing. macOS keeps `useDataProtectionKeyChain: false` for the signing reasons below.
- **Upgrade path, checked against `flutter_secure_storage` 9.2.4's native code rather than assumed:** on Android the plugin decrypts every existing entry with the previously saved cipher and rewrites it into `EncryptedSharedPreferences` on first open (`checkAndMigrateToEncrypted`); below API 23, and whenever `EncryptedSharedPreferences` fails to initialise, it falls back **silently** to the old store (logged, never thrown), so a device that cannot take the upgrade keeps working at the old protection level rather than losing its key. On iOS reads do not filter on accessibility, so an item written under `WhenUnlocked` is still found; only a *write* recreates it under the new attribute. The Supabase session rewrites on every refresh and moves across; **the token master key is written once, so on an upgraded iOS install it stays `WhenUnlocked` and backup-migratable until it is rewritten** — a one-time rewrite inside `MigratingMasterKeyStore` is the follow-up, not part of #300, because that class's rules about retiring a copy only after reading the same key back apply to it. If a read ever comes back empty where sealed data exists, `AesGcmTokenCipher`'s `expectExistingKey` guard refuses to mint a replacement key and the Models tab says so in red — loud, but the right failure. **Still to do once a device is available:** upgrade an install carrying provider tokens from a build before #300 and confirm the tokens remain readable.

**Android release signing is opt-in and lives out of the tree.** `android/app/build.gradle.kts` reads `android/key.properties` (untracked; template in `android/key.properties.example`) and, **only if that file exists**, signs release builds with the named keystore. Absent it, the project still configures (a debug build, CI and a Gradle sync need no keystore), but the release packaging task, `validateSigningRelease`, **refuses to run** with _"Release build without android/key.properties would be signed with the debug key…"_. The debug-key fallback is opt-in per invocation: `-PallowDebugSigning` for Gradle, or `ORG_GRADLE_PROJECT_allowDebugSigning=true` in the environment for `flutter build`, which cannot pass `-P`. `tool/deploy.sh --android` passes the opt-in itself when the file is absent, because the phone's installs are keyed to the debug signature. The trap that remains is the opted-in build: **its artifact is debug-signed, and nothing in the build output says so.** Check before uploading anything:

```bash
apksigner verify --print-certs build/app/outputs/flutter-apk/app-release.apk
# `CN=Android Debug` means the fallback ran — key.properties was missing.
```

A `key.properties` that exists but is incomplete, or that points at a keystore that is not there, fails the build with a written explanation rather than a null-pointer from inside AGP. The keystore is the one artifact in this project that cannot be regenerated: once a build is on Play under `ai.augustyniak.capture`, losing the key means no future build can ever update it.

**The macOS App Sandbox is off, and that is the platform's load-bearing decision.** Both `macos/Runner/Release.entitlements` and `DebugProfile.entitlements` set `com.apple.security.app-sandbox` to `false` — they must stay in agreement, or a debug run cannot reproduce an installed-app bug. The reason is that a sandboxed process hands its sandbox to every child it spawns, which breaks both of this app's desktop shell-outs at once: `ffmpeg` could not read the recordings directory, and `open` could not reach LaunchServices. They break _the same clean way a missing binary does_ — the item lands `failed` with its source intact — so the sandbox is invisible as a cause. Turning it back on is a Mac App Store prerequisite, not a security fix: it needs `device.audio-input`, `network.client` and `files.user-selected.read-only` **and** in-process replacements (Vision, AVFoundation, NSWorkspace) before those three features work again. `NSMicrophoneUsageDescription` is in `macos/Runner/Info.plist` and is not optional — without it macOS kills the process at `recorder.hasPermission()`, i.e. on the first recording rather than at launch.

**One entitlement is required anyway, sandbox or no sandbox**: `com.apple.security.files.user-selected.read-only`, in **both** entitlements files. `file_picker` 11 does not rely on the sandbox to enforce it — `FilePickerPlugin.checkEntitlement` calls `SecTaskCopyValueForEntitlement` on its own task and refuses up front, so without the key **every** picker call answers `PlatformException(ENTITLEMENT_NOT_FOUND)`: `pickFiles`, i.e. all three upload capture types, and `getDirectoryPath`, i.e. the project editor's repository-path browse button. It cost the upload path on macOS silently, because nothing in the Dart layer or the test suite can see a check that lives in the signature. Verify it on the built bundle rather than in the file — `codesign -d --entitlements - "build/macos/Build/Products/Debug/Augustyniak Capture.app"` is the same question the plugin asks.

**Screenshot capture needs Screen Recording consent, not an entitlement.** `SystemScreenshotTaker` runs `/usr/sbin/screencapture -i -x` as a child process. With the sandbox off there is no sandbox to inherit, so nothing in the entitlements files is involved — but TCC attributes the capture to the *responsible* process, which is this app, so the consent macOS asks for is **Screen Recording** under the app's name (System Settings → Privacy & Security → Screen & System Audio Recording), not under `screencapture`. Expect the first screenshot to raise that prompt. Until it is granted, the selection still works but the image macOS hands back shows only the wallpaper, the menu bar and this app's own windows — every other window is blanked — so the capture succeeds with a useless picture rather than failing; OCR then reads nothing and the item lands `completed` with little or no text. There is no `Info.plist` usage string for Screen Recording to add. Like the microphone grant, it is keyed to the code signature, so the signing note below applies: an ad-hoc build loses it on every rebuild. **Not yet verified on a signed Release build** — the paragraph is the platform's documented behaviour, not an observation; confirm the prompt and the blanked-window result on the first signed build and correct this if either differs.

**Signing is opt-in per machine, and defaults to ad-hoc.** `CODE_SIGN_IDENTITY` reads `$(LOCAL_SIGN_IDENTITY)`, which `Debug.xcconfig` and `Release.xcconfig` set to `-` and then override from an **untracked** `macos/Runner/Configs/LocalSigning.xcconfig` via `#include?` — the `?` is what keeps a clone without the file building exactly as before. Same shape and same reasoning as `android/key.properties`. `CODE_SIGN_STYLE` must stay `Manual`: with `Automatic` and a non-empty identity Xcode refuses the build outright with _"requires a development team"_, and a self-signed certificate has no team. `test/macos_signing_test.dart` pins all of it, because `flutter create --platforms=macos .` rewrites these files back to the template.

**The Release build has the hardened runtime on** (`ENABLE_HARDENED_RUNTIME = YES` on the Runner target's Release configuration, pinned by `test/macos_signing_test.dart`). It keeps other processes from injecting libraries into the app or attaching a debugger without an entitlement, and would enforce library validation. **Library validation is switched off again** by `com.apple.security.cs.disable-library-validation` in `Release.entitlements` (pinned by the same test): with an ad-hoc or self-signed identity there is no Team ID, so dyld refuses every embedded framework (`HotKey.framework`, `FlutterMacOS.framework`, plugins) with _"code signature … not valid for use in process: mapping process and mapped file (non-platform) have different Team IDs"_ and the installed app dies at launch — `open` shows nothing, only running the binary directly prints the dyld line. `flutter run` never saw it because Debug has no runtime. Everything in `Contents/Frameworks` is signed by the same build, so nothing foreign loads; if the whisper shim is ever copied there (`whisper_ffi_engine.dart` looks for it) it must still be signed in the same build with a code-sign-on-copy phase. The Debug build stays without the runtime so `flutter run` keeps attaching the debugger. Verify on the built bundle: `codesign -d -vv "/Applications/Augustyniak Capture.app" 2>&1 | grep flags` shows `runtime`.

**Being untracked is exactly why a new worktree signs ad-hoc, and this repo is normally worked from worktrees.** `git worktree add` materialises what is *in the repository*, so `LocalSigning.xcconfig` — deliberately not in it — does not come along, `LOCAL_SIGN_IDENTITY` falls back to `-`, and that worktree's builds are hash-bound strangers again. This is not hypothetical: it is the fourteenth-build story below, reproduced from scratch in a worktree whose only purpose was two unrelated one-line fixes. The launch prompted for the login keychain password, which is precisely the state that once emptied every provider token. Copy the file into each new worktree before the first build, and check the requirement rather than the config, because only the built bundle can answer:

```bash
cp macos/Runner/Configs/LocalSigning.xcconfig <worktree>/macos/Runner/Configs/
codesign -d -r- "build/macos/Build/Products/Release/Augustyniak Capture.app"
# `cdhash H"…"` means the copy was missed; the certificate-leaf form is the one the keychain grant covers.
```

**Why bother, given there is no Apple account:** an ad-hoc signature has no identity beyond the hash of the binary, so the designated requirement _is_ `cdhash H"…"` and **every rebuild is a different application to macOS**. The login keychain's ACL names the hashes it trusts and TCC keys the microphone grant the same way, so each build re-prompts and an unapproved one is refused — which is how the token master key became unreadable and every request went out with no `Authorization` header (see `docs/architecture/settings-security.md`). Any certificate, self-signed included, moves the requirement to `identifier "ai.augustyniak.capture" and certificate leaf = H"…"`, which survives rebuilds and is shared by every worktree building the same bundle id. Verified rather than assumed: two builds of this bundle, different `cdhash`, identical `codesign -d -r-`. A self-signed root costs nothing — Keychain Access → Certificate Assistant → Create a Certificate, _Self Signed Root_ + _Code Signing_ — but it is **not** a Team ID, so it does not unlock the data protection keychain and does not make the app distributable.

Two consequences remain: macOS keys microphone consent to the code signature, so **switching** the signing identity re-prompts for the mic once (an ad-hoc build re-prompted on every rebuild); and a Release build still carries `get-task-allow`, so it is debuggable. `PRODUCT_BUNDLE_IDENTIFIER` is pinned to `ai.augustyniak.capture` in `macos/Runner/Configs/AppInfo.xcconfig` — `flutter create` derives something like `ai.augustyniak.augustyniakCapture` from the org, which is a _different_ app to every store and update mechanism. Without the sandbox, `getApplicationDocumentsDirectory()` resolves to `~/Documents`, so captures live in `~/Documents/recordings/` rather than in a container. Install a standalone copy with:

```bash
flutter build macos --release
cp -R "build/macos/Build/Products/Release/Augustyniak Capture.app" /Applications/
```

**`tool/deploy.sh` is that pair of commands and the Linux equivalent behind one
entry point**, so the same line deploys from whichever machine the work is being
done on: `uname -s` picks the target, macOS gets the `/Applications` copy above
(plus `LocalSigning.xcconfig` restored from `~/.config/augustyniak-capture/`
first, which is the worktree trap two paragraphs up) and Linux gets the bundle in
`~/.local/opt/augustyniak-capture`, a symlink in `~/.local/bin`, seven `hicolor`
icon sizes and a `.desktop` entry.

```bash
tool/deploy.sh          # build and install for this host
tool/deploy.sh --run    # …and launch it when the install lands
tool/deploy.sh --android  # release APK onto every adb device, `install -r`
```

On GNOME Wayland, install the cold-start URL bindings once, then launch the app
and grant its single recording shortcut in the desktop portal prompt:

```bash
tool/gnome-shortcuts.sh
tool/deploy.sh --run
```

The installer is additive and preserves existing Capture accelerators. During
the running session only the recording entry is temporarily removed after the
portal has returned a non-empty granted trigger. Capture then recreates the
portal session on a short bounded backoff so GNOME has released the old grab;
denial, conflict or an inactive final binding restores the URL entry. Normal
shutdown restores it synchronously, and a pipe watchdog does the same if the app
process crashes, so the same key can cold-start Capture again.

**`tool/deploy-all.sh` (and the `/deploy` project command that runs it) does
every target in turn**: this host, every attached Android device, and, from
Linux, the Mac over ssh (`DEPLOY_MAC_HOST`, default `macbook-pro`;
`DEPLOY_MAC_REPO` for its clone, default `~/github/apps/augustyniak-capture`). Each target ends as OK, SKIP or FAIL, so an
asleep Mac or an absent phone does not stop the others. The Mac builds the
commit, not the working tree: `HEAD` has to be on `origin`, and it is checked
out in `.worktrees/deploy` on the Mac so that clone's own checkout never moves.
A signing config there means the login keychain must be unlocked — an ssh
session finds it locked, and `tool/deploy.sh` refuses before building:
`security unlock-keychain ~/Library/Keychains/login.keychain-db` on the Mac.
**The Android step never uninstalls.** A phone holding a build signed with a
different key answers `INSTALL_FAILED_UPDATE_INCOMPATIBLE`, and the only way
past that is an uninstall, which deletes the container and the recordings in it.
So the device is reported and skipped, and replacing it takes a backup plus a
manual uninstall. A device that cannot even answer `getprop` — typically a
stale second transport for the same phone, wireless plus USB — is named and
skipped too, and is not a failure: before #243 it ended the script silently
under `set -e`, after the real install had already succeeded, and the summary
read FAIL with an uninstall hint. `deploy.sh --android` exits 0 when something
installed, 3 when no device answered, and 1 only when an install was refused.

**Nothing in it is a literal.** The Linux launcher names the application
identifier in six places, none of them compiled, so a stale copy costs the dock
icon or the single-instance handle and reports nothing — the identifiers are read
back out of `linux/CMakeLists.txt` and `AppInfo.xcconfig`, and
`test/rebrand_test.dart` refuses a copy of them appearing in the script.
`StartupWMClass` is the **identifier**, not the binary name, because the GTK
runner calls `g_set_prgname(APPLICATION_ID)`.

**It passes no credentials on the command line**: a secret in argv is a secret
in the shell history of every machine deployed from. A defines file is passed with
`--dart-define-from-file` instead, looked for at
`~/.config/augustyniak-capture/deploy.defines.json` first (outside the repository,
where `git add -A` cannot reach it) and then at `tool/deploy.defines.json`, which
is gitignored and warned about. With neither the build comes up without Supabase, and
signing in needs the two public Supabase values from that file; everything else
the Config tab stores lives in the app's documents directory, outside the install,
so it survives every redeploy. The defines file is
for a machine being set up from nothing.

`SystemHotkeyRegistrar` is now genuinely reachable on macOS (it was dead code while there was no `macos/` target), but its `rejected` set still relies on `hotKeyManager.register` throwing on refusal, which the plugin does not document — check the Config tab rather than trusting an empty rejection list.

**Regenerating one platform rewrites `.metadata`.** `flutter create --platforms=macos .` left _only_ `root` and `macos` under `migration.platforms`, silently dropping android/ios/linux/windows. Restore the other entries by hand; `flutter migrate` reads that list.

**Linux: install every build package in one go.** Each missing one surfaces as
a different CMake error, so a host with only part of the list takes several
rounds to configure (#395):

```bash
sudo apt-get install -y clang cmake ninja-build pkg-config libgtk-3-dev \
  libkeybinder-3.0-dev libsecret-1-dev \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
  libpulse-dev libayatana-appindicator3-dev
rm -rf build/linux   # after any package or toolchain change: a stale CMake cache keeps old include paths
```

`libgstreamer*` and `libpulse-dev` are for audio playback and recording,
`libayatana-appindicator3-dev` for the tray. The two that fail most confusingly
are explained below. The whisper.cpp `FetchContent` clone in
`native/CMakeLists.txt` can fail once on a flaky network; rerunning the build
fixes it.

The TinyASR engine is built from source with **cargo 1.85 or newer**
([rustup.rs](https://rustup.rs); a distribution's package is often older).
Without it the build still succeeds, CMake warns, and the app ships without
that engine.

**Linux on Wayland needs `wl-clipboard` at runtime** (`sudo apt-get install
wl-clipboard`). The finished transcript and the REWRITE result are copied when
the job ends, usually while another window has focus, and Mutter drops a GTK
clipboard write from an unfocused client without an error. On a Wayland
session `SystemClipboardSink` therefore pipes the text to `wl-copy` (#437).
Without the binary it falls back to GTK, which works only while the app window
is focused. X11 sessions are unaffected.

**Linux builds need `keybinder-3.0` installed first.** `hotkey_manager` (global
shortcuts) links against it, and without it `flutter build linux` aborts at
_"Unable to generate build files"_ — this is a **build-time** failure, not a
runtime degradation, so nothing runs at all:

```bash
sudo apt-get install keybinder-3.0   # resolves to libkeybinder-3.0-dev
```

**Linux builds also need `libsecret-1-dev`** — `flutter_secure_storage` links
against libsecret for the token-encryption master key. Without it
`flutter build linux` fails at build time. At runtime a keyring daemon
(gnome-keyring) must be running and unlocked. Otherwise existing legacy
plaintext tokens remain usable, but new credentials are refused with a visible
Models/Config warning:

```bash
sudo apt-get install libsecret-1-dev
```

**CI runs on GitHub Actions** (`.github/workflows/ci.yml`), on every push to
`main` and on every pull request. Alongside the build jobs, a *Blocked paths +
secret scan* (`guard`) job fails the run on a blocked path in the tree or the
commit range (the `pre-commit` hook's rule, `tool/blocked-paths.sh`), or on a
gitleaks hit in the pushed commits. Three more jobs: *Analyze + test* on Ubuntu
(`flutter analyze`, `flutter test`, then a debug APK) and *Build macOS + iOS*
plus a Windows build on their own runners. It was parked for a long time
because Actions minutes were metered, which is true of a private repository —
this one is public (`gh repo view` reports `PUBLIC`; the note about captured
content leaking into commits, in `CLAUDE.md`, depends on that), and standard-runner
minutes are free for public repositories, so cost is not a reason to turn it
off again.

**A green Actions badge is not a green build.** The Apple job spent a day
failing on `pod install` alone — `mobile_scanner` needs iOS 15.5 and the
project declared 13.0 — while analyze, test, Windows and macOS all passed, so
the run summary had to be opened to see it. Checks that a runner can make in
six minutes and a Dart test can make in one second belong in the Dart test:
`ios_deployment_target_test.dart` and `macos_signing_test.dart` both exist for
that reason.

**The iOS job builds for a device rather than the simulator.** It is the artefact that ships, so it is the one worth gating — but the reason it started that way is worth keeping: `mobile_scanner` 6.x pulled in GoogleMLKit, which **ships no arm64 slice for the simulator**, and `macos-latest` is Apple Silicon with an iOS 26+ simulator where arm64 is required. The plugin was dropped from the link and the build died on `Module 'mobile_scanner' not found`, a message naming neither MLKit nor the architecture. Locally the same state was only a warning and the simulator build succeeded, which is why it read as a runner quirk for a day. `mobile_scanner` 7.x replaced MLKit with native APIs — fourteen CocoaPods dependencies became two, the iOS floor dropped from 15.5 back to the template's 13.0, and the simulator builds cleanly — so this is now a preference rather than a constraint.

Global shortcuts on **Linux** additionally need `sudo apt-get install keybinder-3.0` (`hotkey_manager`'s system dependency). Without it the registrar fails at runtime and the shortcuts degrade to unavailable — everything else still works.

## Android Auto

The car app (`android/app/src/main/kotlin/ai/augustyniak/capture/car/`, plan in `docs/plans/2026-10-14-in-car-audio-capture.md`) is a Car App Library screen with REC and STOP. It needs `androidx.car.app:app` and `androidx.car.app:app-projected`, a service in the manifest with the `androidx.car.app.category.IOT` category, `androidx.car.app.minCarApiLevel` 5 and `res/xml/automotive_app_desc.xml` with `<uses name="template" />`. `test/android_car_manifest_test.dart` pins those, because a missing one still builds and the app simply never appears on the car display. The merged `minSdk` stays at the Flutter default; the library itself needs 21.

**Release build.** `flutter build appbundle` produces `build/app/outputs/bundle/release/app-release.aab`, signed with the `release` signing config when `android/key.properties` exists; without it the build stops unless `allowDebugSigning` is passed, and then it is signed with the debug key (see the signing paragraph above). Play rejects a debug-signed upload, and an upload key that is not the one on file cannot be fixed afterwards, so verify the signer before uploading.

**Distribution is Google Play only.** The Android Auto "Unknown sources" developer setting does not apply to apps built with the Car App Library. A build installed with adb or `/deploy` is not from a trusted source, and Android Auto hides the app until it is reinstalled from Play. The trap to remember: the app works on the phone and simply does not show up in the car.

1. Create the app in the Play Console under `ai.augustyniak.capture` and open an Internal testing track. Add the tester accounts and install from the opt-in link. An Internal test track skips Play review; Internal App Sharing also works for a single build.
2. Enrol in Play App Signing and upload the **existing release key** rather than letting Play generate one. Play-signed builds and `/deploy` builds then carry the same signature, so one can update the other in place. With two different signatures every switch needs an uninstall, and an uninstall deletes the recordings in the app container. Take a backup first (`docs/architecture/backup.md`) whenever a reinstall is unavoidable.
3. Each upload needs a higher `versionCode` than the last; it comes from `pubspec.yaml` (`version: x.y.z+N`).
4. Whether the IOT category is accepted on the internal track is unconfirmed until the first upload.

**Desktop Head Unit (development only).** The DHU, installed from the SDK Manager under Android Auto Desktop Head Unit Emulator, lets a debug build be tried without a car: enable developer mode in Android Auto on the phone, start its head unit server, run `adb forward tcp:5277 tcp:5277`, then start `desktop-head-unit`. A debug build accepts any host (`CaptureCarAppService.createHostValidator`), so the "from Play" rule does not apply to it. It is not a substitute for the Play install: a release build only runs on a real head unit or the DHU once it comes from Play.

## Supabase OAuth callback

Native Google login returns to
`ai.augustyniak.capture://login-callback/`. The exact URI is declared in the
sparse `supabase/config.toml` and deployed with `supabase config push`; run
`supabase config diff` first so unrelated hosted settings remain untouched.
Google's client ID and secret are injected into that command through
`SUPABASE_AUTH_EXTERNAL_GOOGLE_CLIENT_ID` and
`SUPABASE_AUTH_EXTERNAL_GOOGLE_CREDENTIAL`; neither value belongs in the tracked
configuration or Flutter's `.env.local` defines file.
Android registers the scheme in its manifest; iOS and
macOS use `CFBundleURLTypes`; Windows registers the current executable under the
user's URL-protocol registry on launch. The Linux runner accepts URL arguments,
and `tool/deploy.sh` publishes the corresponding `x-scheme-handler` in the
desktop file. A raw `flutter run` Linux build is not an installed URL handler;
use `tool/deploy.sh --defines .env.local --run` for an end-to-end callback test.

Raising the window from a hotkey on **GNOME/X11** additionally wants `xdotool`
(`sudo apt-get install xdotool`). It is optional: without it a hotkey still
captures, but the window only blinks in the taskbar instead of coming forward —
see `SystemWindowPresenter`.

## Release & distribution

`flutter run` covers development on every target. This is what it takes to
produce something you can hand to a person or a store. Each target must be built
**on** its own OS — Flutter has no cross-compilation; macOS is the only host
that can build all five.

| Target | Release command | Artifact | Prerequisites |
| --- | --- | --- | --- |
| macOS | `flutter build macos --release` | `.app` bundle | Xcode + CLI tools |
| Linux | `flutter build linux --release` | bundle directory | the Linux package list above |
| Windows | `flutter build windows --release` | `Runner.exe` + DLLs | Visual Studio 2022 (Desktop C++ workload) |
| Android | `flutter build appbundle --release` | `.aab` for Play | JDK **21**, Android SDK, keystore |
| iOS | `flutter build ipa --release` | `.ipa` | Xcode, CocoaPods, Apple Developer account |

**macOS — notarize for other people's Macs.** Local builds are ad-hoc signed
(see above). To ship without a Gatekeeper warning you need a Developer ID
certificate and notarization:

```bash
# 1 · sign with a real identity
codesign --force --deep --options runtime --timestamp \
  --sign "Developer ID Application: Your Name (TEAMID)" \
  "build/macos/Build/Products/Release/Augustyniak Capture.app"

# 2 · ship it in a container Apple will accept
ditto -c -k --keepParent \
  "build/macos/Build/Products/Release/Augustyniak Capture.app" AugustyniakCapture.zip

# 3 · notarize and staple
xcrun notarytool submit AugustyniakCapture.zip \
  --apple-id you@example.com --team-id TEAMID --password "$APP_SPECIFIC_PASSWORD" --wait
xcrun stapler staple "build/macos/Build/Products/Release/Augustyniak Capture.app"
```

**Linux — the whole `bundle/` directory is the artifact**; the binary needs the
`lib/` and `data/` next to it. Ship it as a tarball, or wrap it:

```bash
flutter pub global activate flutter_distributor
flutter_distributor package --platform linux --targets deb,appimage
```

**Windows — ship the whole `Release\` folder**; the `.exe` needs the DLLs and
`data\` beside it. The Build Tools alone are enough for Visual Studio 2022. For
an installer:

```powershell
flutter build windows --release
flutter pub global activate flutter_distributor
flutter_distributor package --platform windows --targets msix
```

> **Global shortcut defaults need review on Windows.** Windows reports AltGr as
> `Ctrl+Alt`, and AltGr is how the Polish layout types ą/ć/ę/ł/ń/ó/ś/ź/ż — so the
> shipped `Ctrl+Alt+A/R/N` defaults would collide. On X11 AltGr is
> `ISO_Level3_Shift`, which is why they are safe on Linux. Rebind them in Config
> if you type Polish on Windows.

**Android** — `flutter build apk --release` for sideloading,
`flutter build appbundle --release` for Google Play. Release signing and the
check for a debug-signed artifact are above. **Back the keystore up somewhere
that is not this machine**: once a build is on Play under
`ai.augustyniak.capture`, losing the key means no future build can update it
(Play App Signing makes it only the *upload* key, which Google can reset).

**iOS** — signing is configured in Xcode (`open ios/Runner.xcworkspace` →
*Signing & Capabilities* → your team). For a personal device without a paid
account, `flutter run --release` sideloads a build that expires after seven
days.

```bash
cd ios && pod install && cd ..
flutter build ipa --release
# → build/ios/ipa/*.ipa, then upload with Transporter or:
xcrun altool --upload-app -f build/ios/ipa/*.ipa -t ios \
  -u you@example.com -p "$APP_SPECIFIC_PASSWORD"
```
