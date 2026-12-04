import 'package:augustyniak_capture/app/ui_kit.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/queue_list_row.dart';
import 'package:augustyniak_capture/features/settings/domain/queue_density.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/harness.dart';

/// Silence is not a failure to show in red: the provider answered correctly and
/// the capture stays retryable, but the row must not read as an error.
void main() {
  Future<void> pumpRow(WidgetTester tester, Recording recording) async {
    await tester.pumpWidget(
      hostTab(
        () => QueueListRow(
          recording: recording,
          selected: false,
          isEnriching: false,
          density: QueueDensity.comfortable,
          onTap: () {},
        ),
      ),
    );
    await tester.pump();
  }

  Color secondLineColor(WidgetTester tester, String text) =>
      tester.widget<Text>(find.text(text)).style!.color!;

  testWidgets('a no-speech capture is shown neutral, without the exception', (
    WidgetTester tester,
  ) async {
    await pumpRow(
      tester,
      makeRecording(
        id: 'silent',
        status: RecordingStatus.failed,
        error: const NoSpeechException().toString(),
      ),
    );

    expect(find.text('No speech detected'), findsOneWidget);
    expect(find.textContaining('FormatException'), findsNothing);
    expect(secondLineColor(tester, 'No speech detected'), Console.muted);
  });

  testWidgets('any other failure keeps the error colour', (
    WidgetTester tester,
  ) async {
    await pumpRow(
      tester,
      makeRecording(
        id: 'broken',
        status: RecordingStatus.failed,
        error: 'HttpException: boom',
      ),
    );

    expect(secondLineColor(tester, 'HttpException: boom'), Console.redSoft);
  });
}
