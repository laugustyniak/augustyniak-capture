import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:augustyniak_capture/features/shortcuts/data/system_window_presenter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Linux presentation delegates to the activation-aware runner', () async {
    const MethodChannel channel = MethodChannel('test/window');
    final List<MethodCall> calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          calls.add(call);
          return 'wayland';
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await SystemWindowPresenter(nativeChannel: channel).present();

    expect(calls, hasLength(1));
    expect(calls.single.method, 'presentWithActivation');
  }, skip: !Platform.isLinux);
}
