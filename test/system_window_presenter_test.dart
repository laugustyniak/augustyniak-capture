import 'dart:io';

import 'package:augustyniak_capture/features/shortcuts/data/system_window_presenter.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/window_presenter.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeControls implements WindowControls {
  bool visible = true;
  bool minimized = false;
  final List<String> calls = <String>[];

  @override
  Future<Rect> getBounds() async => const Rect.fromLTWH(0, 0, 1000, 700);
  @override
  Future<void> setBounds(Rect bounds) async => calls.add('setBounds');
  @override
  Future<void> setSize(Size size) async => calls.add('setSize');
  @override
  Future<void> center() async => calls.add('center');
  @override
  Future<void> setSkipTaskbar(bool value) async => calls.add('skipTaskbar');
  @override
  Future<void> setAlwaysOnTop(bool value) async => calls.add('alwaysOnTop');
  @override
  Future<bool> isVisible() async => visible;
  @override
  Future<bool> isMinimized() async => minimized;
  @override
  Future<void> restore() async => calls.add('restore');
  @override
  Future<void> show() async => calls.add('show');
  @override
  Future<void> hide() async => calls.add('hide');
  @override
  Future<void> minimize() async => calls.add('minimize');
  @override
  Future<void> focus() async => calls.add('focus');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<List<String>> xdotool;
  late String active;
  late int activeExit;
  late String ours;
  late _FakeControls controls;

  Future<ProcessResult> run(String exe, List<String> args) async {
    xdotool.add(args);
    if (args.first == 'getactivewindow') {
      return ProcessResult(0, activeExit, active, '');
    }
    if (args.first == 'search' && !args.contains('windowactivate')) {
      return ProcessResult(0, 0, ours, '');
    }
    return ProcessResult(0, 0, '', '');
  }

  SystemWindowPresenter build() =>
      SystemWindowPresenter(run: run, controls: controls);

  bool activated(String id) => xdotool.any(
    (List<String> a) => a.length == 2 && a[0] == 'windowactivate' && a[1] == id,
  );

  setUp(() {
    xdotool = <List<String>>[];
    active = '4242\n';
    activeExit = 0;
    ours = '999\n';
    controls = _FakeControls();
  });

  test(
    'a visible window stays shown and the previous window regains focus',
    () async {
      final SystemWindowPresenter presenter = build();
      await presenter.enterOverlay(const Size(560, 460));
      await presenter.exitOverlay();

      expect(controls.calls, isNot(contains('hide')));
      expect(controls.calls, isNot(contains('minimize')));
      expect(activated('4242'), isTrue);
    },
  );

  test('a window that was hidden is hidden again', () async {
    controls.visible = false;
    final SystemWindowPresenter presenter = build();
    await presenter.enterOverlay(const Size(560, 460));
    await presenter.exitOverlay();

    expect(controls.calls.last, 'hide');
    expect(controls.calls, isNot(contains('minimize')));
  });

  test('a window that was minimised is minimised again', () async {
    controls.minimized = true;
    final SystemWindowPresenter presenter = build();
    await presenter.enterOverlay(const Size(560, 460));
    await presenter.exitOverlay();

    expect(controls.calls, contains('minimize'));
    expect(controls.calls, isNot(contains('hide')));
  });

  test('focus is not moved when our own window was the active one', () async {
    active = '999\n';
    final SystemWindowPresenter presenter = build();
    await presenter.enterOverlay(const Size(560, 460));
    await presenter.exitOverlay();

    expect(activated('999'), isFalse);
  });

  test('no xdotool answer leaves focus alone and does not throw', () async {
    activeExit = 1;
    final SystemWindowPresenter presenter = build();
    await presenter.enterOverlay(const Size(560, 460));
    await presenter.exitOverlay();

    expect(
      xdotool.where((List<String> a) => a.first == 'windowactivate'),
      isEmpty,
    );
  });

  test('a missing xdotool binary does not throw', () async {
    final SystemWindowPresenter presenter = SystemWindowPresenter(
      run: (String _, List<String> _) async =>
          throw const ProcessException('xdotool', <String>[]),
      controls: controls,
    );
    await presenter.enterOverlay(const Size(560, 460));
    await presenter.exitOverlay();

    expect(controls.calls, contains('setBounds'));
  });

  test('a second enter does not overwrite the recorded state', () async {
    controls.visible = false;
    final SystemWindowPresenter presenter = build();
    await presenter.enterOverlay(const Size(560, 460));
    controls.visible = true;
    await presenter.enterOverlay(const Size(560, 460));
    await presenter.exitOverlay();

    expect(controls.calls.last, 'hide');
  });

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
