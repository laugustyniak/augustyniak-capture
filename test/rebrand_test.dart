import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Pins the application's identity across every platform file that carries it.
///
/// The identity lives in seven places that nothing links together: the pubspec,
/// the root widget, and one build file per platform. A rename that reaches six
/// of them still builds, still passes every other test, and still runs — it
/// simply ships as a different app on the platform it missed. That is not a
/// failure any amount of code review reliably catches, because the values are
/// strings in files nobody reads twice.
///
/// The identifier in particular is not a name but a migration: changing it
/// orphans every install and, on mobile, the container holding their
/// recordings. It was changed once, deliberately
/// (`docs/plans/2026-08-04-augustyniak-capture-rebrand.md`). This test is what
/// makes the next change a decision rather than an accident.
void main() {
  const String displayName = 'Augustyniak Capture';
  const String packageName = 'augustyniak_capture';
  const String applicationId = 'ai.augustyniak.capture';

  String read(String path) => File(path).readAsStringSync();

  test('the Dart package and the window title carry the display name', () {
    expect(read('pubspec.yaml'), startsWith('name: $packageName'));
    expect(read('lib/app/app.dart'), contains(displayName));
  });

  test('every platform declares the same application identifier', () {
    // Android. The Kotlin package has to follow the namespace, or the activity
    // the manifest names relatively cannot be resolved.
    expect(read('android/app/build.gradle.kts'), contains(applicationId));
    expect(
      File(
        'android/app/src/main/kotlin/ai/augustyniak/capture/MainActivity.kt',
      ).existsSync(),
      isTrue,
      reason: 'the Kotlin package must match the Android namespace',
    );

    // iOS. Matched with the trailing semicolon so this sees the app target
    // rather than the `.RunnerTests` bundle id that shares the prefix.
    expect(
      read('ios/Runner.xcodeproj/project.pbxproj'),
      contains('PRODUCT_BUNDLE_IDENTIFIER = $applicationId;'),
    );

    // macOS. EXECUTABLE_NAME is part of the contract rather than a detail: the
    // display name contains a space, so without it the binary does too and
    // TEST_HOST points at a bundle that is never built.
    final String macos = read('macos/Runner/Configs/AppInfo.xcconfig');
    expect(macos, contains('PRODUCT_NAME = $displayName'));
    expect(macos, contains('EXECUTABLE_NAME = $packageName'));
    expect(macos, contains('PRODUCT_BUNDLE_IDENTIFIER = $applicationId'));

    // Linux and Windows.
    final String linux = read('linux/CMakeLists.txt');
    expect(linux, contains(packageName));
    expect(linux, contains(applicationId));
    expect(read('windows/CMakeLists.txt'), contains(packageName));
  });

  test('the watch app shares the application id but not the namespace', () {
    final String wear = read('android/wear/build.gradle.kts');

    // Different on purpose: the Data Layer matches channels and messages by
    // application id plus signing certificate, so the watch must carry the
    // phone's id. The namespace only names R and the Kotlin package, and stays
    // `.wear` so the two modules' generated classes do not collide.
    expect(wear, contains('applicationId = "$applicationId"'));
    expect(wear, contains('namespace = "$applicationId.wear"'));

    // Same signing key as the phone, or the Data Layer silently stops matching.
    expect(wear, contains('key.properties'));
  });

  // The desktop installer names the app in six more places — the bundle
  // directory, the symlink, seven icon file names, the `.desktop` file name,
  // its `Icon=` key and its `StartupWMClass`. None of them is compiled, so a
  // stale copy costs the dock icon or the single-instance handle and nothing
  // reports it. The script therefore reads the identity out of the files
  // above instead of restating it, and this is what keeps it that way: a
  // literal added there would pass every other check in this file.
  test('the desktop deploy script derives the identity rather than restating it', () {
    final String script = read('tool/deploy.sh');

    expect(script, contains('linux/CMakeLists.txt'));
    expect(script, contains('macos/Runner/Configs/AppInfo.xcconfig'));

    // The MCP helper takes the CLI name as an argument, so it is held to the
    // same rule as the script that calls it.
    for (final String path in <String>[
      'tool/deploy.sh',
      'tool/deploy-mcp.sh',
      'tool/gnome-shortcuts.sh',
      'tool/marshal.sh',
    ]) {
      for (final String literal in <String>[
        applicationId,
        displayName,
        packageName,
      ]) {
        expect(
          read(path),
          isNot(contains(literal)),
          reason:
              '$path must read "$literal" from the platform files, not '
              'carry its own copy — the next identity change would leave the '
              'launcher pointing at the previous app',
        );
      }
    }
  });
}
