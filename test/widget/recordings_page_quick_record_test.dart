import 'dart:io';

import 'package:augustyniak_capture/core/database/app_database.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recording_view.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_page.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/hotkey_binding.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/hotkey_registrar.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/quick_record.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/shortcut_action.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// The native side: one held command, cleared by [take].
class _Source implements QuickRecordSource {
  QuickRecordCommand? pending;
  void Function()? ping;

  @override
  Future<QuickRecordCommand?> take() async {
    final QuickRecordCommand? command = pending;
    pending = null;
    return command;
  }

  @override
  void listen(void Function() onAvailable) => ping = onAvailable;

  void send(QuickRecordCommand command) {
    pending = command;
    ping?.call();
  }
}

/// Keeps the page off the desktop session: on Wayland the real registrar talks
/// to the GlobalShortcuts portal, which may ask the user for permission.
class _Registrar extends NoopHotkeyRegistrar {
  int applies = 0;

  @override
  Future<Set<ShortcutAction>> apply(
    Map<ShortcutAction, HotkeyBinding> bindings,
    ShortcutTrigger onTriggered,
  ) async {
    applies++;
    return const <ShortcutAction>{};
  }
}

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory dir;
  late int starts;
  late bool allowed;
  String? takePath;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('quick_record_page_');
    PathProviderPlatform.instance = _Paths(dir.path);
    AppDatabase.resetForTesting();
    starts = 0;
    allowed = true;
    void silence(String name) => messenger.setMockMethodCallHandler(
      MethodChannel(name),
      (MethodCall call) async => null,
    );
    silence('xyz.luan/audioplayers.global');
    silence('xyz.luan/audioplayers.global/events');
    silence('plugins.it_nomads.com/flutter_secure_storage');
    silence('hotkey_manager');
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers'),
      (MethodCall call) async {
        final Object? id = (call.arguments as Map<Object?, Object?>)['playerId'];
        if (call.method == 'create') silence('xyz.luan/audioplayers/events/$id');
        return null;
      },
    );
    // A microphone that writes a few bytes where it was told to.
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.record/messages'),
      (MethodCall call) async {
        final Map<Object?, Object?> args =
            call.arguments as Map<Object?, Object?>;
        switch (call.method) {
          case 'create':
            messenger.setMockMethodCallHandler(
              MethodChannel(
                'com.llfbandit.record/events/${args['recorderId']}',
              ),
              (MethodCall call) async => null,
            );
          case 'hasPermission':
            return allowed;
          case 'start':
            starts++;
            takePath = args['path']! as String;
            File(takePath!).writeAsBytesSync(<int>[1, 2, 3]);
          case 'stop':
            return takePath;
        }
        return null;
      },
    );
  });

  tearDown(() {
    AppDatabase.resetForTesting();
    dir.deleteSync(recursive: true);
  });

  /// Lets the real file IO land until [done], without trusting a fixed span.
  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (int round = 0; round < 1500 && !done(); round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  testWidgets('a trigger records on the FAB path and ends on the stage view', (
    WidgetTester tester,
  ) async {
    final _Source source = _Source()..pending = QuickRecordCommand.record;
    final _Registrar registrar = _Registrar();
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsPage(
          quickRecordSource: source,
          hotkeyRegistrar: registrar,
        ),
      ),
    );
    final dynamic page = tester.state(find.byType(RecordingsPage));
    // Held until the index has loaded.
    expect(starts, 0);

    await until(tester, () => page.controller.isRecording as bool);
    expect(page.controller.isInitialized, isTrue);
    expect(find.byType(RecordingView), findsOneWidget);

    source.send(QuickRecordCommand.stop);
    await until(
      tester,
      () => find.text('Transcription failed').evaluate().isNotEmpty,
    );
    expect(find.byType(Dialog), findsOneWidget);
    Navigator.of(tester.element(find.byType(Dialog))).pop();
    await tester.pump(const Duration(milliseconds: 400));

    // From another tab: `_startRecording` brings the Queue back.
    page.setState(() => page.navigationIndex = 1);
    await tester.pump();
    source.send(QuickRecordCommand.toggle);
    await until(tester, () => page.controller.isRecording as bool);
    expect(page.navigationIndex, 0);
    source.send(QuickRecordCommand.toggle);
    await until(
      tester,
      () => !(page.controller.isRecording as bool) && starts == 2,
    );
    await until(tester, () => find.byType(Dialog).evaluate().isNotEmpty);
    Navigator.of(tester.element(find.byType(Dialog))).pop();
    await tester.pump(const Duration(milliseconds: 400));

    // Under an open dialog the recording screen still comes to the front.
    showDialog<void>(
      context: page.context as BuildContext,
      builder: (BuildContext context) => const AlertDialog(title: Text('busy')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    source.send(QuickRecordCommand.record);
    await until(tester, () => page.controller.isRecording as bool);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(RecordingView).hitTestable(), findsOneWidget);
    source.send(QuickRecordCommand.stop);
    await until(tester, () => !(page.controller.isRecording as bool));

    expect(registrar.applies, greaterThan(0));

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a refused microphone brings the Queue and its error forward', (
    WidgetTester tester,
  ) async {
    allowed = false;
    // Dropped as stale, and shows when the page has started taking commands.
    final _Source source = _Source()..pending = QuickRecordCommand.stop;
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsPage(
          quickRecordSource: source,
          hotkeyRegistrar: _Registrar(),
        ),
      ),
    );
    final dynamic page = tester.state(find.byType(RecordingsPage));
    await until(tester, () => source.pending == null);

    page.setState(() => page.navigationIndex = 1);
    await tester.pump();
    source.send(QuickRecordCommand.record);
    await until(tester, () => page.controller.error != null);

    expect(starts, 0);
    expect(page.navigationIndex, 0);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}
