import 'dart:io';

import 'package:augustyniak_capture/features/recordings/presentation/recording_view.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_page.dart';
import 'package:augustyniak_capture/features/recordings/presentation/text_note_sheet.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/shortcut_action.dart';
import 'package:augustyniak_capture/features/shortcuts/presentation/shortcuts_coordinator.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/harness.dart';

class _OverlayController extends RecordingsController {
  _OverlayController(Directory directory)
    : super(
        repository: FakeRecordingsRepository(directory),
        transcriptionService: const DisabledTranscriptionService(),
        player: FakePlayer(),
      );

  bool _recording = false;

  @override
  bool get isRecording => _recording;

  @override
  Future<void> startRecording({String? appendTo}) async {
    _recording = true;
    notifyListeners();
  }

  @override
  Future<void> stopRecording() async {
    _recording = false;
    notifyListeners();
  }
}

void main() {
  late Directory appDir;

  setUp(() {
    appDir = Directory.systemTemp.createTempSync('recording_overlay_test_');
  });

  tearDown(() {
    if (appDir.existsSync()) appDir.deleteSync(recursive: true);
  });

  testWidgets('a recording hotkey preserves an open note draft after Save', (
    WidgetTester tester,
  ) async {
    final _OverlayController recordings = _OverlayController(appDir);
    addTearDown(recordings.dispose);

    final RecordingOverlayPresenter overlay = RecordingOverlayPresenter();
    addTearDown(overlay.dispose);
    late BuildContext shellContext;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark, useMaterial3: true),
        home: Builder(
          builder: (BuildContext context) {
            shellContext = context;
            return Scaffold(
              body: TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (BuildContext context) => TextNoteSheet(),
                ),
                child: const Text('OPEN NOTE'),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('OPEN NOTE'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField), 'unfinished draft');
    await tester.pump();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );

    final ShortcutsCoordinator shortcuts = ShortcutsCoordinator(
      recordings: recordings,
      composeTextNote: () async {},
      revealQueue: () async {
        overlay.show(shellContext, controller: recordings);
      },
    );
    await tester.runAsync(
      () => shortcuts.handle(ShortcutAction.toggleRecording),
    );
    await tester.pump();

    expect(recordings.isRecording, isTrue);
    expect(find.byType(RecordingView), findsOneWidget);
    expect(find.byType(TextNoteSheet), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'unfinished draft',
    );
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isFalse,
      reason: 'the covered draft must not keep keyboard focus',
    );

    await tester.tap(find.text('SAVE'));
    await tester.pump();

    expect(recordings.isRecording, isFalse);
    expect(find.byType(RecordingView), findsNothing);
    expect(find.byType(TextNoteSheet), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'unfinished draft',
    );
    expect(
      Navigator.of(tester.element(find.byType(TextNoteSheet))).canPop(),
      isTrue,
    );
    await tester.runAsync(shortcuts.dispose);
  });

  testWidgets('the current shell uses its existing recording layer', (
    WidgetTester tester,
  ) async {
    final _OverlayController recordings = _OverlayController(appDir);
    addTearDown(recordings.dispose);
    final RecordingOverlayPresenter overlay = RecordingOverlayPresenter();
    addTearDown(overlay.dispose);
    late BuildContext shellContext;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) {
            shellContext = context;
            return const Scaffold(body: Text('QUEUE'));
          },
        ),
      ),
    );
    await recordings.startRecording();

    overlay.show(shellContext, controller: recordings);
    await tester.pump();

    expect(find.byType(RecordingView), findsNothing);
    await recordings.stopRecording();
  });
}
