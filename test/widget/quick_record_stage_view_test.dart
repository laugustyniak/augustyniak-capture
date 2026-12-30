import 'dart:io';

import 'package:augustyniak_capture/features/recordings/domain/capture_stage.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/capture_focus_view.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/harness.dart';

class _Controller extends RecordingsController {
  _Controller(FakeRecordingsRepository repository)
    : super(
        repository: repository,
        transcriptionService: const DisabledTranscriptionService(),
      );

  String? active;
  CaptureStage stage = CaptureStage.transcribing;

  @override
  String? get activeCaptureId => active;

  @override
  CaptureStage stageOf(Recording item) => stage;

  void change({String? active, CaptureStage? stage}) {
    this.active = active;
    this.stage = stage ?? this.stage;
    notifyListeners();
  }
}

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('quick_stage_'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> frames(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('shows the stage, stays for its own take, closes for the next', (
    WidgetTester tester,
  ) async {
    final _Controller controller = _Controller(
      FakeRecordingsRepository(
        dir,
        seed: <Recording>[
          Recording(
            id: 'a',
            filePath: '${dir.path}/a.m4a',
            createdAt: DateTime(2026, 12, 30),
            durationMs: 1000,
            status: RecordingStatus.completed,
            transcript: 'words',
          ),
        ],
      ),
    );
    await tester.runAsync(controller.initialize);
    // The view opens while the take being stopped is still the active one.
    controller.active = 'a';

    await tester.pumpWidget(
      hostTab(
        () => Builder(
          builder: (BuildContext context) => ElevatedButton(
            onPressed: () => showCaptureFocusView(
              context,
              controller: controller,
              recordingId: 'a',
              showStages: true,
            ),
            child: const Text('OPEN'),
          ),
        ),
        listenable: controller,
      ),
    );
    await tester.tap(find.text('OPEN'));
    await frames(tester);
    expect(find.text('Transcribing…'), findsOneWidget);

    controller.change(stage: CaptureStage.copied);
    await frames(tester);
    expect(find.text('Copied'), findsOneWidget);

    controller.change(active: 'b');
    await frames(tester);
    await frames(tester);
    expect(find.byType(Dialog), findsNothing);
  });
}
