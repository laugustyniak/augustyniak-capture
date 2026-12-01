import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:augustyniak_capture/features/shortcuts/data/system_window_presenter.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/window_presenter.dart';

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
    expect(calls.single.arguments, isNull);
  }, skip: !Platform.isLinux);

  test('Linux sends the compositor token with the present request', () async {
    const MethodChannel channel = MethodChannel('test/window-token');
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

    await WindowActivation.run<Future<void>>(
      'compositor-token',
      () => SystemWindowPresenter(nativeChannel: channel).present(),
    );

    expect(calls.single.method, 'presentWithActivation');
    expect(calls.single.arguments, 'compositor-token');
  }, skip: !Platform.isLinux);
}
