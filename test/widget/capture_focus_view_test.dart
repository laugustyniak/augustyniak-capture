import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:augustyniak_capture/app/ui_kit.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/agent_artifact.dart';
import 'package:augustyniak_capture/features/settings/domain/app_settings.dart';
import 'package:augustyniak_capture/features/recordings/domain/note_vault.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/audio_waveform_visualizer.dart';
import 'package:augustyniak_capture/features/recordings/presentation/capture_focus_view.dart';
import 'package:augustyniak_capture/features/recordings/presentation/note_inspector.dart';
import 'package:augustyniak_capture/features/recordings/presentation/queue_list_row.dart';
import 'package:augustyniak_capture/features/recordings/presentation/queue_tab.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recording_card.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recording_editor.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';

import '../support/harness.dart';

/// The queue's direct inline editing and focus reading view tests.
void main() {
  late Directory appDir;

  setUp(
    () => appDir = Directory.systemTemp.createTempSync(
      'augustyniak_capture_focus_',
    ),
  );
  tearDown(() => appDir.deleteSync(recursive: true));

  /// Scoped to the dialog on purpose: the queue is still built underneath it,
  /// and the card there renders the same capture's text — raw, three lines of
  /// it. An unscoped finder would be satisfied by the card and would pass
  /// against a focus view that rendered nothing at all.
  Finder inFocusView(Finder matching) =>
      find.descendant(of: find.byType(Dialog), matching: matching);

  Future<void> pumpQueue(
    WidgetTester tester,
    RecordingsController controller, {
    Size surface = const Size(1200, 900),
    ValueChanged<String>? onAppendRecording,
    VoidCallback? onRecordNew,
    double splitRatio = AppSettings.defaultQueueSplitRatio,
  }) async {
    tester.view.physicalSize = surface;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      hostTab(
        () => QueueTab(
          controller: controller,
          onAppendRecording: onAppendRecording,
          onRecordNew: onRecordNew,
          splitRatio: splitRatio,
        ),
        listenable: controller,
      ),
    );
    await tester.pump();
  }

  testWidgets('phone detail offers a fragment without entering edit mode', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'voice-1', title: 'Voice note'),
      ],
    );
    String? appendedId;
    await pumpQueue(
      tester,
      controller,
      surface: const Size(393, 852),
      onAppendRecording: (String id) => appendedId = id,
    );

    await tester.tap(find.text('Voice note'));
    await tester.pumpAndSettle();
    expect(find.byType(RecordingEditor), findsNothing);
    // The result header is folded under DETAILS on a phone (#451).
    await tester.tap(find.byKey(CaptureDetailPanel.detailsToggleKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('+ Fragment'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'RECORDING'));
    await tester.pumpAndSettle();

    expect(appendedId, 'voice-1');
    expect(find.byType(RecordingEditor), findsNothing);
    expect(find.byType(CaptureDetailPanel), findsNothing);
  });

  Future<void> pumpFocusView(
    WidgetTester tester,
    RecordingsController controller,
    String recordingId, {
    Size surface = const Size(1200, 900),
  }) async {
    tester.view.physicalSize = surface;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      hostTab(
        () => Builder(
          builder: (BuildContext context) => ElevatedButton(
            onPressed: () => showCaptureFocusView(
              context,
              controller: controller,
              recordingId: recordingId,
            ),
            child: const Text('OPEN'),
          ),
        ),
        listenable: controller,
      ),
    );
    await tester.pump();
    await tester.tap(find.text('OPEN'));
    await tester.pumpAndSettle();
  }

  testWidgets('focus view shows saved connections and opens their analysis',
      (WidgetTester tester) async {
    final File analysis = File('${appDir.path}/Analysis/focus-links.md');
    analysis.parent.createSync();
    analysis.writeAsStringSync('# Connections\n\n[[Projects/Plan]]\n');
    final Recording seeded = makeRecording(
      id: 'focus-links',
      title: 'Connect the notes',
      transcript: 'A short captured thought.',
    ).copyWith(artifacts: <AgentArtifact>[
      AgentArtifact(
        id: analysis.path,
        captureId: 'focus-links',
        title: 'Connections and next step',
        path: analysis.path,
        updatedAt: DateTime.now(),
        snippet: 'Related to the project plan.',
      ),
    ]);
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[seeded],
      noteVault: _FakeTestVault(),
      connectionVaultRoot: () => appDir,
    );

    await pumpFocusView(tester, controller, 'focus-links');
    expect(inFocusView(find.text('CONNECTIONS & NEXT STEP')), findsOneWidget);
    expect(inFocusView(find.text('Related to the project plan.')), findsOneWidget);
    await tester.tap(inFocusView(find.text('READ ANALYSIS')));
    await tester.pump();
    for (int attempt = 0; attempt < 10; attempt++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump(const Duration(milliseconds: 20));
      if (find.textContaining('[[Projects/Plan]]').evaluate().isNotEmpty) break;
    }
    expect(find.textContaining('[[Projects/Plan]]'), findsOneWidget);
  });

  testWidgets('tapping the card body opens inline editing directly', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'body_tap',
          title: 'Kitchen rebuild',
          transcript: 'Ring the joiner about the worktop.',
        ),
      ],
    );
    await pumpQueue(tester, controller);

    expect(find.byType(RecordingEditor), findsNothing);
    // The title, not a button: tapping the card directly enters inline edit mode.
    await tester.tap(find.text('Kitchen rebuild'));
    await tester.pumpAndSettle();

    expect(find.byType(RecordingEditor), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('a control on the card still wins the tap', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'button_tap',
          title: 'Kitchen rebuild',
          transcript: 'Ring the joiner about the worktop.',
        ),
      ],
    );
    await pumpQueue(tester, controller);

    await tester.tap(find.byTooltip('Copy text'));
    await tester.pumpAndSettle();

    // The copy button consumed it; the body gesture underneath did not also
    // fire and enter edit mode.
    expect(find.byType(RecordingEditor), findsNothing);
  });

  testWidgets(
    'on a phone a row opens the capture on its own page, editable there',
    (WidgetTester tester) async {
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'row_tap',
            title: 'Kitchen rebuild',
            summary: 'Chase the worktop.',
            transcript: 'Ring the joiner about the worktop.',
          ),
        ],
      );
      await pumpQueue(tester, controller, surface: const Size(393, 852));

      // Rows, not cards: title and one summary line, nothing to act on.
      expect(find.byType(RecordingCard), findsNothing);
      expect(find.byType(QueueListRow), findsOneWidget);
      expect(find.text('Chase the worktop.'), findsOneWidget);
      expect(find.text('Ring the joiner about the worktop.'), findsNothing);

      await tester.tap(find.text('Kitchen rebuild'));
      await tester.pumpAndSettle();

      final Finder panel = find.byType(CaptureDetailPanel);
      expect(panel, findsOneWidget);
      expect(
        find.descendant(
          of: panel,
          matching: find.text('Ring the joiner about the worktop.'),
        ),
        findsOneWidget,
      );
      // The keyboard legend is a desktop thing.
      expect(find.textContaining('j / k'), findsNothing);

      // Every move lives in the actions sheet on a phone (#551).
      await tester.tap(find.bySemanticsLabel(CaptureDetailPanel.actionsLabel));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Edit title and text'));
      await tester.pumpAndSettle();
      expect(find.byType(RecordingEditor), findsOneWidget);
    },
  );

  group('text first on a phone (#451)', () {
    const String body = 'Ring the joiner about the worktop before Friday.';

    Future<RecordingsController> openFull(
      WidgetTester tester, {
      Size surface = const Size(393, 852),
      RecordingStatus status = RecordingStatus.completed,
      String text = body,
      VoidCallback? onRecordNew,
    }) async {
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          // Every field filled and not yet reviewed, so the result header,
          // the badges, the player and the whole action bar all apply.
          makeRecording(
            id: 'full',
            title: 'Kitchen rebuild',
            status: status,
            category: CaptureCategory.task,
            summary: 'Chase the worktop.\nThen the tiles.\nThen the sink.',
            tags: const <String>['kitchen', 'joiner', 'worktop'],
            transcript: status == RecordingStatus.completed ? text : null,
            error: status == RecordingStatus.failed ? 'Model missing' : null,
            sizeBytes: 6800000,
          ),
        ],
      );
      await pumpQueue(
        tester,
        controller,
        surface: surface,
        onRecordNew: onRecordNew,
      );
      await tester.tap(find.text('Kitchen rebuild'));
      if (status == RecordingStatus.pendingTranscription) {
        // ProcessingHero repeats forever: pump past the page route instead.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
      } else {
        await tester.pumpAndSettle();
      }
      return controller;
    }

    Finder inPanel(Finder matching) =>
        find.descendant(of: find.byType(CaptureDetailPanel), matching: matching);

    testWidgets('the transcript is on the first screen without scrolling', (
      WidgetTester tester,
    ) async {
      await openFull(tester);

      final Finder text = inPanel(find.text(body));
      expect(text, findsOneWidget);
      final Rect bar = tester.getRect(find.byKey(CaptureDetailPanel.barKey));
      expect(tester.getRect(text).top, lessThan(bar.top));
    });

    testWidgets('details stay collapsed until asked for', (
      WidgetTester tester,
    ) async {
      await openFull(tester);

      expect(inPanel(find.text('Chase the worktop.')), findsNothing);
      expect(inPanel(find.textContaining('#kitchen')), findsNothing);

      await tester.tap(find.byKey(CaptureDetailPanel.detailsToggleKey));
      await tester.pumpAndSettle();

      expect(inPanel(find.textContaining('Chase the worktop.')), findsOneWidget);
      expect(inPanel(find.text('#kitchen')), findsOneWidget);
    });

    testWidgets('mark done needs no expanding', (WidgetTester tester) async {
      final RecordingsController controller = await openFull(tester);
      final Finder bar = find.byKey(CaptureDetailPanel.barKey);

      await tester.tap(
        find.descendant(of: bar, matching: find.text('Mark done')),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(controller.recordings.single.isProcessedByUser, isTrue);
    });

    testWidgets('a failed capture keeps its reason and Retry on screen', (
      WidgetTester tester,
    ) async {
      await openFull(tester, status: RecordingStatus.failed);
      final Finder bar = find.byKey(CaptureDetailPanel.barKey);

      expect(inPanel(find.textContaining('Model missing')), findsOneWidget);
      expect(
        find.descendant(of: bar, matching: find.text('Retry')),
        findsOneWidget,
      );
    });

    testWidgets('the progress strip and the player sit above the text', (
      WidgetTester tester,
    ) async {
      await openFull(tester);

      final Finder strip = find.byKey(NoteProgressStrip.stripKey);
      expect(strip, findsOneWidget);
      // SelectionArea merges the panel's semantics into one node.
      expect(
        find.bySemanticsLabel(
          RegExp('Progress: Saved done, Enriched done, Done todo'),
        ),
        findsOneWidget,
      );
      final double textTop = tester.getRect(inPanel(find.text(body))).top;
      expect(tester.getRect(strip).top, lessThan(textTop));
      expect(
        tester.getRect(inPanel(find.byType(AudioWaveformVisualizer))).top,
        lessThan(textTop),
      );
    });

    testWidgets('Actions in the bar opens a sheet with every move', (
      WidgetTester tester,
    ) async {
      await openFull(tester);
      final Finder bar = find.byKey(CaptureDetailPanel.barKey);
      expect(
        find.descendant(of: bar, matching: find.text('Copy note')),
        findsNothing,
      );

      await tester.tap(find.descendant(of: bar, matching: find.text('Actions')));
      await tester.pumpAndSettle();

      final Finder sheet = find.byKey(NoteActionsSheet.sheetKey);
      expect(sheet, findsOneWidget);
      for (final String label in <String>[
        'Enrich again',
        'Play recording',
        'Edit note',
        'Copy note',
        'Schedule',
      ]) {
        expect(
          find.descendant(of: sheet, matching: find.text(label)),
          findsOneWidget,
          reason: label,
        );
      }
      expect(
        find.descendant(
          of: sheet,
          matching: find.textContaining('index persisted, 1 segment'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.bySemanticsLabel('Close actions'));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
    });

    testWidgets('a sheet row closes the sheet and runs its entry point', (
      WidgetTester tester,
    ) async {
      await openFull(tester);

      await tester.tap(find.bySemanticsLabel(CaptureDetailPanel.actionsLabel));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Edit title and text'));
      await tester.pumpAndSettle();

      expect(find.byKey(NoteActionsSheet.sheetKey), findsNothing);
      expect(find.byType(RecordingEditor), findsOneWidget);
    });

    testWidgets('a queued capture offers Cancel in the bar', (
      WidgetTester tester,
    ) async {
      await openFull(tester, status: RecordingStatus.pendingTranscription);
      final Finder bar = find.byKey(CaptureDetailPanel.barKey);
      expect(
        find.descendant(of: bar, matching: find.text('Cancel')),
        findsOneWidget,
      );
    });

    testWidgets('desktop keeps its actions open and reads text before summary', (
      WidgetTester tester,
    ) async {
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'desk',
            title: 'Kitchen rebuild',
            summary: 'Chase the worktop.',
            tags: const <String>['kitchen'],
            transcript: body,
          ),
        ],
      );
      // Master-detail, the panel beside the list.
      await pumpQueue(tester, controller, surface: const Size(1400, 900));
      await tester.pumpAndSettle();
      expect(find.byType(CaptureDetailPanel), findsOneWidget);

      expect(find.byKey(CaptureDetailPanel.barKey), findsNothing);
      expect(find.byKey(CaptureDetailPanel.detailsToggleKey), findsNothing);
      expect(inPanel(find.text('Enrich')), findsOneWidget);
      final double textTop = tester.getRect(inPanel(find.text(body))).top;
      expect(
        textTop,
        lessThan(
          tester.getRect(inPanel(find.textContaining('Chase the worktop.'))).top,
        ),
      );
      expect(
        textTop,
        lessThan(tester.getRect(inPanel(find.text('#kitchen'))).top),
      );
    });

    testWidgets('the bar fits a 360 px phone', (WidgetTester tester) async {
      await openFull(tester, surface: const Size(360, 800));
      expect(tester.takeException(), isNull);
      expect(find.byKey(CaptureDetailPanel.barKey), findsOneWidget);
    });

    testWidgets('Retry, Record, Actions and Mark done all fit 360 px', (
      WidgetTester tester,
    ) async {
      await openFull(
        tester,
        surface: const Size(360, 800),
        status: RecordingStatus.failed,
        onRecordNew: () {},
      );
      expect(tester.takeException(), isNull);
      final Finder bar = find.byKey(CaptureDetailPanel.barKey);
      for (final String label in <String>[
        'Retry',
        'Record',
        'Actions',
        'Mark done',
      ]) {
        final Finder text = find.descendant(of: bar, matching: find.text(label));
        expect(text, findsOneWidget, reason: label);
        // One line each: a label that wraps or clips is taller than its font.
        expect(tester.getSize(text).height, lessThan(24), reason: label);
        // And not cut off sideways: a faded label paints an overflow shader.
        expect(
          tester.renderObject<RenderParagraph>(text).debugHasOverflowShader,
          isFalse,
          reason: label,
        );
        expect(
          tester.getRect(text).right,
          lessThanOrEqualTo(tester.getRect(bar).right),
          reason: label,
        );
      }
    });

    testWidgets('a wide stored inspector never squeezes the text', (
      WidgetTester tester,
    ) async {
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[makeRecording(id: 'narrow', transcript: body)],
      );
      tester.view.physicalSize = const Size(1000, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        hostTab(
          () => Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 740,
              height: 800,
              child: CaptureDetailPanel(
                controller: controller,
                recording: controller.recordings.single,
                projectName: null,
                showMetaColumn: false,
                onEdit: () {},
                onToggleProcessed: () {},
                // The widest a user can drag it.
                detailMetaWidth: 480,
              ),
            ),
          ),
          listenable: controller,
        ),
      );
      await tester.pump();

      final Finder inspector = find.byKey(CaptureDetailPanel.inspectorKey);
      expect(inspector, findsOneWidget);
      expect(tester.getSize(inspector).width, lessThanOrEqualTo(740 - 420));
    });

    testWidgets('a wide desktop puts progress and actions in an inspector', (
      WidgetTester tester,
    ) async {
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'desk',
            title: 'Kitchen rebuild',
            category: CaptureCategory.task,
            summary: 'Chase the worktop.',
            tags: const <String>['kitchen'],
            transcript: body,
          ),
        ],
      );
      await pumpQueue(tester, controller, surface: const Size(1800, 1000));
      await tester.pumpAndSettle();

      final Finder inspector = find.byKey(CaptureDetailPanel.inspectorKey);
      expect(inspector, findsOneWidget);
      Finder inInspector(Finder f) =>
          find.descendant(of: inspector, matching: f);
      expect(inInspector(find.text('Progress')), findsOneWidget);
      final Finder card = find.byKey(NoteProgressCard.cardKey);
      Finder inCard(Finder f) => find.descendant(of: card, matching: f);
      expect(inCard(find.text('Saved')), findsOneWidget);
      expect(inCard(find.text('Enriched')), findsOneWidget);
      expect(inCard(find.text('Waiting for you')), findsOneWidget);
      expect(inInspector(find.text('Enrich again')), findsOneWidget);
      expect(inInspector(find.text('Schedule')), findsOneWidget);
      // One Mark done on screen: the action row above the text is gone.
      expect(inPanel(find.text('Mark done')), findsOneWidget);
      // The inspector sits to the right of the text.
      expect(
        tester.getRect(inspector).left,
        greaterThan(tester.getRect(inPanel(find.text(body))).right),
      );

      await tester.tap(inInspector(find.text('Mark done')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(controller.recordings.single.isProcessedByUser, isTrue);
    });
  });

  group('note inspector at a 1440 px window (#554)', () {
    // The queue tab alone, as it sits in a 1440 px window beside the nav
    // rail in its collapsed desktop default.
    const Size queueAt1440 = Size(1440 - 64, 900);

    Finder listHandle() => find.byWidgetPredicate(
          (Widget w) =>
              w is PaneResizeHandle && w.semanticLabel == 'Resize capture list',
        );

    testWidgets('the list gives way so the inspector shows', (
      WidgetTester tester,
    ) async {
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[makeRecording(id: 'desk', title: 'Kitchen rebuild')],
      );
      await pumpQueue(
        tester,
        controller,
        surface: queueAt1440,
        splitRatio: 0.49,
      );
      await tester.pumpAndSettle();

      expect(find.byKey(CaptureDetailPanel.inspectorKey), findsOneWidget);
      expect(tester.getRect(listHandle()).left, greaterThanOrEqualTo(360));
    });

    testWidgets('a list already narrower than the cap keeps its split', (
      WidgetTester tester,
    ) async {
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[makeRecording(id: 'desk', title: 'Kitchen rebuild')],
      );
      await pumpQueue(
        tester,
        controller,
        surface: queueAt1440,
        splitRatio: 0.30,
      );
      await tester.pumpAndSettle();

      expect(find.byKey(CaptureDetailPanel.inspectorKey), findsOneWidget);
      expect(
        tester.getRect(listHandle()).left,
        moreOrLessEquals(queueAt1440.width * 0.30, epsilon: 1),
      );
    });
  });

  group('inline edit in the open capture', () {
    Future<RecordingsController> openOnPhone(WidgetTester tester) async {
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'inline',
            title: 'Kitchen rebuild',
            summary: 'Chase the worktop.',
            transcript: 'Ring the joiner about the worktop.',
          ),
        ],
      );
      await pumpQueue(tester, controller, surface: const Size(393, 852));
      await tester.tap(find.text('Kitchen rebuild'));
      await tester.pumpAndSettle();
      return controller;
    }

    Finder inPanel(Finder matching) =>
        find.descendant(of: find.byType(CaptureDetailPanel), matching: matching);

    Future<void> settleWrite(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }

    testWidgets('a clicked title becomes a field and saves on blur', (
      WidgetTester tester,
    ) async {
      final RecordingsController controller = await openOnPhone(tester);

      await tester.tap(inPanel(find.text('Kitchen rebuild')));
      await tester.pump();
      await tester.pump();
      final Finder field = inPanel(find.byType(TextField));
      expect(field, findsOneWidget);
      await tester.enterText(field, 'Bathroom rebuild');
      expect(controller.recordings.single.title, 'Kitchen rebuild');

      // A click anywhere outside the field is the blur that writes it. The
      // transcript's label sits under the title on a phone (#451).
      await tester.tap(inPanel(find.textContaining('TRANSCRIPT')));
      await tester.pump();
      await settleWrite(tester);

      expect(inPanel(find.byType(TextField)), findsNothing);
      expect(controller.recordings.single.title, 'Bathroom rebuild');
      expect(inPanel(find.text('Bathroom rebuild')), findsOneWidget);
    });

    testWidgets('Escape abandons the pending edit', (
      WidgetTester tester,
    ) async {
      final RecordingsController controller = await openOnPhone(tester);

      // The summary is folded under DETAILS on a phone (#451).
      await tester.tap(find.byKey(CaptureDetailPanel.detailsToggleKey));
      await tester.pumpAndSettle();
      await tester.ensureVisible(inPanel(find.text('Chase the worktop.')));
      await tester.pump();
      await tester.tap(inPanel(find.text('Chase the worktop.')));
      await tester.pump();
      await tester.pump();
      await tester.enterText(inPanel(find.byType(TextField)), 'Not this');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await settleWrite(tester);

      expect(inPanel(find.byType(TextField)), findsNothing);
      expect(controller.recordings.single.summary, 'Chase the worktop.');
    });

    testWidgets('an emptied transcript is refused and put back', (
      WidgetTester tester,
    ) async {
      final RecordingsController controller = await openOnPhone(tester);

      await tester.tap(
        inPanel(find.text('Ring the joiner about the worktop.')),
      );
      await tester.pump();
      await tester.pump();
      await tester.enterText(inPanel(find.byType(TextField)), '   ');
      await tester.tap(inPanel(find.textContaining('TRANSCRIPT')));
      await tester.pump();
      await settleWrite(tester);

      expect(
        controller.recordings.single.transcript,
        'Ring the joiner about the worktop.',
      );
      expect(find.textContaining('cannot be empty'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  testWidgets('a phone row marks done from its check without opening', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'tick', title: 'Call the joiner', transcript: 'x'),
      ],
    );
    await pumpQueue(tester, controller, surface: const Size(393, 852));

    // The check is its own 44 px target, not part of the row's tap.
    expect(
      tester.getSize(find.bySemanticsLabel('Mark capture done')),
      const Size(44, 44),
    );
    await tester.tap(find.bySemanticsLabel('Mark capture done'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    expect(controller.recordings.single.isProcessedByUser, isTrue);
    // Checked, not opened.
    expect(find.byType(CaptureDetailPanel), findsNothing);
    // Let the done-feedback timer run out before the test ends.
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('a phone detail page swipes to the neighbouring capture', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'a', title: 'Alpha', transcript: 'alpha body'),
        makeRecording(id: 'b', title: 'Bravo', transcript: 'bravo body'),
        makeRecording(id: 'c', title: 'Charlie', transcript: 'charlie body'),
      ],
    );
    await pumpQueue(tester, controller, surface: const Size(393, 852));

    // The queue's own order, read off the screen, is the order a swipe walks.
    final List<String> order = <String>['Alpha', 'Bravo', 'Charlie']
      ..sort(
        (String x, String y) => tester
            .getTopLeft(find.text(x))
            .dy
            .compareTo(tester.getTopLeft(find.text(y)).dy),
      );
    Finder inPanel(String text) => find.descendant(
      of: find.byType(CaptureDetailPanel),
      matching: find.text(text),
    );

    await tester.tap(find.text(order[1]));
    await tester.pumpAndSettle();
    expect(inPanel(order[1]), findsOneWidget);

    // Left goes down the list.
    await tester.fling(
      find.byType(CaptureDetailPanel),
      const Offset(-300, 0),
      1000,
    );
    await tester.pumpAndSettle();
    expect(inPanel(order[2]), findsOneWidget);
    expect(inPanel(order[1]), findsNothing);

    // Past the last capture there is nowhere to go, and nothing changes.
    await tester.fling(
      find.byType(CaptureDetailPanel),
      const Offset(-300, 0),
      1000,
    );
    await tester.pumpAndSettle();
    expect(inPanel(order[2]), findsOneWidget);

    // Right goes back up, past where the page was opened.
    for (int i = 0; i < 2; i++) {
      await tester.fling(
        find.byType(CaptureDetailPanel),
        const Offset(300, 0),
        1000,
      );
      await tester.pumpAndSettle();
    }
    expect(inPanel(order[0]), findsOneWidget);
  });

  testWidgets('a phone detail page closes itself when its capture is deleted', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'gone', title: 'Short-lived', transcript: 'x'),
      ],
    );
    await pumpQueue(tester, controller, surface: const Size(393, 852));
    await tester.tap(find.text('Short-lived'));
    await tester.pumpAndSettle();
    expect(find.byType(CaptureDetailPanel), findsOneWidget);

    await tester.runAsync(() => controller.deleteRecording('gone'));
    await tester.pumpAndSettle();

    expect(find.byType(CaptureDetailPanel), findsNothing);
    expect(find.text('Nothing captured yet.'), findsOneWidget);
  });

  testWidgets('the focus view reads the text before summary and tags (#451)', (
    WidgetTester tester,
  ) async {
    const String body = 'Ring the joiner about the worktop before Friday.';
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'dialog',
          title: 'Kitchen rebuild',
          summary: 'Chase the worktop.',
          tags: const <String>['kitchen'],
          transcript: body,
        ),
      ],
    );
    await pumpFocusView(tester, controller, 'dialog');

    final double textTop = tester.getRect(inFocusView(find.text(body))).top;
    expect(
      textTop,
      lessThan(
        tester.getRect(inFocusView(find.textContaining('Chase the worktop.'))).top,
      ),
    );
    expect(
      textTop,
      lessThan(tester.getRect(inFocusView(find.text('#kitchen'))).top),
    );
  });

  testWidgets('the focus view renders the capture as markdown', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'markdown',
          title: 'Standup',
          transcript:
              '## Plan\n\n'
              '- call the joiner\n'
              '- **order** the worktop\n',
        ),
      ],
    );
    await pumpFocusView(tester, controller, 'markdown');

    // The markers are consumed rather than printed: a heading is a heading and
    // a bullet is a bullet.
    expect(inFocusView(find.text('Plan')), findsOneWidget);
    expect(inFocusView(find.textContaining('## Plan')), findsNothing);
    expect(inFocusView(find.text('call the joiner')), findsOneWidget);
    expect(inFocusView(find.textContaining('**order**')), findsNothing);
  });

  testWidgets('the focus view follows the capture while it is open', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'live',
          title: 'Standup',
          transcript: 'Ring the joiner.',
        ),
      ],
    );
    await pumpFocusView(tester, controller, 'live');
    expect(inFocusView(find.text('Ring the joiner.')), findsOneWidget);

    // A snapshot-based modal would still be showing the old text here.
    await controller.editTranscript('live', 'Ring the joiner about the sink.');
    await tester.pumpAndSettle();

    expect(
      inFocusView(find.text('Ring the joiner about the sink.')),
      findsOneWidget,
    );
  });

  testWidgets('the card keeps its explicit focus-view button', (
    WidgetTester tester,
  ) async {
    bool opened = false;
    await tester.pumpWidget(
      hostTab(
        () => RecordingCard(
          recording: makeRecording(
            id: 'explicit',
            transcript: 'Line one.\nLine two.\nLine three.\nLine four.',
          ),
          isPlaying: false,
          onTogglePlay: () {},
          onOpen: () {},
          onRetry: () {},
          onEnrich: () {},
          onEdit: () {},
          onToggleProcessed: () {},
          onRoute: () {},
          onHandoff: () {},
          onOpenFocus: () => opened = true,
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Focus view'));
    await tester.pump();

    expect(opened, isTrue);
  });

  testWidgets('a card with nowhere to open stays inert', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      hostTab(
        () => RecordingCard(
          recording: makeRecording(
            id: 'inert',
            transcript: 'Line one.\nLine two.\nLine three.\nLine four.',
          ),
          isPlaying: false,
          onTogglePlay: () {},
          onOpen: () {},
          onRetry: () {},
          onEnrich: () {},
          onEdit: () {},
          onToggleProcessed: () {},
          onRoute: () {},
          onHandoff: () {},
        ),
      ),
    );
    await tester.pump();

    // A button that could only ever do nothing is worse than no button — the
    // same rule `canRoute` follows.
    expect(find.byTooltip('Focus view'), findsNothing);
  });

  testWidgets('the palette stays live inside the focus view', (
    WidgetTester tester,
  ) async {
    // `Console`'s colours are mutable globals, so anything painting them must
    // not be `const` — a const subtree keeps the old theme after a swap. This
    // asserts the view builds under both, which is the cheapest guard the
    // suite can carry for it.
    for (final ConsolePalette palette in <ConsolePalette>[
      ConsolePalette.dark,
      ConsolePalette.light,
    ]) {
      Console.activate(palette);
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(id: 'theme', title: 'Standup', transcript: 'Body.'),
        ],
      );
      await pumpFocusView(tester, controller, 'theme');
      expect(find.byType(Dialog), findsOneWidget);
      await tester.tap(find.text('CLOSE'));
      await tester.pumpAndSettle();
    }
    Console.activate(ConsolePalette.dark);
  });

  testWidgets('the card excerpt shows the text without its markers', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'excerpt',
          title: 'Standup',
          transcript: '## Plan\n\n- call the **joiner**\n',
        ),
      ],
    );
    await pumpQueue(tester, controller);

    // The card cannot render markdown — three lines at one size — but it can
    // stop printing the markup at the reader.
    expect(find.text('Plan\ncall the joiner'), findsOneWidget);
    expect(find.textContaining('## Plan'), findsNothing);
  });

  testWidgets('Enter opens the keyboard-selected row, but not while typing', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'typed', title: 'Standup', transcript: 'Body.'),
      ],
    );
    await pumpQueue(tester, controller);

    // Nothing is selected when the tab opens — a selection the user did not
    // ask for would make the first key press act on a guessed capture.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.byType(RecordingEditor), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(RecordingEditor), findsOneWidget);

    await tester.tap(find.text('DONE'));
    await tester.pumpAndSettle();
    expect(find.byType(RecordingEditor), findsNothing);

    // The row is still selected, so this is the same key that just opened it —
    // only the focus has moved into the search box, which is what has to
    // swallow it.
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'stand');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(find.byType(RecordingEditor), findsNothing);
  });

  testWidgets('the focus view renders source image preview for image captures', (
    WidgetTester tester,
  ) async {
    final File imageFile = File('${appDir.path}/test_image.png')
      ..writeAsBytesSync(<int>[1, 2, 3]);
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'img_test',
          title: 'Whiteboard sketch',
          transcript: 'OCR extracted text from image.',
          type: CaptureType.image,
          filePath: imageFile.path,
        ),
      ],
    );
    await pumpFocusView(tester, controller, 'img_test');

    expect(inFocusView(find.text('SOURCE IMAGE')), findsOneWidget);
    // 2 images in dialog: 38px header thumbnail + full body preview
    expect(inFocusView(find.byType(Image)), findsNWidgets(2));
  });

  testWidgets('the focus view does not render source image section for audio captures', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'audio_test',
          title: 'Voice memo',
          transcript: 'Spoken thought transcribed.',
          type: CaptureType.audioRecording,
        ),
      ],
    );
    await pumpFocusView(tester, controller, 'audio_test');

    expect(inFocusView(find.text('SOURCE IMAGE')), findsNothing);
    expect(inFocusView(find.byType(Image)), findsNothing);
  });

  testWidgets(
    'the focus view renders audio playback bar with scrub slider and speed toggle for audio captures',
    (WidgetTester tester) async {
      final File audioFile = File('${appDir.path}/test_audio.m4a')
        ..writeAsBytesSync(<int>[1, 2, 3]);
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'audio_playback_test',
            title: 'Voice memo',
            transcript: 'Audio transcript',
            type: CaptureType.audioRecording,
            filePath: audioFile.path,
            durationMs: 45000,
          ),
        ],
      );
      await pumpFocusView(tester, controller, 'audio_playback_test');

      expect(inFocusView(find.text('AUDIO PLAYBACK')), findsOneWidget);
      expect(inFocusView(find.byType(AudioWaveformVisualizer)), findsOneWidget);
      expect(inFocusView(find.text('00:00 / 00:45')), findsOneWidget);
      expect(inFocusView(find.text('1x')), findsOneWidget);

      // Tap speed toggle to cycle speed
      await tester.tap(inFocusView(find.text('1x')));
      await tester.pump();
      expect(inFocusView(find.text('1.25x')), findsOneWidget);
      expect(controller.playbackSpeed, 1.25);

      await tester.tap(inFocusView(find.text('1.25x')));
      await tester.pump();
      expect(inFocusView(find.text('1.5x')), findsOneWidget);
      expect(controller.playbackSpeed, 1.5);
    },
  );

  testWidgets(
    'the focus view renders vault sync status badge and triggers manual sync',
    (WidgetTester tester) async {
      final _FakeTestVault vault = _FakeTestVault();
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        noteVault: vault,
        seed: <Recording>[
          makeRecording(
            id: 'vault_sync_test',
            title: 'Vault Note',
            transcript: 'Ready for obsidian vault.',
            type: CaptureType.text,
          ),
        ],
      );

      // 1. Initial state: not mirrored yet -> VAULT PENDING
      await pumpFocusView(tester, controller, 'vault_sync_test');
      await tester.pumpAndSettle();

      expect(inFocusView(find.text('VAULT PENDING')), findsOneWidget);
      expect(inFocusView(find.byIcon(Icons.folder_shared_outlined)), findsOneWidget);

      // 2. Tap sync button -> triggers retryVaultMirror and shows SnackBar
      await tester.tap(inFocusView(find.byIcon(Icons.folder_shared_outlined)));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(vault.mirroredIds, contains('vault_sync_test'));
      expect(find.text('Mirrored note to vault'), findsOneWidget);

      // 3. The focus view updates live to show VAULT SYNCED
      expect(inFocusView(find.text('VAULT SYNCED')), findsOneWidget);
    },
  );
}

class _FakeTestVault implements NoteVault {
  final Set<String> mirroredIds = <String>{};

  @override
  bool get isConfigured => true;

  @override
  Future<VaultWrite> mirror(VaultNote note) async {
    mirroredIds.add(note.id);
    return const VaultWrite(outcome: VaultOutcome.created);
  }

  @override
  Future<int> countMirrored(Iterable<String> captureIds) async {
    return captureIds.where(mirroredIds.contains).length;
  }

  @override
  Future<bool> hasNote(String captureId) async {
    return mirroredIds.contains(captureId);
  }
}
