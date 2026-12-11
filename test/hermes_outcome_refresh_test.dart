import 'dart:io';

import 'package:augustyniak_capture/features/command/domain/outcome_review.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_router.dart';
import 'package:augustyniak_capture/features/recordings/domain/hermes_status_client.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/route_record.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

/// Answers `status(taskId)` from a handler, and counts the questions.
class _StatusClient implements HermesStatusClient {
  _StatusClient(this.handler);

  Future<HermesTaskStatus> Function(String taskId) handler;
  final List<String> calls = <String>[];

  @override
  Future<HermesTaskStatus> status(String taskId) {
    calls.add(taskId);
    return handler(taskId);
  }
}

class _Notifier implements OutcomeNotifier {
  final List<OutcomeAnnouncement> shown = <OutcomeAnnouncement>[];

  @override
  Future<bool> notify(OutcomeAnnouncement announcement) async {
    shown.add(announcement);
    return true;
  }
}

/// Delivers a second Hermes task, so a test can append a route while a status
/// request for the first one is still in flight.
class _SecondTaskRouter implements CaptureRouter {
  @override
  bool canRoute(String? projectId) => true;

  @override
  RouteKind? resolvedKind(RoutedCapture capture) => RouteKind.hermes;

  @override
  Future<RouteRecord> route(RoutedCapture capture) async => RouteRecord(
    at: DateTime.utc(2026, 12, 11, 12),
    kind: RouteKind.hermes,
    target: 'hermes · default · t_2',
    outcome: RouteOutcome(
      briefId: 't_2',
      state: CommandState.submitted,
      checkedAt: DateTime.utc(2026, 12, 11, 12),
    ),
  );
}

final DateTime _then = DateTime.utc(2026, 12, 11, 9);

RouteRecord _route(
  CommandState state, {
  RouteKind kind = RouteKind.hermes,
  String briefId = 't_1',
  String? summary,
}) => RouteRecord(
  at: _then,
  kind: kind,
  target: 'hermes · default · $briefId',
  outcome: RouteOutcome(
    briefId: briefId,
    state: state,
    checkedAt: _then,
    summary: summary,
  ),
);

