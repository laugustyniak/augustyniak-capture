import 'dart:io';

import 'package:augustyniak_capture/features/connections/domain/daily_connections.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/queue_list_row.dart';
import 'package:augustyniak_capture/features/recordings/presentation/queue_tab.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/harness.dart';

/// Groups the first two open captures, whatever they are.
class _PairService implements DailyConnectionsService {
  @override
  Future<DailyConnectionsReport> review(
    ConnectionsScope scope,
    List<Recording> captures, {
    Map<String, String> projectNames = const <String, String>{},
  }) async => DailyConnectionsReport(
    scope: scope,
    groups: <ConnectionGroup>[
      ConnectionGroup(
        kind: ConnectionKind.sameTopic,
        title: 'Same errand',
        explanation: 'Both are the same errand.',
        captureIds: <String>['a', 'c'],
      ),
    ],
  );
}

/// Multi-select in the queue (#498, #546): the merge preview, the desktop
/// modifier/keyboard layer and the phone's long-press selection mode.
void main() {
  late Directory appDir;

  setUp(
    () => appDir = Directory.systemTemp.createTempSync('augustyniak_multi_'),
  );
  tearDown(() => appDir.deleteSync(recursive: true));

  /// The harness fixes every `createdAt`; the preview order needs distinct ones.
  Recording note(String id, String title, int hour) {
    final Recording base = makeRecording(
      id: id,
      title: title,
      transcript: 'text of $id',
    );
    return Recording(
      id: base.id,
      filePath: base.filePath,
      createdAt: DateTime.utc(2026, 7, 27, hour),
      durationMs: base.durationMs,
      status: base.status,
      transcript: base.transcript,
      title: title,
    );
  }

  final List<({List<String> ids, bool closeOriginals})> merges =
      <({List<String> ids, bool closeOriginals})>[];

  Future<RecordingsController> pump(
    WidgetTester tester, {
    required double width,
    List<Recording>? seed,
    DailyConnectionsService? connections,
  }) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    merges.clear();
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: seed ??
          <Recording>[
            note('a', 'Alpha note', 9),
            note('b', 'Beta note', 10),
            note('c', 'Gamma note', 11),
            note('d', 'Delta note', 12),
          ],
    );
    await tester.pumpWidget(
      hostTab(
        () => QueueTab(
          controller: controller,
          dailyConnectionsService: connections,
          mergeRecordings: (Iterable<String> ids, {bool closeOriginals = false}) {
            merges.add((ids: ids.toList(), closeOriginals: closeOriginals));
            return Future<String?>.value('a');
          },
        ),
        listenable: controller,
      ),
    );
    await tester.pump();
    return controller;
  }

  Finder check(String title) =>
      find.bySemanticsLabel('Select $title to merge');
  Finder rowOf(String title) =>
      find.ancestor(of: find.text(title), matching: find.byType(QueueListRow));

  Finder titleIn(String title) =>
      find.descendant(of: rowOf(title), matching: find.text(title));

  Future<void> ctrlTap(WidgetTester tester, Finder target) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(target);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  testWidgets('merge preview lists captures oldest first, originals done on', (
    WidgetTester tester,
  ) async {
    await pump(tester, width: 1400);
    await tester.tap(check('Gamma note'));
    await tester.tap(check('Alpha note'));
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'MERGE 2'));
    await tester.pumpAndSettle();

    expect(merges, isEmpty, reason: 'MERGE opens the preview, not the merge');
    final Finder first = find.byKey(const ValueKey<String>('merge-preview-0'));
    final Finder second = find.byKey(const ValueKey<String>('merge-preview-1'));
    expect(
      find.descendant(of: first, matching: find.text('Alpha note')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: second, matching: find.text('Gamma note')),
      findsOneWidget,
    );
    final CheckboxListTile mark = tester.widget(
      find.widgetWithText(CheckboxListTile, 'Mark originals done'),
    );
    expect(mark.value, isTrue);

    await tester.tap(find.widgetWithText(TextButton, 'MERGE').last);
    await tester.pumpAndSettle();
    expect(merges.single.ids, <String>['a', 'c']);
    expect(merges.single.closeOriginals, isTrue);
  });

  testWidgets('SELECT THESE turns a suggested group into the selection', (
    WidgetTester tester,
  ) async {
    await pump(tester, width: 1400, connections: _PairService());
    await tester.tap(find.text('REVIEW CONNECTIONS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not done yet'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('REVIEW OPEN'));
    await tester.pump();
    await tester.pump();
    await tester.ensureVisible(find.text('SELECT THESE'));
    await tester.tap(find.text('SELECT THESE'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(TextButton, 'MERGE 2'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'MERGE 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'MERGE').last);
    await tester.pumpAndSettle();
    expect(merges.single.ids, <String>['a', 'c']);
  });

  testWidgets('merge preview can keep originals open and can be cancelled', (
    WidgetTester tester,
  ) async {
    await pump(tester, width: 1400);
    await tester.tap(check('Alpha note'));
    await tester.tap(check('Beta note'));
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'MERGE 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mark originals done'));
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'MERGE').last);
    await tester.pumpAndSettle();
    expect(merges.single.closeOriginals, isFalse);

    await tester.tap(check('Gamma note'));
    await tester.tap(check('Delta note'));
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'MERGE 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'CANCEL'));
    await tester.pumpAndSettle();
    expect(merges, hasLength(1));
    expect(find.text('2 selected'), findsOneWidget, reason: 'selection kept');
  });

  testWidgets('desktop checkbox is muted until hover, focus or a selection', (
    WidgetTester tester,
  ) async {
    await pump(tester, width: 1400);
    Finder fade(String title) => find.descendant(
      of: rowOf(title),
      matching: find.byType(AnimatedOpacity),
    );
    double opacityOf(String title) =>
        tester.widget<AnimatedOpacity>(fade(title).first).opacity;

    expect(check('Beta note'), findsOneWidget, reason: 'always present');
    expect(opacityOf('Beta note'), lessThan(1));

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(rowOf('Beta note')));
    await tester.pump();
    expect(opacityOf('Beta note'), 1);
    expect(opacityOf('Delta note'), lessThan(1));

    await mouse.moveTo(const Offset(5, 5));
    await tester.tap(check('Beta note'));
    await tester.pump();
    expect(opacityOf('Delta note'), 1, reason: 'any selection unmutes all');
  });

  testWidgets('ctrl-click toggles a row without opening it', (
    WidgetTester tester,
  ) async {
    await pump(tester, width: 1400);
    await ctrlTap(tester, titleIn('Gamma note'));
    expect(find.text('1 selected'), findsOneWidget);
    expect(
      tester.widget<QueueListRow>(rowOf('Gamma note')).selected,
      isFalse,
      reason: 'the row was selected for merging, not opened',
    );
    await ctrlTap(tester, titleIn('Gamma note'));
    expect(find.textContaining('selected'), findsNothing);
  });

  testWidgets('shift-click selects the range from the last toggled row', (
    WidgetTester tester,
  ) async {
    await pump(tester, width: 1400);
    final List<String> order = <String>[
      for (final QueueListRow r in tester.widgetList<QueueListRow>(
        find.byType(QueueListRow),
      ))
        r.recording.id,
    ];
    expect(order, hasLength(4));
    String titleOf(int i) =>
        tester.widgetList<QueueListRow>(find.byType(QueueListRow)).elementAt(i)
            .recording.title!;
    await ctrlTap(tester, titleIn(titleOf(0)));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(titleIn(titleOf(2)));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(find.text('3 selected'), findsOneWidget);
    expect(
      tester.widget<QueueListRow>(rowOf(titleOf(1))).mergeSelected,
      isTrue,
    );
    expect(
      tester.widget<QueueListRow>(rowOf(titleOf(3))).mergeSelected,
      isFalse,
    );
  });

  testWidgets('x toggles, m previews at two, Escape clears first', (
    WidgetTester tester,
  ) async {
    await pump(tester, width: 1400);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
    await tester.pump();
    expect(find.text('1 selected'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.pumpAndSettle();
    expect(find.text('Mark originals done'), findsNothing, reason: '< 2');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
    await tester.pump();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.pumpAndSettle();
    expect(find.text('Mark originals done'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'CANCEL'));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.textContaining('selected'), findsNothing);
  });

  testWidgets('x, m and ctrl+A are left to a focused text field', (
    WidgetTester tester,
  ) async {
    await pump(tester, width: 1400);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<EditableText>(),
      isNotNull,
    );

    // A handled key never reaches the text input, so the letter would be
    // swallowed: the queue must report these as unhandled while typing.
    expect(await tester.sendKeyEvent(LogicalKeyboardKey.keyX), isFalse);
    expect(await tester.sendKeyEvent(LogicalKeyboardKey.keyM), isFalse);
    // Ctrl+A is the field's own select-all; it must not select rows.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.textContaining('selected'), findsNothing);
  });

  testWidgets('ctrl+A selects every visible row', (WidgetTester tester) async {
    await pump(tester, width: 1400);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.text('4 selected'), findsOneWidget);
  });

  group('phone', () {
    testWidgets('long-press enters selection mode; tap toggles; back exits', (
      WidgetTester tester,
    ) async {
      await pump(tester, width: 400);
      expect(find.byType(Checkbox), findsNothing);
      expect(find.bySemanticsLabel('Mark capture done'), findsWidgets);

      await tester.longPress(titleIn('Alpha note'));
      await tester.pump();
      expect(find.text('1 selected'), findsOneWidget);
      expect(
        find.bySemanticsLabel('Mark capture done'),
        findsNothing,
        reason: 'the done check is hidden in selection mode',
      );
      expect(
        tester.widget<TextButton>(find.widgetWithText(TextButton, 'MERGE 1'))
            .onPressed,
        isNull,
      );

      await tester.tap(titleIn('Beta note'));
      await tester.pump();
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.text('Mark originals done'), findsNothing);
      expect(find.byType(QueueTab), findsOneWidget);
      expect(
        tester.widget<TextButton>(find.widgetWithText(TextButton, 'MERGE 2'))
            .onPressed,
        isNotNull,
      );

      await tester.tap(titleIn('Beta note'));
      await tester.pump();
      expect(find.text('1 selected'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.textContaining('selected'), findsNothing);
      expect(find.bySemanticsLabel('Mark capture done'), findsWidgets);
    });

    testWidgets('DONE closes every selected capture and ends the mode', (
      WidgetTester tester,
    ) async {
      final RecordingsController controller = await pump(tester, width: 400);
      await tester.longPress(titleIn('Alpha note'));
      await tester.pump();
      await tester.tap(titleIn('Beta note'));
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(TextButton, 'DONE'));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(find.textContaining('selected'), findsNothing);
      expect(
        controller.recordings
            .where((Recording r) => r.isProcessedByUser)
            .map((Recording r) => r.id),
        unorderedEquals(<String>['a', 'b']),
      );
    });
  });
}
