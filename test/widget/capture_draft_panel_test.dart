import 'dart:io';

import 'package:augustyniak_capture/features/recordings/data/capture_draft_store.dart';
import 'package:augustyniak_capture/features/recordings/data/media_picker.dart';
import 'package:augustyniak_capture/features/recordings/presentation/capture_draft_controller.dart';
import 'package:augustyniak_capture/features/recordings/presentation/capture_draft_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../support/harness.dart';

void main() {
  late Directory root;
  late File photo;

  // Sync IO in setUp: an awaited createTemp in a testWidgets body never
  // resumes (docs/architecture/testing-widgets.md).
  setUp(() {
    root = Directory.systemTemp.createTempSync('draft-panel');
    // A PDF, not an image: an undecodable PNG thumbnail would keep the
    // image cache busy in the fake-async zone.
    photo = File(p.join(root.path, 'brief.pdf'))
      ..writeAsBytesSync(<int>[1, 2, 3]);
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  /// Real file IO started from the fake-async zone lands only while
  /// `runAsync` lets it, so poll for the result instead of counting rounds.
  Future<void> settleUntil(WidgetTester tester, bool Function() done) async {
    for (int i = 0; i < 200 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(done(), isTrue, reason: 'the draft write never landed');
  }

  Future<CaptureDraftController> pumpPanel(WidgetTester tester) async {
    final CaptureDraftController draft = CaptureDraftController(
      FileCaptureDraftStore(
        () async => Directory(p.join(root.path, 'capture-draft')),
      ),
      textDebounce: Duration.zero,
    );
    await tester.runAsync(draft.load);
    await tester.pumpWidget(
      hostTab(
        () => SingleChildScrollView(
          child: CaptureDraftPanel(
            draft: draft,
            picker: FakePicker(PickedMedia(file: photo)),
          ),
        ),
      ),
    );
    await tester.pump();
    return draft;
  }

  testWidgets('a note and a file are added, edited and removed before SAVE', (
    WidgetTester tester,
  ) async {
    final CaptureDraftController draft = await pumpPanel(tester);

    await tester.enterText(find.byType(TextField), 'https://example.com/spec');
    await tester.tap(find.bySemanticsLabel('Add note to capture'));
    await settleUntil(
      tester,
      () => find.text('ADDED TO THIS CAPTURE · 1').evaluate().isNotEmpty,
    );
    expect(find.text('https://example.com/spec'), findsOneWidget);
    expect(find.text('ADDED TO THIS CAPTURE · 1'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Attach files to capture'));
    await settleUntil(
      tester,
      () => find.text('brief.pdf').evaluate().isNotEmpty,
    );
    expect(find.text('brief.pdf'), findsOneWidget);
    expect(draft.items, hasLength(2));

    await tester.tap(find.byTooltip('Edit'));
    await tester.pump();
    await tester.pump();
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'the spec link',
    );
    await tester.tap(find.text('SAVE'));
    await settleUntil(tester, () => draft.items.first.text == 'the spec link');
    expect(find.text('the spec link'), findsOneWidget);
    // Let the dialog's exit animation finish, or its barrier takes the tap.
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AlertDialog), findsNothing);

    await tester.tap(find.byTooltip('Remove').last);
    await settleUntil(
      tester,
      () =>
          draft.items.length == 1 && find.text('brief.pdf').evaluate().isEmpty,
    );
    expect(find.text('brief.pdf'), findsNothing);
    expect(draft.items.single.text, 'the spec link');

    draft.dispose();
  });
}
