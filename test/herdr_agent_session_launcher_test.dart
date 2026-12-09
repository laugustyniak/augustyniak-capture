import 'dart:convert';
import 'dart:io';

import 'package:augustyniak_capture/features/projects/data/executable_resolver.dart';
import 'package:augustyniak_capture/features/projects/data/herdr_agent_session_launcher.dart';
import 'package:augustyniak_capture/features/projects/data/process_runner.dart';
import 'package:augustyniak_capture/features/projects/domain/agent_session_launcher.dart';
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

  String get verb => arguments.first;
}

/// Answers by verb, so a test describes the machine rather than the call order.
class _FakeHerdr implements ProcessRunner {
  _FakeHerdr({
    this.windowStatuses = const <int>[0],
    this.spaces = const <Map<String, Object?>>[],
    this.states = const <String>['live', 'live'],
    this.getFails = false,
  });

  /// Exit codes of successive `status` calls; the last one repeats.
  final List<int> windowStatuses;
  final List<Map<String, Object?>> spaces;

  /// `state` of successive `get` calls; the last one repeats.
  final List<String> states;
  final bool getFails;

  final List<_Call> calls = <_Call>[];
  int _status = 0;
  int _get = 0;

  List<_Call> where(String verb) =>
      calls.where((_Call c) => c.verb == verb).toList();

  /// The JSON object passed to the `do <command>` call.
  Map<String, dynamic> doArgs(String command) {
    final _Call call = calls.firstWhere(
      (_Call c) => c.verb == 'do' && c.arguments[1] == command,
    );
    expect(call.arguments, hasLength(3), reason: 'one JSON object, one arg');
    return jsonDecode(call.arguments[2]) as Map<String, dynamic>;
  }

  @override
  Future<CommandResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) async {
    calls.add(_Call(executable, List<String>.of(arguments)));
    CommandResult ok(String out) =>
        CommandResult(exitCode: 0, stdout: out, stderr: '');
    switch (arguments.first) {
      case 'status':
        final int code =
            windowStatuses[_status < windowStatuses.length
                ? _status++
                : windowStatuses.length - 1];
        return CommandResult(
          exitCode: code,
          stdout: code == 0 ? '{}' : '',
          stderr: code == 0 ? '' : 'no Herdr window at /x',
        );
      case 'ls':
        return ok(jsonEncode(<String, Object?>{'spaces': spaces}));
      case 'do':
        return switch (arguments[1]) {
          'space.new' => ok('{"space":"spNEW","tab":"tb1","terminal":"t9"}'),
          'tab.new' => ok('{"space":"spOLD","tab":"tb2","terminal":"t10"}'),
          _ => ok('{}'),
        };
      case 'get':
        if (getFails) {
          return const CommandResult(exitCode: 3, stdout: '', stderr: 'nf');
        }
        final String state =
            states[_get < states.length ? _get++ : states.length - 1];
        return ok(jsonEncode(<String, Object?>{'state': state}));
      case 'read':
        return ok('\nzsh: command not found: claude\n');
    }
    return ok('');
  }
}

