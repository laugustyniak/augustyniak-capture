import 'dart:io';

import 'package:augustyniak_capture/app/ui_kit.dart';
import 'package:augustyniak_capture/features/recordings/domain/camera_capture.dart';
import 'package:augustyniak_capture/features/recordings/presentation/capture_nav_bar.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/harness.dart';

class _DeniedCamera implements CameraCapture {
  @override
  bool get isAvailable => true;

  @override
  Future<String?> takePhoto(File destination) async =>
      throw const CameraPermissionDeniedException();

  @override
  Future<String?> startVideo(File destination) async =>
      throw const CameraPermissionDeniedException();

  @override
  Future<void> stopVideo() async {}
}

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('cam_perm_'));
  tearDown(() => dir.deleteSync(recursive: true));

  Widget host(RecordingsController controller) => hostTab(
    () => Column(
      children: <Widget>[
        if (controller.error != null) ErrorBanner(message: controller.error!),
        const Spacer(),
        CaptureNavBar(
          destinations: const <CaptureNavDestination>[
            CaptureNavDestination(
              icon: Icons.tune_rounded,
              label: 'CONFIG',
              shortLabel: 'CONFIG',
            ),
          ],
          selectedIndex: 0,
          onSelected: (_) {},
          busy: controller.isBusy,
          onRecord: controller.startRecording,
          onOpenCaptureMenu: () {},
          onRecordWithCamera: controller.canCaptureCamera
              ? () => controller.captureVideo(fromVoice: true)
              : null,
        ),
      ],
    ),
    listenable: controller,
  );

  testWidgets(
    'a denied camera permission shows the banner and keeps the queue',
    (WidgetTester tester) async {
      final RecordingsController controller =
          await tester.runAsync(
                () => buildRecordingsController(
                  dir,
                  cameraCapture: _DeniedCamera(),
                ),
              )
              as RecordingsController;

      await tester.pumpWidget(host(controller));
      expect(find.text('Camera permission denied.'), findsNothing);

      await tester.tap(find.bySemanticsLabel('Record voice note with camera'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Camera permission denied.'), findsOneWidget);
      expect(controller.recordings, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the camera action is hidden when no camera is available', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller =
        await tester.runAsync(() => buildRecordingsController(dir))
            as RecordingsController;

    await tester.pumpWidget(host(controller));

    expect(
      find.bySemanticsLabel('Record voice note with camera'),
      findsNothing,
    );
  });
}