void main() {
  late Directory appDir;

  setUp(() => appDir = Directory.systemTemp.createTempSync('hermes_refresh_'));
  tearDown(() => appDir.deleteSync(recursive: true));

  Future<RecordingsController> build(
    RouteRecord route, {
    HermesStatusClient client = const DisabledHermesStatusClient(),
    OutcomeNotifier notifier = const NoopOutcomeNotifier(),
    CaptureRouter router = const DisabledCaptureRouter(),
  }) async {
    final RecordingsController controller = RecordingsController(
      repository: FakeRecordingsRepository(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'r1',
            projectId: 'p1',
            isProcessedByUser: true,
            routes: <RouteRecord>[route],
          ),
        ],
      ),
      transcriptionService: const DisabledTranscriptionService(),
      recorder: FakeRecorder(),
      player: FakePlayer(),
      captureRouter: router,
      hermesStatusClient: client,
      outcomeNotifier: notifier,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    return controller;
  }

  RouteOutcome outcomeOf(RecordingsController c) =>
      c.recordings.single.routes.last.outcome!;

  test('a refresh writes the new state and the summary', () async {
    final _StatusClient client = _StatusClient(
      (String _) async => const HermesTaskStatus(
        state: CommandState.inProgress,
        summary: 'Splitting the parser',
      ),
    );
    final RecordingsController c = await build(
      _route(CommandState.submitted),
      client: client,
    );

    expect(await c.refreshCommandOutcomes(), 1);

    expect(client.calls, <String>['t_1']);
    expect(outcomeOf(c).state, CommandState.inProgress);
    expect(outcomeOf(c).summary, 'Splitting the parser');
    expect(outcomeOf(c).briefId, 't_1');
    expect(outcomeOf(c).checkedAt.isAfter(_then), isTrue);
  });

  test(
    'an unreachable Hermes keeps the last outcome and its checkedAt',
    () async {
      final RecordingsController c = await build(
        _route(CommandState.inProgress, summary: 'Splitting the parser'),
        client: _StatusClient((String _) async => throw Exception('db locked')),
      );

      expect(await c.refreshCommandOutcomes(), 0);

      expect(outcomeOf(c).state, CommandState.inProgress);
      expect(outcomeOf(c).summary, 'Splitting the parser');
      expect(outcomeOf(c).checkedAt, _then);
      expect(c.error, isNull);
    },
  );

  test('a status this build cannot read keeps the state it had', () async {
    final RecordingsController c = await build(
      _route(CommandState.inProgress, summary: 'Known'),
      client: _StatusClient(
        (String _) async => const HermesTaskStatus(state: null, summary: null),
      ),
    );

    await c.refreshCommandOutcomes();

    expect(outcomeOf(c).state, CommandState.inProgress);
    // An absent summary does not blank one already known.
    expect(outcomeOf(c).summary, 'Known');
  });

  test('a done task is announced once and never asked about again', () async {
    final _Notifier notifier = _Notifier();
    final _StatusClient client = _StatusClient(
      (String _) async => const HermesTaskStatus(
        state: CommandState.done,
        summary: 'Quietly acquired the competitor',
      ),
    );
    final RecordingsController c = await build(
      _route(CommandState.inProgress),
      client: client,
      notifier: notifier,
    );

    expect(await c.refreshCommandOutcomes(), 1);
    await c.waitForOutcomeAnnouncements();
    expect(await c.refreshCommandOutcomes(), 0);
    await c.waitForOutcomeAnnouncements();

    expect(notifier.shown, hasLength(1));
    expect(notifier.shown.single.state, CommandState.done);
    // What the agent wrote is shown on the card; it is not read out or put in
    // a notification.
    expect(notifier.shown.single.summary, isNot(contains('competitor')));
    expect(client.calls, hasLength(1), reason: 'done is terminal: skipped');
  });

  test('a route that is already done is skipped without a request', () async {
    final _StatusClient client = _StatusClient(
      (String _) async =>
          const HermesTaskStatus(state: CommandState.blocked, summary: null),
    );
    final RecordingsController c = await build(
      _route(CommandState.done),
      client: client,
    );

    expect(await c.refreshCommandOutcomes(), 0);

    expect(client.calls, isEmpty);
    expect(outcomeOf(c).state, CommandState.done);
  });

  test('a task Hermes no longer has is abandoned, not retried', () async {
    final _StatusClient client = _StatusClient(
      (String id) async => throw HermesTaskGoneException(id),
    );
    final RecordingsController c = await build(
      _route(CommandState.submitted),
      client: client,
    );

    expect(await c.refreshCommandOutcomes(), 0);
    expect(await c.refreshCommandOutcomes(), 0);

    expect(client.calls, hasLength(1));
    expect(outcomeOf(c).state, CommandState.submitted);
    expect(outcomeOf(c).checkedAt, _then);
  });

  test('a result lands only on the route it was asked about', () async {
    final _Notifier notifier = _Notifier();
    late final RecordingsController c;
    final _StatusClient client = _StatusClient((String _) async {
      // While the status of t_1 is pending, the capture is routed again.
      await c.route('r1');
      return const HermesTaskStatus(state: CommandState.done, summary: 'old');
    });
    c = await build(
      _route(CommandState.submitted),
      client: client,
      notifier: notifier,
      router: _SecondTaskRouter(),
    );

    await c.refreshCommandOutcomes();
    await c.waitForOutcomeAnnouncements();

    final List<RouteRecord> routes = c.recordings.single.routes;
    expect(routes, hasLength(2));
    expect(routes.last.outcome!.briefId, 't_2');
    expect(routes.last.outcome!.state, CommandState.submitted);
    expect(routes.last.outcome!.summary, isNull);
    expect(notifier.shown, isEmpty);
  });

  test('a Command route is never put to the Hermes client', () async {
    final _StatusClient client = _StatusClient(
      (String _) async =>
          const HermesTaskStatus(state: CommandState.done, summary: null),
    );
    final RecordingsController c = await build(
      _route(CommandState.submitted, kind: RouteKind.command, briefId: 'b-1'),
      client: client,
    );

    await c.refreshCommandOutcomes();

    expect(client.calls, isEmpty);
    expect(outcomeOf(c).state, CommandState.submitted);
  });

  test('with no Hermes client configured the outcome is left alone', () async {
    final RecordingsController c = await build(_route(CommandState.submitted));

    expect(await c.refreshCommandOutcomes(), 0);

    expect(outcomeOf(c).state, CommandState.submitted);
    expect(outcomeOf(c).checkedAt, _then);
    expect(c.error, isNull);
  });
}
