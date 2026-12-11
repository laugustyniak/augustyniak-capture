import 'dart:io';

import 'package:augustyniak_capture/features/recordings/domain/capture_router.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/route_record.dart';
import 'package:augustyniak_capture/features/recordings/domain/suggested_route.dart';
import 'package:augustyniak_capture/features/recordings/presentation/capture_focus_view.dart';
import 'package:augustyniak_capture/features/recordings/presentation/capture_result_header.dart';
import 'package:augustyniak_capture/features/recordings/presentation/queue_tab.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recording_card.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/harness.dart';

class _HermesRouter implements CaptureRouter {
  @override
  bool canRoute(String? projectId) => true;
  @override
  RouteKind? resolvedKind(RoutedCapture capture) => RouteKind.hermes;
  @override
  Future<RouteRecord> route(RoutedCapture capture) =>
      throw UnimplementedError();
}

RouteRecord _route({
  RouteKind kind = RouteKind.hermes,
  CommandState state = CommandState.submitted,
  String? summary,
}) => RouteRecord(
  at: DateTime.utc(2026, 12, 11, 9),
  kind: kind,
  target: kind == RouteKind.hermes
      ? 'hermes · default · t_00000001'
      : 'studio · capture · plan-01',
  outcome: RouteOutcome(
    briefId: 't_00000001',
    state: state,
    checkedAt: DateTime.utc(2026, 12, 11, 9, 30),
    summary: summary,
  ),
);