void main() {
  late Directory repo;
  late List<String> started;

  setUp(() {
    repo = Directory.systemTemp.createTempSync('augustyniak_capture_herdr_');
    started = <String>[];
  });

  tearDown(() => repo.deleteSync(recursive: true));

  HerdrAgentSessionLauncher build(
    _FakeHerdr runner, {
    Set<String> missing = const <String>{},
  }) => HerdrAgentSessionLauncher(
    processRunner: runner,
    executables: _FakeResolver(missing: missing),
    startApp: (String executable) async => started.add(executable),
    pollDelay: (Duration _) async {},
  );

  AgentSessionLaunchRequest request({
    ProjectAgent agent = ProjectAgent.claude,
    String? prompt = 'fix the bug',
    List<String> arguments = const <String>['--model', 'x'],
  }) => AgentSessionLaunchRequest(
    projectId: 'p1',
    projectName: 'Pilot',
    repoPath: repo.path,
    agent: agent,
    arguments: arguments,
    prompt: prompt,
  );

  Map<String, Object?> space(String id, {String? folder, Object? machine}) =>
      <String, Object?>{
        'id': id,
        'name': 'whatever',
        'folder': folder ?? repo.absolute.path,
        'machine': machine,
        'tabs': <Object?>[],
      };

  test(
    'claude gets a positional prompt in a new space, as one JSON arg',
    () async {
      final _FakeHerdr herdr = _FakeHerdr();

      final AgentSessionLaunchResult result = await build(
        herdr,
      ).launch(request());

      final Map<String, dynamic> args = herdr.doArgs('space.new');
      expect(args['argv'], <String>[
        '/opt/fake/bin/claude',
        '--model',
        'x',
        'fix the bug',
      ]);
      expect(args['folder'], repo.absolute.path);
      expect(args['name'], 'Pilot');
      expect(args.containsKey('task'), isFalse);
      expect(herdr.where('do'), hasLength(1));
      expect(result.sessionName, 't9');
      expect(result.attachedToExistingSession, isFalse);
      expect(result.attachCommand, 'herdr-core attach t9');
      expect(started, isEmpty);
    },
  );

  test('antigravity gets --prompt-interactive', () async {
    final _FakeHerdr herdr = _FakeHerdr();

    await build(herdr).launch(
      request(agent: ProjectAgent.antigravity, arguments: const <String>[]),
    );

    expect(herdr.doArgs('space.new')['argv'], <String>[
      '/opt/fake/bin/agy',
      '--prompt-interactive',
      'fix the bug',
    ]);
  });

  test('a prompt starting with a dash is disarmed', () async {
    final _FakeHerdr herdr = _FakeHerdr();

    await build(herdr).launch(
      request(
        prompt: '--dangerously-skip-permissions',
        arguments: const <String>[],
      ),
    );

    expect(herdr.doArgs('space.new')['argv'], <String>[
      '/opt/fake/bin/claude',
      ' --dangerously-skip-permissions',
    ]);
  });

  test('reuses the space with the same folder and no machine', () async {
    final _FakeHerdr herdr = _FakeHerdr(
      spaces: <Map<String, Object?>>[
        space('spREMOTE', machine: 'box'),
        space('spOTHER', folder: '/elsewhere'),
        space('spOLD'),
      ],
    );

    final AgentSessionLaunchResult result = await build(
      herdr,
    ).launch(request());

    expect(herdr.where('do').single.arguments[1], 'tab.new');
    final Map<String, dynamic> args = herdr.doArgs('tab.new');
    expect(args['space'], 'spOLD');
    expect(args['argv'], contains('fix the bug'));
    expect(result.sessionName, 't10');
  });

  test('a terminal that exited throws with the screen tail', () async {
    final _FakeHerdr herdr = _FakeHerdr(states: <String>['finished']);

    await expectLater(
      build(herdr).launch(request()),
      throwsA(
        isA<AgentSessionLaunchException>().having(
          (AgentSessionLaunchException e) => e.message,
          'message',
          contains('command not found: claude'),
        ),
      ),
    );
  });

  test('a terminal that dies after its first live reading throws', () async {
    final _FakeHerdr herdr = _FakeHerdr(states: <String>['live', 'finished']);

    await expectLater(
      build(herdr).launch(request()),
      throwsA(isA<AgentSessionLaunchException>()),
    );
  });

  test(
    'a symlinked repo path matches the space by its resolved folder',
    () async {
      final Link link = Link('${repo.path}-link')..createSync(repo.path);
      addTearDown(link.deleteSync);
      final String resolved = repo.resolveSymbolicLinksSync();
      final _FakeHerdr herdr = _FakeHerdr(
        spaces: <Map<String, Object?>>[space('spOLD', folder: resolved)],
      );

      await build(herdr).launch(
        AgentSessionLaunchRequest(
          projectId: 'p1',
          projectName: 'Pilot',
          repoPath: '${link.path}/',
          agent: ProjectAgent.claude,
          prompt: 'go',
        ),
      );

      final Map<String, dynamic> args = herdr.doArgs('tab.new');
      expect(args['space'], 'spOLD');
      expect(args['folder'], resolved);
    },
  );

  test('attach refuses a name that is not a Herdr terminal', () async {
    final _FakeHerdr herdr = _FakeHerdr();

    await expectLater(
      build(herdr).attach('augustyniak-pilot-p1-claude'),
      throwsA(
        isA<AgentSessionLaunchException>().having(
          (AgentSessionLaunchException e) => e.message,
          'message',
          contains('Zellij'),
        ),
      ),
    );
    expect(herdr.calls, isEmpty);
  });

  test('a terminal that never appears throws', () async {
    final _FakeHerdr herdr = _FakeHerdr(getFails: true);

    await expectLater(
      build(herdr).launch(request()),
      throwsA(isA<AgentSessionLaunchException>()),
    );
    expect(
      herdr.where('get'),
      hasLength(HerdrAgentSessionLauncher.terminalPolls),
    );
  });

  test('no window starts herdr-app, then succeeds', () async {
    final _FakeHerdr herdr = _FakeHerdr(windowStatuses: <int>[1, 1, 0]);

    await build(herdr).launch(request());

    expect(started, <String>['/opt/fake/bin/herdr-app']);
    expect(herdr.where('status'), hasLength(3));
  });

  test('a window that never appears throws, bounded', () async {
    final _FakeHerdr herdr = _FakeHerdr(windowStatuses: <int>[1]);

    await expectLater(
      build(herdr).launch(request()),
      throwsA(
        isA<AgentSessionLaunchException>().having(
          (AgentSessionLaunchException e) => e.message,
          'message',
          contains('herdr-app'),
        ),
      ),
    );
    expect(
      herdr.where('status'),
      hasLength(HerdrAgentSessionLauncher.windowPolls + 1),
    );
    expect(herdr.where('do'), isEmpty);
  });

  test('a missing tool is named', () async {
    final _FakeHerdr herdr = _FakeHerdr();

    await expectLater(
      build(herdr, missing: <String>{'herdr-core'}).launch(request()),
      throwsA(
        isA<AgentSessionLaunchException>().having(
          (AgentSessionLaunchException e) => e.message,
          'message',
          contains('herdr-core'),
        ),
      ),
    );
    expect(herdr.calls, isEmpty);
  });

  test('attach confirms the terminal, then focuses it', () async {
    final _FakeHerdr herdr = _FakeHerdr();

    await build(herdr).attach('t7');

    expect(herdr.calls.map((_Call c) => c.verb), contains('get'));
    expect(herdr.doArgs('agent.focus'), <String, dynamic>{'terminal': 't7'});
  });

  test(
    'attach to a terminal that is gone throws and focuses nothing',
    () async {
      final _FakeHerdr herdr = _FakeHerdr(getFails: true);

      await expectLater(
        build(herdr).attach('t7'),
        throwsA(isA<AgentSessionLaunchException>()),
      );
      expect(herdr.where('do'), isEmpty);
    },
  );
}
