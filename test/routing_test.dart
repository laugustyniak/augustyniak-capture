import 'dart:io';

import 'package:augustyniak_capture/features/momentum/domain/closure_event.dart';
import 'package:augustyniak_capture/features/projects/data/executable_resolver.dart';
import 'package:augustyniak_capture/features/projects/data/process_runner.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/data/hermes_router.dart';
import 'package:augustyniak_capture/features/recordings/data/project_inbox_router.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_router.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/route_record.dart';
import 'package:augustyniak_capture/features/recordings/domain/suggested_route.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

/// Fails every delivery, to prove that a capture whose routing threw is left
/// exactly as it was rather than closed on a promise nothing kept.
/// Plays the `hermes` CLI: `create` answers a task id, or fails when told to.
class _HermesRunner implements ProcessRunner {
  _HermesRunner({this.fail = false});

  final bool fail;
  final List<List<String>> calls = <List<String>>[];

  @override
  Future<CommandResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) async {
    calls.add(List<String>.of(arguments));
    if (fail) {
      return const CommandResult(
        exitCode: 1,
        stdout: '',
        stderr: 'kanban unavailable',
      );
    }
    return const CommandResult(
      exitCode: 0,
      stdout: '{"id":"t_00000001"}',
      stderr: '',
    );
  }
}

class _Hermes implements ExecutableResolver {
  const _Hermes();

  @override
  Future<String?> resolve(String name) async => '/opt/fake/bin/$name';
}

class _Closures implements ClosureLog {
  final List<ClosureEvent> appended = <ClosureEvent>[];

  @override
  Future<List<ClosureEvent>> load() async => const <ClosureEvent>[];

  @override
  Future<void> append(ClosureEvent event) async => appended.add(event);
}

class _FailingRouter implements CaptureRouter {
  const _FailingRouter();

  @override
  bool canRoute(String? projectId) => true;

  @override
  RouteKind? resolvedKind(RoutedCapture capture) => RouteKind.file;

  @override
  Future<RouteRecord> route(RoutedCapture capture) async {
    throw const FileSystemException('repo is gone');
  }
}