void main() {
  late Directory appDir;
  setUp(() => appDir = Directory.systemTemp.createTempSync('hermes_ui_'));
  tearDown(() => appDir.deleteSync(recursive: true));

  const String waiting = 'READY · waiting for Hermes';

  Future<void> pumpCard(
    WidgetTester tester,
    Recording recording, {
    SuggestedRouteAction? suggestion,
    List<RouteOutcome>? opened,
  }) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      hostTab(
        () => RecordingCard(
          recording: recording,
          projectName: 'Acme',
          isPlaying: false,
          isEnriching: false,
          onTogglePlay: () {},
          onOpen: () {},
          onRetry: () {},
          onEnrich: () {},
          onEdit: () {},
          onToggleProcessed: () {},
          onRoute: () {},
          onHandoff: () {},
          suggestedRoute: suggestion,
          onConfirmSuggestedRoute: suggestion == null ? null : () {},
          onDismissSuggestedRoute: suggestion == null ? null : () {},
          // A host that could open anything: only the kind may stop it.
          onOpenOutcome: opened?.add,
          canOpenOutcome: (RouteOutcome _) => true,
        ),
      ),
    );
    await tester.pump();
  }

  Recording seeded(RouteRecord route) => makeRecording(
    id: 'r1',
    title: 'Split the parser',
    transcript: 'Split the tokenizer out of the parser.',
    projectId: 'p1',
    isProcessedByUser: true,
    routes: <RouteRecord>[route],
  );

  group('the card', () {
    testWidgets('a submitted hermes task reads as waiting for Hermes', (
      WidgetTester tester,
    ) async {
      await pumpCard(tester, seeded(_route()));

      expect(find.textContaining(waiting), findsOneWidget);
      expect(find.textContaining('SUBMITTED'), findsNothing);
    });

    testWidgets('other hermes states keep the shared labels', (
      WidgetTester tester,
    ) async {
      await pumpCard(tester, seeded(_route(state: CommandState.inProgress)));

      expect(find.textContaining('IN PROGRESS'), findsOneWidget);
      expect(find.textContaining(waiting), findsNothing);
    });

    testWidgets('a Command submission still says SUBMITTED', (
      WidgetTester tester,
    ) async {
      await pumpCard(tester, seeded(_route(kind: RouteKind.command)));

      expect(find.textContaining('SUBMITTED'), findsOneWidget);
      expect(find.textContaining(waiting), findsNothing);
    });

    testWidgets('the agent summary is shown under the outcome', (
      WidgetTester tester,
    ) async {
      await pumpCard(
        tester,
        seeded(
          _route(
            state: CommandState.done,
            summary: 'Parser split, tests green',
          ),
        ),
      );

      expect(find.text('Parser split, tests green'), findsOneWidget);
    });

    testWidgets('no summary, no summary line', (WidgetTester tester) async {
      await pumpCard(tester, seeded(_route(state: CommandState.done)));

      expect(find.text('Parser split, tests green'), findsNothing);
    });

    testWidgets('Open is disabled for a hermes outcome, live for Command', (
      WidgetTester tester,
    ) async {
      final List<RouteOutcome> opened = <RouteOutcome>[];

      await pumpCard(tester, seeded(_route()), opened: opened);
      await tester.tap(find.textContaining(waiting));
      await tester.pump();
      expect(opened, isEmpty, reason: 'a Hermes task id is not a brief id');

      await pumpCard(
        tester,
        seeded(_route(kind: RouteKind.command)),
        opened: opened,
      );
      await tester.tap(find.textContaining('SUBMITTED'));
      await tester.pump();
      expect(opened, hasLength(1));
    });

    testWidgets('a suggestion that delivers to Hermes says so', (
      WidgetTester tester,
    ) async {
      await pumpCard(
        tester,
        makeRecording(id: 'r1', title: 'Wire it', projectId: 'p1'),
        suggestion: const SuggestedRouteAction(
          kind: SuggestedRouteKind.command,
          delivers: RouteKind.hermes,
        ),
      );

      expect(find.textContaining('SEND TO HERMES'), findsOneWidget);
      expect(find.textContaining('SEND TO COMMAND'), findsNothing);
    });

    testWidgets('a plain command suggestion still says Command', (
      WidgetTester tester,
    ) async {
      await pumpCard(
        tester,
        makeRecording(id: 'r1', title: 'Wire it', projectId: 'p1'),
        suggestion: const SuggestedRouteAction(
          kind: SuggestedRouteKind.command,
        ),
      );

      expect(find.textContaining('SEND TO COMMAND'), findsOneWidget);
    });
  });

  test('the result header words the Hermes destination', () {
    expect(
      CaptureResultHeader.routeLabelFor(
        const SuggestedRouteAction(
          kind: SuggestedRouteKind.command,
          delivers: RouteKind.hermes,
        ),
      ),
      'Send to Hermes',
    );
    expect(
      CaptureResultHeader.routeLabelFor(
        const SuggestedRouteAction(kind: SuggestedRouteKind.command),
      ),
      'Send to Command',
    );
  });

  testWidgets('a queue card for a hermes-resolved capture offers Hermes', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'r1',
          title: 'Wire it',
          transcript: 'Wire it up.',
          projectId: 'p1',
          suggestedRoute: const SuggestedRoute(
            kind: SuggestedRouteKind.command,
            ruleId: 'R10',
          ),
        ),
      ],
      captureRouter: _HermesRouter(),
    );
    await tester.pumpWidget(
      hostTab(() => QueueTab(controller: controller), listenable: controller),
    );
    await tester.pump();

    expect(find.textContaining('SEND TO HERMES'), findsOneWidget);
  });

  testWidgets('the desktop detail panel shows the outcome and the summary', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'r1',
          title: 'Split the parser',
          transcript: 'Split the tokenizer out of the parser.',
          projectId: 'p1',
          // Open on purpose: a closed capture leaves the default queue and
          // takes the detail panel with it.
          routes: <RouteRecord>[
            _route(summary: 'Waiting on the dispatcher to claim it'),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      hostTab(() => QueueTab(controller: controller), listenable: controller),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final Finder panel = find.byType(CaptureDetailPanel);
    expect(panel, findsOneWidget);
    expect(
      find.descendant(of: panel, matching: find.textContaining(waiting)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: panel,
        matching: find.text('Waiting on the dispatcher to claim it'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('the desktop panel words a Hermes suggestion as Send to Hermes', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'r1',
          title: 'Wire it',
          transcript: 'Wire it up.',
          projectId: 'p1',
          suggestedRoute: const SuggestedRoute(
            kind: SuggestedRouteKind.command,
            ruleId: 'R10',
          ),
        ),
      ],
      captureRouter: _HermesRouter(),
    );
    await tester.pumpWidget(
      hostTab(() => QueueTab(controller: controller), listenable: controller),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      find.descendant(
        of: find.byType(CaptureDetailPanel),
        matching: find.textContaining('Send to Hermes', findRichText: true),
      ),
      findsWidgets,
    );
  });
}
