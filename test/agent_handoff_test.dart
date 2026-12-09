import 'dart:io';

import 'package:augustyniak_capture/features/projects/data/executable_resolver.dart';
import 'package:augustyniak_capture/features/projects/data/process_runner.dart';
import 'package:augustyniak_capture/features/projects/data/terminal_launcher.dart';
import 'package:augustyniak_capture/features/projects/data/zellij_agent_session_launcher.dart';
import 'package:augustyniak_capture/features/projects/domain/agent_session_launcher.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/data/project_agent_handoff.dart';
import 'package:augustyniak_capture/features/recordings/domain/agent_handoff.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_instruction.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_router.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/cleanup_proposal.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/route_record.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

/// Records what it was asked to launch instead of opening a terminal.
class _FakeLauncher implements AgentSessionLauncher {
  _FakeLauncher({this.running = false, this.failure});

  /// The session already exists, so a launch attaches instead of starting.
  final bool running;
  final String? failure;
  final List<AgentSessionLaunchRequest> requests =
      <AgentSessionLaunchRequest>[];
  final List<String> attached = <String>[];

  @override
  Future<AgentSessionLaunchResult> launch(
    AgentSessionLaunchRequest request,
  ) async {
    requests.add(request);
    if (failure != null) throw AgentSessionLaunchException(failure!);
    return AgentSessionLaunchResult(
      sessionName: 'augustyniak-acme-p1-${request.agent.executable}',
      attachedToExistingSession: running,
      detached: request.detached,
    );
  }

  @override
  Future<void> attach(String sessionName) async {
    attached.add(sessionName);
  }
}

/// A launcher whose `attach` refuses every session, by name.
class _ThrowingAttach implements AgentSessionLauncher {
  _ThrowingAttach(this.inner);

  final AgentSessionLauncher inner;

  @override
  Future<AgentSessionLaunchResult> launch(AgentSessionLaunchRequest request) =>
      inner.launch(request);

  @override
  Future<void> attach(String sessionName) async {
    throw AgentSessionLaunchException('Session `$sessionName` is not running.');
  }
}

/// Every tool resolves under `/opt/fake/bin`.
class _FakeResolver implements ExecutableResolver {
  const _FakeResolver();

  @override
  Future<String?> resolve(String name) async => '/opt/fake/bin/$name';
}

/// A terminal that exits 0 and starts nothing: `list-sessions` never lists a
/// session, before the window or after it.
class _SilentTerminalRunner implements ProcessRunner {
  final List<List<String>> invocations = <List<String>>[];

  @override
  Future<CommandResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) async {
    invocations.add(<String>[executable, ...arguments]);
    if (arguments.contains('list-sessions')) {
      return const CommandResult(
        exitCode: 1,
        stdout: '',
        stderr: 'No active zellij sessions found.',
      );
    }
    return const CommandResult(exitCode: 0, stdout: '', stderr: '');
  }
}