void main() {
  late Directory appDir;
  late Directory repo;

  setUp(() {
    appDir = Directory.systemTemp.createTempSync('augustyniak-routing-app-');
    repo = Directory.systemTemp.createTempSync('augustyniak-routing-repo-');
  });

  tearDown(() {
    appDir.deleteSync(recursive: true);
    if (repo.existsSync()) repo.deleteSync(recursive: true);
  });

  ProjectInboxRouter routerFor(Directory target) {
    final Project project = Project(
      id: 'p1',
      name: 'Acme',
      repoPath: target.path,
    );
    return ProjectInboxRouter(
      projectById: (String id) => id == 'p1' ? project : null,
    );
  }

  test('routing writes the capture into the project inbox and closes it', () async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'r1',
          projectId: 'p1',
          title: 'Ship the light theme',
          transcript: 'implement every part of the light theme',
          summary: 'Light theme work.',
          category: CaptureCategory.agentTask,
          tags: const <String>['ui'],
        ),
      ],
      captureRouter: routerFor(repo),
    );

    await controller.route('r1');

    final File inbox = File('${repo.path}${Platform.pathSeparator}inbox.md');
    final String written = await inbox.readAsString();
    expect(written, contains('## Ship the light theme'));
    expect(written, contains('agentTask'));
    expect(written, contains('#ui'));
    expect(written, contains('> Light theme work.'));
    expect(written, contains('implement every part of the light theme'));

    final Recording routed = controller.recordings.single;
    expect(routed.routes, hasLength(1));
    expect(routed.routes.single.kind, RouteKind.file);
    expect(routed.routes.single.target, 'inbox.md · Acme');
    // Closing the item is the consequence of routing it, not a second chore.
    // This is what lets the queue drain as a side effect of the work.
    expect(routed.isProcessedByUser, isTrue);
    expect(routed.processedAt, routed.routes.single.at);
  });

  test('an inbox entry for a screenshot names the image file', () async {
    final String image = '${appDir.path}${Platform.pathSeparator}shot.png';
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'shot',
          type: CaptureType.image,
          projectId: 'p1',
          title: 'Checkout error',
          transcript: 'Error 500 on /checkout',
          filePath: image,
        ),
      ],
      captureRouter: routerFor(repo),
    );

    await controller.route('shot');

    final String written = await File(
      '${repo.path}${Platform.pathSeparator}inbox.md',
    ).readAsString();
    expect(written, contains('Error 500 on /checkout'));
    expect(written, contains('Source: `$image`'));
  });

  test(
    'a symlinked inbox.md refuses the route and leaves its target alone',
    () async {
      final Directory outside = Directory.systemTemp.createTempSync('outside-');
      addTearDown(() => outside.deleteSync(recursive: true));
      final File victim = File('${outside.path}${Platform.pathSeparator}v.md')
        ..writeAsStringSync('untouched');
      Link('${repo.path}${Platform.pathSeparator}inbox.md')
          .createSync(victim.path);
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(id: 'r1', projectId: 'p1', title: 'Redirected'),
        ],
        captureRouter: routerFor(repo),
      );

      await controller.route('r1');

      expect(controller.error, contains('symbolic link'));
      expect(victim.readAsStringSync(), 'untouched');
      expect(controller.recordings.single.routes, isEmpty);
      expect(controller.recordings.single.isProcessedByUser, isFalse);
    },
    skip: Platform.isWindows,
  );

  test('a second delivery appends rather than replacing the first', () async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', title: 'Twice'),
      ],
      captureRouter: routerFor(repo),
    );

    await controller.route('r1');
    await controller.route('r1');

    // Both deliveries really happened and the second does not undo the first —
    // the file has two entries, so the history must have two rows.
    expect(controller.recordings.single.routes, hasLength(2));
    final File inbox = File('${repo.path}${Platform.pathSeparator}inbox.md');
    expect('## Twice'.allMatches(await inbox.readAsString()), hasLength(2));
  });

  test('the inbox is appended to, never rewritten', () async {
    final File inbox = File('${repo.path}${Platform.pathSeparator}inbox.md');
    await inbox.writeAsString('# Inbox\n\nSomething the user wrote.\n');

    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', title: 'Appended'),
      ],
      captureRouter: routerFor(repo),
    );
    await controller.route('r1');

    // The destination file is not ours: the user edits it. Rewriting it from
    // memory is the exact shape that once destroyed the recordings index.
    final String written = await inbox.readAsString();
    expect(written, startsWith('# Inbox'));
    expect(written, contains('Something the user wrote.'));
    expect(written, contains('## Appended'));
  });

  test('a failed delivery leaves the capture open and unrouted', () async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[makeRecording(id: 'r1', projectId: 'p1')],
      captureRouter: const _FailingRouter(),
    );

    await controller.route('r1');

    // A capture ticked off as routed but never delivered is strictly worse than
    // one never routed: the first is invisible, the second is still in the
    // inbox where the user will see it again.
    final Recording item = controller.recordings.single;
    expect(item.routes, isEmpty);
    expect(item.isProcessedByUser, isFalse);
    expect(controller.error, isNotNull);
  });

  test('a capture with no project has nowhere to go', () async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[makeRecording(id: 'r1')],
      captureRouter: routerFor(repo),
    );

    expect(controller.canRoute(controller.recordings.single), isFalse);
  });

  test('a moved repository is named, not swallowed', () async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[makeRecording(id: 'r1', projectId: 'p1')],
      captureRouter: routerFor(repo),
    );
    repo.deleteSync(recursive: true);

    await controller.route('r1');

    // A moved checkout and an empty inbox are indistinguishable from the queue,
    // and only one of them is the user's problem to fix.
    expect(controller.error, contains('Project repository not found'));
    expect(controller.recordings.single.isProcessedByUser, isFalse);
  });
  group('Hermes (#537)', () {
    HermesRouter hermesFor(_HermesRunner runner) => HermesRouter(
      projectById: (String id) => id == 'p1'
          ? Project(
              id: 'p1',
              name: 'Acme',
              repoPath: repo.path,
              hermesProfile: 'default',
            )
          : null,
      runner: runner,
      executables: const _Hermes(),
      available: () => true,
    );

    test('a failed create sets the error and leaves the capture open',
        () async {
      final _HermesRunner runner = _HermesRunner(fail: true);
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'r1',
            projectId: 'p1',
            title: 'Ship it',
            category: CaptureCategory.agentTask,
          ),
        ],
        captureRouter: hermesFor(runner),
      );

      await controller.route('r1');

      expect(runner.calls, hasLength(1));
      expect(controller.error, contains('kanban unavailable'));
      final Recording item = controller.recordings.single;
      expect(item.routes, isEmpty);
      expect(item.isProcessedByUser, isFalse);
    });

    test('routing records a hermes delivery and closes the capture', () async {
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'r1',
            projectId: 'p1',
            title: 'Ship it',
            category: CaptureCategory.agentTask,
          ),
        ],
        captureRouter: hermesFor(_HermesRunner()),
      );

      await controller.route('r1');

      final Recording item = controller.recordings.single;
      expect(item.routes.single.kind, RouteKind.hermes);
      expect(item.routes.single.outcome?.briefId, 't_00000001');
      expect(item.isProcessedByUser, isTrue);
    });

    test('an untitled multiline capture reaches the CLI with its first line '
        'as the title', () async {
      final _HermesRunner runner = _HermesRunner();
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'r1',
            projectId: 'p1',
            transcript: 'Fix the flaky upload test\nthen rerun CI twice',
            category: CaptureCategory.agentTask,
          ),
        ],
        captureRouter: hermesFor(runner),
      );

      await controller.route('r1');

      expect(runner.calls.single[2], 'Fix the flaky upload test');
    });

    test('a hermes-resolved capture is offered as the command destination',
        () async {
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'r1',
            projectId: 'p1',
            category: CaptureCategory.agentTask,
            suggestedRoute: const SuggestedRoute(
              kind: SuggestedRouteKind.command,
              reason: 'an agent should do this',
              ruleId: 'R10',
            ),
          ),
        ],
        captureRouter: hermesFor(_HermesRunner()),
      );
      final Recording item = controller.recordings.single;

      expect(controller.availableRouteKinds(item), <SuggestedRouteKind>[
        SuggestedRouteKind.command,
      ]);
      final SuggestedRouteAction? action = controller.suggestedRouteAction(
        item,
      );
      expect(action, isNotNull);
      expect(action!.kind, SuggestedRouteKind.command);
      expect(action.delivers, RouteKind.hermes);
    });

    test('accepting the suggestion on a hermes route stamps its rule',
        () async {
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'r1',
            projectId: 'p1',
            category: CaptureCategory.agentTask,
            suggestedRoute: const SuggestedRoute(
              kind: SuggestedRouteKind.command,
              reason: 'an agent should do this',
              ruleId: 'R10',
            ),
          ),
        ],
        captureRouter: hermesFor(_HermesRunner()),
      );

      await controller.route('r1');

      final RouteRecord route = controller.recordings.single.routes.single;
      expect(route.kind, RouteKind.hermes);
      expect(route.decision?.ruleId, 'R10');
    });

    test('closing a hermes-routed capture counts as a handoff', () async {
      final _Closures closures = _Closures();
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'r1',
            projectId: 'p1',
            routes: <RouteRecord>[
              RouteRecord(
                at: DateTime.utc(2026, 12, 11),
                kind: RouteKind.hermes,
                target: 'hermes · default · t_00000001',
              ),
            ],
          ),
        ],
        closureLog: closures,
      );

      await controller.toggleProcessed('r1');

      expect(closures.appended.single.kind, ClosureKind.handoff);
    });
  });
}
