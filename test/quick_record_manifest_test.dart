import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Android wiring no JVM or widget test can see: who may send a quick-record
/// command. `MainActivity` is exported, so an action on its intent would let any
/// app stop a take and lose everything said after it.
void main() {
  const String main = 'android/app/src/main';
  const String kotlin = '$main/kotlin/ai/augustyniak/capture';
  String read(String path) => File(path).readAsStringSync();

  /// The opening tag of the manifest component called [name].
  String component(String tag, String name) => RegExp('<$tag\\s[^>]*>')
      .allMatches(read('$main/AndroidManifest.xml'))
      .map((RegExpMatch match) => match.group(0)!)
      .singleWhere((String found) => found.contains('android:name="$name"'));

  test('only the Record alias is reachable from outside', () {
    expect(
      component('activity', '.QuickRecordActivity'),
      contains('android:exported="false"'),
    );
    expect(
      component('activity-alias', '.RecordAlias'),
      contains('android:exported="true"'),
    );
  });

  test('MainActivity takes commands from the holder, not from intents', () {
    final String source = read('$kotlin/MainActivity.kt');
    // Moved into the activity when it arrives, so it dies with that activity.
    expect('quickRecord.collect()'.allMatches(source), hasLength(2));
    expect(source, contains('result.success(quickRecord.take())'));
    expect(source, isNot(contains('QuickRecordIntents.take()')));
    expect(source, isNot(contains('QuickRecordIntents.command(')));
    expect(source, isNot(contains('intent.action')));
  });

  test('the notification Stop goes through the private activity', () {
    final String source = read('$kotlin/CaptureForegroundService.kt');
    expect(source, contains('Intent(this, QuickRecordActivity::class.java)'));
    expect(source, contains('QuickRecordIntents.STOP'));
  });

  test('the app shortcut goes through the record-only alias', () {
    expect(
      read('$main/res/xml/shortcuts.xml'),
      contains('android:targetClass="ai.augustyniak.capture.RecordAlias"'),
    );
  });
}