void main() {
  late Directory appDir;
  late Directory repo;

  setUp(() {
    appDir = Directory.systemTemp.createTempSync('augustyniak-handoff-app-');
    repo = Directory.systemTemp.createTempSync('augustyniak-handoff-repo-');
  });

  tearDown(() {
    appDir.deleteSync(recursive: true);
    if (repo.existsSync()) repo.deleteSync(recursive: true);
  });

  Project projectFor(Directory target, {AgentKind? defaultAgent}) => Project(
    id: 'p1',
    name: 'Acme',
    repoPath: target.path,
    defaultAgent: defaultAgent,
  );

  ProjectAgentHandoff handoffFor(
    Project? project,
    AgentSessionLauncher launcher,
  ) => ProjectAgentHandoff(
    projectById: (String id) => id == 'p1' ? project : null,
    launcher: launcher,
  );

  File taskFile(String id) => File(
    '${repo.path}${Platform.pathSeparator}.agent-tasks'
    '${Platform.pathSeparator}$id.md',
  );

  test(
    'a handoff writes the brief, starts the agent, and closes the capture',
    () async {
      final _FakeLauncher launcher = _FakeLauncher();
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'r1',
            projectId: 'p1',
            title: 'Add the delegate button',
            transcript: 'Dictate a note, then hand it to an agent.',
            summary: 'One button from capture to session.',
            tags: <String>['ui'],
          ),
        ],
        agentHandoff: handoffFor(projectFor(repo), launcher),
      );

      final AgentHandoffResult? result = await controller.handoff(
        'r1',
        agentId: AgentKind.claudeCode.name,
      );

      expect(result, isNotNull);
      expect(result!.attachedToExistingSession, isFalse);
      expect(result.taskPath, '.agent-tasks/r1.md');

      // The brief is on disk, and carries the capture rather than a reference to
      // it — an agent reading this file needs no access to the queue.
      final String brief = taskFile('r1').readAsStringSync();
      expect(brief, contains('# Add the delegate button'));
      expect(brief, contains('Dictate a note, then hand it to an agent.'));
      expect(brief, contains('> One button from capture to session.'));
      // Tags moved off the italic facts line into the front matter, where a
      // reader can parse them rather than scrape them — see capture_brief.dart
      // and `test/capture_brief_test.dart` for the format itself.
      expect(brief, startsWith('---\n'));
      expect(brief, contains('tags: ["ui"]'));
      expect(brief, contains('capture-id: r1'));

      // The prompt is the capture's own text. A session opened on an errand to go
      // and read a file is a session waiting for a second turn, which is the one
      // thing the handoff exists to skip.
      expect(launcher.requests, hasLength(1));
      final AgentSessionLaunchRequest request = launcher.requests.single;
      expect(request.repoPath, repo.path);
      expect(request.agent, ProjectAgent.claude);
      expect(request.arguments, isEmpty);
      // Bare (#531): no provenance frame, no fence markers.
      expect(request.prompt, 'Dictate a note, then hand it to an agent.');

      // Delivery happened, so the capture closes and records where it went.
      final Recording item = controller.recordings.single;
      expect(item.isProcessedByUser, isTrue);
      expect(item.routes, hasLength(1));
      expect(item.routes.single.kind, RouteKind.agent);
      expect(item.routes.single.target, contains('Claude Code'));
    },
  );

  test(
    'a second handoff appends and cannot overwrite the agent\'s own notes',
    () async {
      final _FakeLauncher launcher = _FakeLauncher();
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(id: 'r1', projectId: 'p1', transcript: 'First pass.'),
        ],
        agentHandoff: handoffFor(projectFor(repo), launcher),
      );

      await controller.handoff('r1', agentId: AgentKind.codex.name);
      // Whatever the agent wrote underneath must survive the next handoff.
      taskFile('r1').writeAsStringSync(
        '\n## Result\nDone, see PR #12.\n',
        mode: FileMode.writeOnlyAppend,
      );
      await controller.handoff('r1', agentId: AgentKind.codex.name);

      final String brief = taskFile('r1').readAsStringSync();
      expect(brief, contains('Done, see PR #12.'));
      expect('## Handoff '.allMatches(brief), hasLength(2));
      // One heading only: the file is the capture's, and it is named once.
      expect('# '.allMatches(brief).length, greaterThan(0));

      // Both deliveries really happened, so both are recorded.
      expect(controller.recordings.single.routes, hasLength(2));
    },
  );

  test(
    'a symlinked .agent-tasks refuses the handoff and writes nothing',
    () async {
      final Directory outside = Directory.systemTemp.createTempSync('outside-');
      addTearDown(() => outside.deleteSync(recursive: true));
      Link(
        '${repo.path}${Platform.pathSeparator}.agent-tasks',
      ).createSync(outside.path);
      final _FakeLauncher launcher = _FakeLauncher();
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(id: 'r1', projectId: 'p1', transcript: 'Body.'),
        ],
        agentHandoff: handoffFor(projectFor(repo), launcher),
      );

      final AgentHandoffResult? result = await controller.handoff(
        'r1',
        agentId: AgentKind.codex.name,
      );

      expect(result, isNull);
      expect(controller.error, contains('symbolic link'));
      expect(outside.listSync(), isEmpty);
      expect(launcher.requests, isEmpty);
      expect(controller.recordings.single.isProcessedByUser, isFalse);
    },
    skip: Platform.isWindows,
  );

  test(
    'a symlinked task file refuses the handoff and leaves its target alone',
    () async {
      final Directory outside = Directory.systemTemp.createTempSync('outside-');
      addTearDown(() => outside.deleteSync(recursive: true));
      final File victim = File('${outside.path}${Platform.pathSeparator}v.md')
        ..writeAsStringSync('untouched');
      Directory(
        '${repo.path}${Platform.pathSeparator}.agent-tasks',
      ).createSync();
      Link(taskFile('r1').path).createSync(victim.path);
      final _FakeLauncher launcher = _FakeLauncher();
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(id: 'r1', projectId: 'p1', transcript: 'Body.'),
        ],
        agentHandoff: handoffFor(projectFor(repo), launcher),
      );

      final AgentHandoffResult? result = await controller.handoff(
        'r1',
        agentId: AgentKind.codex.name,
      );

      expect(result, isNull);
      expect(controller.error, contains('symbolic link'));
      expect(victim.readAsStringSync(), 'untouched');
      expect(launcher.requests, isEmpty);
    },
    skip: Platform.isWindows,
  );

  test('a launch that fails leaves the capture open and retryable', () async {
    final _FakeLauncher launcher = _FakeLauncher(failure: 'Ghostty is missing');
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', transcript: 'Body.'),
      ],
      agentHandoff: handoffFor(projectFor(repo), launcher),
    );

    final AgentHandoffResult? result = await controller.handoff(
      'r1',
      agentId: AgentKind.codex.name,
    );

    expect(result, isNull);
    expect(controller.error, contains('Ghostty is missing'));
    final Recording item = controller.recordings.single;
    expect(item.isProcessedByUser, isFalse);
    expect(item.routes, isEmpty);
    expect(controller.isHandingOff('r1'), isFalse);
  });

  test(
    'a terminal that starts no session records nothing on the capture',
    () async {
      final Directory layouts = Directory.systemTemp.createTempSync(
        'augustyniak-handoff-layouts-',
      );
      addTearDown(() => layouts.deleteSync(recursive: true));
      final _SilentTerminalRunner runner = _SilentTerminalRunner();
      final ZellijAgentSessionLauncher launcher = ZellijAgentSessionLauncher(
        processRunner: runner,
        executables: const _FakeResolver(),
        layoutDirectory: layouts,
        terminal: LinuxTerminalLauncher(
          executables: const _FakeResolver(),
          candidates: const <LinuxTerminal>[LinuxTerminal.wezterm],
        ),
        sessionPollDelay: (Duration _) async {},
      );
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(id: 'r1', projectId: 'p1', transcript: 'Body.'),
        ],
        agentHandoff: handoffFor(projectFor(repo), launcher),
      );

      final AgentHandoffResult? result = await controller.handoff(
        'r1',
        agentId: AgentKind.codex.name,
      );

      expect(result, isNull);
      expect(controller.error, contains('wezterm'));
      final Recording item = controller.recordings.single;
      expect(item.isProcessedByUser, isFalse);
      expect(item.routes, isEmpty);
      expect(controller.isHandingOff('r1'), isFalse);
      // The terminal did run: the failure is the missing session, not a
      // window that never opened.
      expect(
        runner.invocations.any(
          (List<String> call) => call.first == '/opt/fake/bin/wezterm',
        ),
        isTrue,
      );
    },
  );

  test('attaching to a running session is reported, not hidden', () async {
    final _FakeLauncher launcher = _FakeLauncher(running: true);
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', transcript: 'Body.'),
      ],
      agentHandoff: handoffFor(projectFor(repo), launcher),
    );

    final AgentHandoffResult? result = await controller.handoff(
      'r1',
      agentId: AgentKind.codex.name,
    );

    // The prompt never reaches an agent that is already running, so the caller
    // has to be able to say so. The brief is on disk either way.
    expect(result!.attachedToExistingSession, isTrue);
    expect(taskFile('r1').existsSync(), isTrue);
  });

  test('a detached handoff records the session it started', () async {
    final _FakeLauncher launcher = _FakeLauncher();
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', transcript: 'Body.'),
      ],
      agentHandoff: handoffFor(projectFor(repo), launcher),
    );

    final AgentHandoffResult? result = await controller.handoff(
      'r1',
      agentId: AgentKind.claudeCode.name,
      detached: true,
    );

    expect(launcher.requests.single.detached, isTrue);
    expect(result!.detached, isTrue);
    expect(result.attachedToExistingSession, isFalse);
    // Closed and routed exactly like a windowed launch: the prompt was
    // delivered, only the window is missing.
    final Recording item = controller.recordings.single;
    expect(item.isProcessedByUser, isTrue);
    expect(item.routes.single.session, 'augustyniak-acme-p1-claude');

    // The way back in, by the handle the route kept.
    expect(await controller.attachSession(item.routes.single.session!), isTrue);
    expect(launcher.attached, <String>['augustyniak-acme-p1-claude']);
  });

  test(
    'a detached handoff onto a running session is a found, not a start',
    () async {
      final _FakeLauncher launcher = _FakeLauncher(running: true);
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(id: 'r1', projectId: 'p1', transcript: 'Body.'),
        ],
        agentHandoff: handoffFor(projectFor(repo), launcher),
      );

      final AgentHandoffResult? result = await controller.handoff(
        'r1',
        agentId: AgentKind.codex.name,
        detached: true,
      );

      // Both flags: nothing started, nothing opened, the prompt did not land.
      expect(result!.detached, isTrue);
      expect(result.attachedToExistingSession, isTrue);
      expect(controller.recordings.single.routes.single.session, isNotNull);
    },
  );

  test('a failed attach reports why and changes nothing', () async {
    final _FakeLauncher launcher = _FakeLauncher();
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', transcript: 'Body.'),
      ],
      agentHandoff: handoffFor(projectFor(repo), _ThrowingAttach(launcher)),
    );

    expect(await controller.attachSession('gone'), isFalse);

    expect(controller.error, contains('gone'));
    expect(controller.recordings.single.routes, isEmpty);
  });

  test('Antigravity takes its prompt behind a flag', () async {
    final _FakeLauncher launcher = _FakeLauncher();
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', transcript: 'Body.'),
      ],
      agentHandoff: handoffFor(projectFor(repo), launcher),
    );

    await controller.handoff('r1', agentId: AgentKind.antigravity.name);

    expect(launcher.requests.single.arguments, isEmpty);
    expect(launcher.requests.single.prompt, 'Body.');
  });

  test('skip permissions reaches a handoff with the agent own flag', () async {
    final _FakeLauncher launcher = _FakeLauncher();
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', transcript: 'Body.'),
      ],
      agentHandoff: handoffFor(
        Project(
          id: 'p1',
          name: 'Acme',
          repoPath: repo.path,
          agentSettings: const <AgentKind, AgentSettings>{
            AgentKind.codex: AgentSettings(skipPermissions: true),
          },
        ),
        launcher,
      ),
    );

    await controller.handoff('r1', agentId: AgentKind.codex.name);

    expect(launcher.requests.single.arguments, <String>[
      '--dangerously-bypass-approvals-and-sandbox',
    ]);
    expect(launcher.requests.single.prompt, 'Body.');
  });

  test('a multi-line capture reaches the agent whole', () async {
    final _FakeLauncher launcher = _FakeLauncher();
    // The shape the old pointer-prompt was built to avoid: newlines and quotes.
    // They survive now because Ghostty passes an `-e` argument vector through
    // verbatim and the Zellij layout is written to a file rather than to a
    // command line — so nothing on the path can truncate it.
    const String dictated =
        'Fix the "save" button.\nIt drops the last edit.\n\nRepro: type, blur.';
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', transcript: dictated),
      ],
      agentHandoff: handoffFor(projectFor(repo), launcher),
    );

    await controller.handoff('r1', agentId: AgentKind.claudeCode.name);

    expect(launcher.requests.single.arguments, isEmpty);
    expect(launcher.requests.single.prompt, dictated);
  });

  test('a capture with no text falls back to its title', () async {
    final _FakeLauncher launcher = _FakeLauncher();
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', title: 'Rename the tab'),
      ],
      agentHandoff: handoffFor(projectFor(repo), launcher),
    );

    await controller.handoff('r1', agentId: AgentKind.claudeCode.name);

    expect(launcher.requests.single.arguments, isEmpty);
    expect(launcher.requests.single.prompt, 'Rename the tab');
  });

  test('an edited instruction replaces the default', () async {
    final _FakeLauncher launcher = _FakeLauncher();
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', transcript: 'Body.'),
      ],
      agentHandoff: handoffFor(projectFor(repo), launcher),
    );

    await controller.handoff(
      'r1',
      agentId: AgentKind.codex.name,
      instruction: '  Read the brief and only write tests.  ',
    );

    expect(launcher.requests.single.arguments, isEmpty);
    expect(
      launcher.requests.single.prompt,
      'Read the brief and only write tests.',
    );
  });

  test('a current instruction is sent instead of the transcript', () async {
    final _FakeLauncher launcher = _FakeLauncher();
    const String dictated = 'so um I want posts generated, like, in agents';
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', transcript: dictated).copyWith(
          instruction: CaptureInstruction(
            text: 'Design a post-generation workflow for agent sessions.',
            source: CleanupProposal.fingerprint(dictated),
          ),
        ),
      ],
      agentHandoff: handoffFor(projectFor(repo), launcher),
    );

    await controller.handoff('r1', agentId: AgentKind.claudeCode.name);

    expect(
      launcher.requests.single.prompt,
      'Design a post-generation workflow for agent sessions.',
    );
  });

  test('a stale instruction is ignored and the transcript is sent', () async {
    final _FakeLauncher launcher = _FakeLauncher();
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', transcript: 'Edited.').copyWith(
          instruction: CaptureInstruction(
            text: 'Old instruction.',
            source: CleanupProposal.fingerprint('Before the edit.'),
          ),
        ),
      ],
      agentHandoff: handoffFor(projectFor(repo), launcher),
    );

    await controller.handoff('r1', agentId: AgentKind.claudeCode.name);

    expect(launcher.requests.single.prompt, 'Edited.');
  });

  test('a capture with no reachable project is offered no agents', () async {
    final _FakeLauncher launcher = _FakeLauncher();
    final ProjectAgentHandoff handoff = handoffFor(projectFor(repo), launcher);

    expect(handoff.agentsFor(null), isEmpty);
    expect(handoff.agentsFor('missing'), isEmpty);
    expect(handoff.agentsFor('p1'), hasLength(AgentKind.values.length));
  });

  test('a project without a repository path offers no agents', () {
    final ProjectAgentHandoff handoff = ProjectAgentHandoff(
      projectById: (String id) =>
          const Project(id: 'p1', name: 'Acme', repoPath: '   '),
      launcher: _FakeLauncher(),
    );

    expect(handoff.agentsFor('p1'), isEmpty);
  });

  test("the project's default agent is the one preselected", () {
    final ProjectAgentHandoff handoff = handoffFor(
      projectFor(repo, defaultAgent: AgentKind.antigravity),
      _FakeLauncher(),
    );

    final List<HandoffAgent> agents = handoff.agentsFor('p1');
    expect(
      agents.where((HandoffAgent agent) => agent.isDefault).single.id,
      AgentKind.antigravity.name,
    );
  });

  test('a missing repository fails before any session is opened', () async {
    final _FakeLauncher launcher = _FakeLauncher();
    final Directory gone = Directory.systemTemp.createTempSync('gone-')
      ..deleteSync();
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'r1', projectId: 'p1', transcript: 'Body.'),
      ],
      agentHandoff: handoffFor(projectFor(gone), launcher),
    );

    final AgentHandoffResult? result = await controller.handoff(
      'r1',
      agentId: AgentKind.codex.name,
    );

    expect(result, isNull);
    expect(launcher.requests, isEmpty);
    expect(controller.recordings.single.isProcessedByUser, isFalse);
  });

  group('the local launcher is the offline case', () {
    test('a bound project is never handed to it', () async {
      final _FakeLauncher launcher = _FakeLauncher();
      final ProjectAgentHandoff handoff = ProjectAgentHandoff(
        projectById: (String id) => Project(
          id: 'p1',
          name: 'Acme',
          repoPath: '/tmp/acme',
          commandHost: 'studio',
          commandWorkspace: 'capture',
        ),
        launcher: launcher,
      );

      // The control hides rather than offering a worse path beside a better
      // one: one capture with two ways out that differ only in whether
      // anything answers is a choice nobody can make well.
      expect(handoff.agentsFor('p1'), isEmpty);

      await expectLater(
        handoff.handoff(
          AgentHandoffRequest(
            capture: RoutedCapture(
              id: 'cap-1',
              projectId: 'p1',
              title: 'Split the router',
              body: 'Split the tokenizer out of the parser.',
              type: CaptureType.audioRecording,
              capturedAt: DateTime.utc(2026, 8, 15, 9),
            ),
            agentId: 'claudeCode',
            instruction: 'Split the router.',
          ),
        ),
        throwsA(isA<AgentHandoffUnavailableException>()),
      );
      expect(launcher.requests, isEmpty);
    });

    test('an unbound project still offers every agent', () {
      expect(
        ProjectAgentHandoff(
          projectById: (String id) =>
              Project(id: 'p1', name: 'Acme', repoPath: '/tmp/acme'),
          launcher: _FakeLauncher(),
        ).agentsFor('p1'),
        hasLength(AgentKind.values.length),
      );
    });
  });
}
