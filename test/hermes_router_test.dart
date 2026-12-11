import 'dart:convert';

import 'package:augustyniak_capture/features/projects/data/executable_resolver.dart';
import 'package:augustyniak_capture/features/projects/data/process_runner.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/data/hermes_cli_status_client.dart';
import 'package:augustyniak_capture/features/recordings/data/hermes_router.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_router.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/hermes_status_client.dart';
import 'package:augustyniak_capture/features/recordings/domain/route_record.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeResolver implements ExecutableResolver {
  const _FakeResolver({this.missing = const <String>{}});

  final Set<String> missing;

  @override
  Future<String?> resolve(String name) async =>
      missing.contains(name) ? null : '/opt/fake/bin/$name';
}

class _Call {
  const _Call(this.executable, this.arguments);

  final String executable;
  final List<String> arguments;
}

/// Answers `hermes kanban create` the way the live CLI does: a second create
/// with the same `--idempotency-key` returns the id the first one made, exit 0.
/// Stateful on purpose, so "the same capture twice yields one task" is a fact
/// about the argv the router sends and not about a canned reply.
class _FakeRunner implements ProcessRunner {
  _FakeRunner({
    this.exitCode = 0,
    this.stderr = '',
    this.createStdout,
    this.showStatus = 'ready',
    this.showSummary,
    this.showExitCode = 0,
    this.showStderr = '',
  });

  final int exitCode;
  final String stderr;

  /// Replaces the JSON `create` prints, to model a CLI that answers without an
  /// id.
  final String? createStdout;

  final String showStatus;
  final String? showSummary;
  final int showExitCode;
  final String showStderr;

  final List<_Call> calls = <_Call>[];
  final Map<String, String> _idsByKey = <String, String>{};

  List<_Call> verb(String name) =>
      calls.where((_Call c) => c.arguments[1] == name).toList();

  static String? keyOf(List<String> arguments) {
    const String prefix = '--idempotency-key=';
    for (final String argument in arguments) {
      if (argument.startsWith(prefix)) return argument.substring(prefix.length);
    }
    return null;
  }

  @override
  Future<CommandResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) async {
    calls.add(_Call(executable, List<String>.of(arguments)));
    if (arguments.first != 'kanban') {
      return const CommandResult(exitCode: 2, stdout: '', stderr: 'usage');
    }
    switch (arguments[1]) {
      case 'create':
        if (exitCode != 0) {
          return CommandResult(exitCode: exitCode, stdout: '', stderr: stderr);
        }
        final String key = keyOf(arguments) ?? 'no-key-${calls.length}';
        final String id = _idsByKey.putIfAbsent(
          key,
          () => 't_${(_idsByKey.length + 1).toString().padLeft(8, '0')}',
        );
        return CommandResult(
          exitCode: 0,
          stdout: createStdout ?? jsonEncode(<String, Object?>{'id': id}),
          stderr: '',
        );
      case 'show':
        if (showExitCode != 0) {
          return CommandResult(
            exitCode: showExitCode,
            stdout: '',
            stderr: showStderr,
          );
        }
        return CommandResult(
          exitCode: 0,
          stdout: jsonEncode(<String, Object?>{
            'task': <String, Object?>{'id': arguments[2], 'status': showStatus},
            'latest_summary': showSummary,
            'parents': <Object?>[],
            'children': <Object?>[],
            'comments': <Object?>[],
            'events': <Object?>[],
            'runs': <Object?>[],
          }),
          stderr: '',
        );
    }
    return const CommandResult(exitCode: 2, stdout: '', stderr: 'usage');
  }
}

Project _project({
  String? profile = 'default',
  String repoPath = '/work/acme',
  bool command = false,
}) => Project(
  id: 'p1',
  name: 'Acme',
  repoPath: repoPath,
  hermesProfile: profile,
  commandHost: command ? 'studio' : null,
  commandWorkspace: command ? 'capture' : null,
);

