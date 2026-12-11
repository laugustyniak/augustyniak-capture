import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Pins the Data Layer declarations that carry a watch take to the phone (#533).
///
/// None of them is checked by the compiler: a listener service that is not
/// exported, or a filter that lost its `wear://` scheme or its path prefix,
/// still builds and installs, and the watch simply never hears from the phone
/// (or the phone from the watch). The failure is silent and only shows with two
/// devices, so these assertions are what turn it into a red test.
void main() {
  String read(String path) => File(path).readAsStringSync();

  String service(String manifest, String name) =>
      RegExp(
        '<service\\b[^>]*$name[\\s\\S]*?</service>',
      ).firstMatch(manifest)?.group(0) ??
      '';

  test('the phone receives watch audio through an exported channel listener', () {
    final String receiver = service(
      read('android/app/src/main/AndroidManifest.xml'),
      'WearReceiverService',
    );

    expect(receiver, isNotEmpty, reason: 'WearReceiverService is declared');
    expect(receiver, contains('android:exported="true"'));
    expect(
      receiver,
      contains(
        '<action android:name="com.google.android.gms.wearable.CHANNEL_EVENT" />',
      ),
    );
    expect(
      receiver,
      contains(
        '<data android:scheme="wear" android:host="*" '
        'android:pathPrefix="/capture/audio/" />',
      ),
    );
  });

  test(
    'the watch hears the phone\'s ack through an exported message listener',
    () {
      final String listener = service(
        read('android/wear/src/main/AndroidManifest.xml'),
        'AckListenerService',
      );

      expect(listener, isNotEmpty, reason: 'AckListenerService is declared');
      expect(listener, contains('android:exported="true"'));
      expect(
        listener,
        contains(
          '<action android:name="com.google.android.gms.wearable.MESSAGE_RECEIVED" />',
        ),
      );
      expect(
        listener,
        contains(
          '<data android:scheme="wear" android:host="*" '
          'android:pathPrefix="/capture/ack" />',
        ),
      );
    },
  );

  test('the phone advertises the capture_phone capability', () {
    final String wear = read('android/app/src/main/res/values/wear.xml');

    expect(wear, contains('<string-array name="android_wear_capabilities">'));
    expect(wear, contains('<item>capture_phone</item>'));
  });
}