RoutedCapture _capture({
  String id = 'cap-1',
  String title = 'Resolved display name',
  String? rawTitle = 'Split the router',
  String body = 'Split the tokenizer out of the parser.',
  String? projectId = 'p1',
  CaptureCategory? category = CaptureCategory.agentTask,
}) => RoutedCapture(
  id: id,
  projectId: projectId,
  title: title,
  rawTitle: rawTitle,
  body: body,
  category: category,
  type: CaptureType.audioRecording,
  capturedAt: DateTime.utc(2026, 12, 11, 9),
);

HermesRouter _router(
  _FakeRunner runner, {
  Project? project,
  bool Function()? available,
  ExecutableResolver executables = const _FakeResolver(),
}) => HermesRouter(
  projectById: (String id) => id == 'p1' ? (project ?? _project()) : null,
  runner: runner,
  executables: executables,
  available: available ?? () => true,
);

void main() {
  group('canRoute answers from configuration', () {
    test('a Hermes-bound project routes only while Hermes is available', () {
      final _FakeRunner runner = _FakeRunner();
      expect(_router(runner).canRoute('p1'), isTrue);
      expect(_router(runner, available: () => false).canRoute('p1'), isFalse);
      expect(
        _router(runner, project: _project(profile: null)).canRoute('p1'),
        isFalse,
      );
      expect(
        _router(runner, project: _project(profile: '--x')).canRoute('p1'),
        isFalse,
      );
      expect(_router(runner).canRoute(null), isFalse);
      expect(_router(runner).canRoute('nope'), isFalse);
      // Not one process was started to answer any of those.
      expect(runner.calls, isEmpty);
    });

    test('flips to true once the availability resolver changes', () {
      bool available = false;
      final HermesRouter router = _router(
        _FakeRunner(),
        available: () => available,
      );
      expect(router.canRoute('p1'), isFalse);

      available = true;

      expect(router.canRoute('p1'), isTrue);
    });

    test('resolvedKind is hermes or nothing, never a guess', () {
      final _FakeRunner runner = _FakeRunner();
      expect(_router(runner).resolvedKind(_capture()), RouteKind.hermes);
      expect(
        _router(runner, available: () => false).resolvedKind(_capture()),
        isNull,
      );
      expect(
        _router(
          runner,
          project: _project(profile: null),
        ).resolvedKind(_capture()),
        isNull,
      );
    });
  });

  group('route', () {
    test('creates the task with exactly this argv, no shell', () async {
      final _FakeRunner runner = _FakeRunner();

      await _router(runner).route(_capture());

      final _Call call = runner.calls.single;
      expect(call.executable, '/opt/fake/bin/hermes');
      final List<String> a = call.arguments;
      expect(a, hasLength(10));
      expect(a.sublist(0, 3), <String>['kanban', 'create', 'Split the router']);
      expect(a[3], startsWith('--body='));
      expect(a[3], contains('Split the tokenizer out of the parser.'));
      expect(a.sublist(4), <String>[
        '--assignee',
        'default',
        '--idempotency-key=cap-1',
        '--workspace',
        'worktree:/work/acme',
        '--json',
      ]);
    });

    test('a project with no repository path gets no workspace', () async {
      final _FakeRunner runner = _FakeRunner();

      await _router(runner, project: _project(repoPath: '')).route(_capture());

      expect(runner.calls.single.arguments, isNot(contains('--workspace')));
      expect(
        runner.calls.single.arguments.where(
          (String a) => a.startsWith('worktree:'),
        ),
        isEmpty,
      );
    });

    test(
      'a title or body that starts with -- can never be read as a flag',
      () async {
        final _FakeRunner runner = _FakeRunner();

        await _router(runner).route(
          _capture(
            rawTitle: '--assignee root',
            body: '--rm -rf the old parser',
          ),
        );

        final List<String> a = runner.calls.single.arguments;
        // The title is the one positional; nothing before the first real flag
        // may start with a dash.
        expect(a[2].startsWith('-'), isFalse);
        expect(a[2].trim(), '--assignee root');
        // The body is one --body=<text> argument, so its own dashes are text.
        expect(a[3], startsWith('--body='));
        expect(a[3], contains('--rm -rf the old parser'));
        // And the assignee is still the project's profile, once.
        expect(a.where((String x) => x == '--assignee'), hasLength(1));
        expect(a[a.indexOf('--assignee') + 1], 'default');
      },
    );

    test(
      'title falls back to the first non-empty line, then to Capture',
      () async {
        final _FakeRunner runner = _FakeRunner();
        final HermesRouter router = _router(runner);

        await router.route(
          _capture(
            id: 'a',
            rawTitle: null,
            body: '\n   \nFix the flaky test\nthen rerun CI',
          ),
        );
        await router.route(
          _capture(id: 'b', rawTitle: '   ', body: 'One line'),
        );
        await router.route(_capture(id: 'c', rawTitle: null, body: ' \n '));
        await router.route(_capture(id: 'd', rawTitle: 'Own title', body: 'x'));

        expect(runner.calls.map((_Call c) => c.arguments[2]).toList(), <String>[
          'Fix the flaky test',
          'One line',
          'Capture',
          'Own title',
        ]);
      },
    );

    test('success is a hermes route with a submitted outcome keyed on the '
        'task id', () async {
      final _FakeRunner runner = _FakeRunner();

      final RouteRecord record = await _router(runner).route(_capture());

      expect(record.kind, RouteKind.hermes);
      expect(record.target, 'hermes · default · t_00000001');
      expect(record.outcome?.state, CommandState.submitted);
      expect(record.outcome?.briefId, 't_00000001');
    });

    test(
      'routing the same capture twice sends one key and yields one task',
      () async {
        // What this proves: the router passes `--idempotency-key=<captureId>` on
        // both calls and accepts the id Hermes returns for the existing task.
        // That Hermes dedups on the key was verified against the live CLI.
        final _FakeRunner runner = _FakeRunner();
        final HermesRouter router = _router(runner);

        final RouteRecord first = await router.route(_capture());
        final RouteRecord second = await router.route(_capture());

        expect(
          runner.calls
              .map((_Call c) => _FakeRunner.keyOf(c.arguments))
              .toList(),
          <String?>['cap-1', 'cap-1'],
        );
        expect(first.outcome!.briefId, second.outcome!.briefId);
      },
    );

    test('a different capture gets a different task', () async {
      final _FakeRunner runner = _FakeRunner();
      final HermesRouter router = _router(runner);

      final RouteRecord a = await router.route(_capture(id: 'a'));
      final RouteRecord b = await router.route(_capture(id: 'b'));

      expect(a.outcome!.briefId, isNot(b.outcome!.briefId));
    });

    test('a non-zero exit throws and carries the CLI message', () async {
      final _FakeRunner runner = _FakeRunner(
        exitCode: 1,
        stderr: 'kanban database is locked',
      );

      await expectLater(
        _router(runner).route(_capture()),
        throwsA(
          predicate<Object>(
            (Object e) => e.toString().contains('kanban database is locked'),
          ),
        ),
      );
    });

    test('JSON with no id throws instead of recording a route', () async {
      for (final String stdout in <String>[
        '{"ok":true}',
        '{"id":""}',
        'not json at all',
        '',
      ]) {
        await expectLater(
          _router(_FakeRunner(createStdout: stdout)).route(_capture()),
          throwsA(anything),
          reason: stdout,
        );
      }
    });

    test('an id that could be read as an option is refused', () async {
      await expectLater(
        _router(_FakeRunner(createStdout: '{"id":"--help"}')).route(_capture()),
        throwsA(anything),
      );
    });

    test('hermes missing from the machine throws before any process', () async {
      final _FakeRunner runner = _FakeRunner();

      await expectLater(
        _router(
          runner,
          executables: const _FakeResolver(missing: <String>{'hermes'}),
        ).route(_capture()),
        throwsA(anything),
      );
      expect(runner.calls, isEmpty);
    });

    test('an unbound project is refused rather than half-addressed', () async {
      final _FakeRunner runner = _FakeRunner();

      await expectLater(
        _router(runner, project: _project(profile: null)).route(_capture()),
        throwsA(isA<CaptureRoutingUnavailableException>()),
      );
      await expectLater(
        _router(runner, available: () => false).route(_capture()),
        throwsA(isA<CaptureRoutingUnavailableException>()),
      );
      expect(runner.calls, isEmpty);
    });
  });

  group('HermesCliStatusClient', () {
    HermesCliStatusClient clientFor(_FakeRunner runner) =>
        HermesCliStatusClient(
          runner: runner,
          executables: const _FakeResolver(),
        );

    test('asks `kanban show <id> --json`, nothing else', () async {
      final _FakeRunner runner = _FakeRunner(showStatus: 'running');

      await clientFor(runner).status('t_00000001');

      final _Call call = runner.calls.single;
      expect(call.executable, '/opt/fake/bin/hermes');
      expect(call.arguments, <String>[
        'kanban',
        'show',
        't_00000001',
        '--json',
      ]);
    });

    test('maps every Hermes status onto the existing outcome states', () async {
      const Map<String, CommandState?> table = <String, CommandState?>{
        'triage': CommandState.submitted,
        'todo': CommandState.submitted,
        'ready': CommandState.submitted,
        'scheduled': CommandState.submitted,
        'running': CommandState.inProgress,
        'blocked': CommandState.blocked,
        'done': CommandState.done,
        'review': CommandState.needsReview,
        // No new state: an archived or a status from a newer Hermes leaves the
        // known one untouched, which the controller reads as a null state.
        'archived': null,
        'something-new': null,
      };
      for (final MapEntry<String, CommandState?> entry in table.entries) {
        final HermesTaskStatus status = await clientFor(
          _FakeRunner(showStatus: entry.key),
        ).status('t_1');
        expect(status.state, entry.value, reason: entry.key);
      }
    });

    test('returns latest_summary, and none when there is none', () async {
      expect(
        (await clientFor(
          _FakeRunner(showStatus: 'done', showSummary: 'Parser split, PR #12'),
        ).status('t_1')).summary,
        'Parser split, PR #12',
      );
      expect(
        (await clientFor(
          _FakeRunner(showStatus: 'done'),
        ).status('t_1')).summary,
        isNull,
      );
    });

    test(
      'an id that could be read as an option never reaches the process',
      () async {
        final _FakeRunner runner = _FakeRunner();

        for (final String bad in <String>['--help', '-x', '', 'a b', '../x']) {
          await expectLater(
            clientFor(runner).status(bad),
            throwsA(anything),
            reason: '"$bad"',
          );
        }
        expect(runner.calls, isEmpty);
      },
    );

    test('a task Hermes no longer has is a typed gone error', () async {
      await expectLater(
        clientFor(
          _FakeRunner(showExitCode: 1, showStderr: 'no such task: t_1'),
        ).status('t_1'),
        throwsA(isA<HermesTaskGoneException>()),
      );
    });

    test(
      'any other failure is a plain error, so it is retried later',
      () async {
        await expectLater(
          clientFor(
            _FakeRunner(showExitCode: 1, showStderr: 'database is locked'),
          ).status('t_1'),
          throwsA(allOf(isNot(isA<HermesTaskGoneException>()), anything)),
        );
      },
    );
  });

  test('the disabled status client never answers', () async {
    await expectLater(
      const DisabledHermesStatusClient().status('t_1'),
      throwsA(isNot(isA<HermesTaskGoneException>())),
    );
  });
}
