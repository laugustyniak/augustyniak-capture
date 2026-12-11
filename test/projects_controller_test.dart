import 'dart:io';

import 'package:augustyniak_capture/features/projects/data/projects_repository.dart';
import 'package:augustyniak_capture/features/projects/domain/agent_session_launcher.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/projects/presentation/projects_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  late ProjectsRepository repository;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'augustyniak-capture-projects-controller-',
    );
    repository = ProjectsRepository(directoryProvider: () async => directory);
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test(
    'applySyncedProjects keeps this device\'s launch settings for a known id '
    'and gives a new id none',
    () async {
      const Project mine = Project(
        id: 'known',
        name: 'Old name',
        repoPath: '/work/known',
        agentSettings: <AgentKind, AgentSettings>{
          AgentKind.codex: AgentSettings(additionalArgs: <String>['--local']),
        },
      );
      await repository.saveAll(<Project>[mine], activeProjectId: null);
      final ProjectsController controller = ProjectsController(
        repository: repository,
      );
      await controller.initialize();

      const Map<AgentKind, AgentSettings> remote = <AgentKind, AgentSettings>{
        AgentKind.claudeCode: AgentSettings(skipPermissions: true),
      };
      await controller.applySyncedProjects(<Project>[
        mine.copyWith(name: 'New name', agentSettings: remote),
        const Project(
          id: 'fresh',
          name: 'Fresh',
          repoPath: '/work/fresh',
          agentSettings: remote,
        ),
      ]);

      final Project known = controller.projects.firstWhere(
        (Project p) => p.id == 'known',
      );
      expect(known.name, 'New name');
      expect(known.agentSettings.keys, <AgentKind>[AgentKind.codex]);
      expect(known.settingsFor(AgentKind.codex).additionalArgs, <String>[
        '--local',
      ]);
      expect(
        controller.projects
            .firstWhere((Project p) => p.id == 'fresh')
            .agentSettings,
        isEmpty,
      );
    },
  );

  test(
    'applySyncedProjects keeps this device\'s Hermes profile for a known id '
    'and gives a new id none',
    () async {
      const Project mine = Project(
        id: 'known',
        name: 'Old name',
        repoPath: '/work/known',
        hermesProfile: 'research',
      );
      await repository.saveAll(<Project>[mine], activeProjectId: null);
      final ProjectsController controller = ProjectsController(
        repository: repository,
      );
      await controller.initialize();

      await controller.applySyncedProjects(<Project>[
        // A row from another machine that (against the contract) carries one.
        mine.copyWith(name: 'New name', hermesProfile: 'elsewhere'),
        const Project(
          id: 'fresh',
          name: 'Fresh',
          repoPath: '/work/fresh',
          hermesProfile: 'elsewhere',
        ),
      ]);

      final Project known = controller.projects.firstWhere(
        (Project p) => p.id == 'known',
      );
      expect(known.name, 'New name');
      expect(known.hermesProfile, 'research');
      expect(
        controller.projects.firstWhere((Project p) => p.id == 'fresh')
            .hermesProfile,
        isNull,
      );
      // And it is what reached the disk.
      expect(
        (await repository.loadAll())
            .firstWhere((Project p) => p.id == 'known')
            .hermesProfile,
        'research',
      );
    },
  );

  group('Hermes binding through the controller (#537)', () {
    late ProjectsController controller;

    setUp(() async {
      controller = ProjectsController(repository: repository);
      await controller.initialize();
    });

    test('create stores the profile', () async {
      final Project created = await controller.create(
        name: 'Acme',
        repoPath: '/work/acme',
        hermesProfile: '  research ',
      );

      expect(created.hermesProfile, 'research');
      expect(created.isBoundToHermes, isTrue);
      expect(
        (await repository.loadAll()).single.hermesProfile,
        'research',
      );
    });

    test('a blank profile is no binding', () async {
      final Project created = await controller.create(
        name: 'Acme',
        repoPath: '/work/acme',
        hermesProfile: '   ',
      );

      expect(created.hermesProfile, isNull);
    });

    test('Command wins when both are given, and Hermes is cleared', () async {
      final Project created = await controller.create(
        name: 'Acme',
        repoPath: '/work/acme',
        commandHost: 'studio',
        commandWorkspace: 'capture',
        hermesProfile: 'research',
      );

      expect(created.isBoundToCommand, isTrue);
      expect(created.hermesProfile, isNull);
    });

    test('binding Command clears Hermes and vice versa', () async {
      final Project hermes = await controller.create(
        name: 'Acme',
        repoPath: '/work/acme',
        hermesProfile: 'research',
      );

      await controller.update(
        project: hermes,
        name: hermes.name,
        repoPath: hermes.repoPath,
        commandHost: 'studio',
        commandWorkspace: 'capture',
        hermesProfile: hermes.hermesProfile,
      );
      final Project command = controller.projects.single;
      expect(command.isBoundToCommand, isTrue);
      expect(command.hermesProfile, isNull);

      await controller.update(
        project: command,
        name: command.name,
        repoPath: command.repoPath,
        hermesProfile: 'research',
      );
      final Project back = controller.projects.single;
      expect(back.hermesProfile, 'research');
      expect(back.isBoundToCommand, isFalse);
      expect(back.commandHost, isNull);
    });

    test('saving with a null profile clears it', () async {
      final Project hermes = await controller.create(
        name: 'Acme',
        repoPath: '/work/acme',
        hermesProfile: 'research',
      );

      await controller.update(
        project: hermes,
        name: hermes.name,
        repoPath: hermes.repoPath,
      );

      expect(controller.projects.single.hermesProfile, isNull);
      expect(
        (await repository.loadAll()).single.toJson().containsKey(
          'hermesProfile',
        ),
        isFalse,
      );
    });
  });

  test('create, update, select and delete stay durable', () async {
    final ProjectsController controller = ProjectsController(
      repository: repository,
    );
    await controller.initialize();

    final Project first = await controller.create(
      name: '  Augustyniak Capture  ',
      repoPath: '  /work/augustyniak-capture  ',
      description: '  Voice workflow  ',
      defaultAgent: AgentKind.codex,
    );
    final Project second = await controller.create(
      name: 'Legal AI',
      repoPath: '/work/legal-ai',
    );

    expect(controller.activeProjectId, first.id);
    await controller.select(second.id);
    expect(controller.activeProject, same(second));

    final ProjectsController reloaded = ProjectsController(
      repository: ProjectsRepository(directoryProvider: () async => directory),
    );
    await reloaded.initialize();
    expect(reloaded.activeProjectId, second.id);

    await controller.update(
      project: first,
      name: 'Augustyniak Capture',
      repoPath: first.repoPath,
      sessionName: 'augustyniak-capture',
      defaultAgent: AgentKind.antigravity,
    );
    await controller.delete(second.id);

    final List<Project> stored = await repository.loadAll();
    expect(stored, hasLength(1));
    expect(stored.single.name, 'Augustyniak Capture');
    expect(stored.single.repoPath, '/work/augustyniak-capture');
    expect(stored.single.sessionName, 'augustyniak-capture');
    expect(stored.single.defaultAgent, AgentKind.antigravity);
    // Deleting the active project moves the pointer to the first remaining
    // one rather than leaving captures without a project.
    expect(controller.activeProjectId, first.id);

    await controller.delete(first.id);
    expect(controller.activeProjectId, isNull);
  });

  test(
    'active falls back to the first project when the stored id is unknown',
      () async {
    const List<Project> projects = <Project>[
      Project(id: 'first', name: 'First', repoPath: '/work/first'),
      Project(id: 'second', name: 'Second', repoPath: '/work/second'),
    ];
    await repository.saveAll(projects, activeProjectId: 'gone');

    final ProjectsController controller = ProjectsController(
      repository: repository,
    );
    await controller.initialize();

    expect(controller.activeProjectId, 'first');
    },
  );

  test('active falls back to the first project when none was stored', () async {
    const List<Project> projects = <Project>[
      Project(id: 'first', name: 'First', repoPath: '/work/first'),
      Project(id: 'second', name: 'Second', repoPath: '/work/second'),
    ];
    await repository.saveAll(projects, activeProjectId: null);

    final ProjectsController controller = ProjectsController(
      repository: repository,
    );
    await controller.initialize();

    expect(controller.activeProjectId, 'first');
  });

  test('launch maps project settings into a structured request', () async {
    final _CapturingLauncher launcher = _CapturingLauncher();
    final ProjectsController controller = ProjectsController(
      repository: repository,
      launcher: launcher,
    );
    const Project project = Project(
      id: 'augustyniak-capture',
      name: 'Augustyniak Capture',
      repoPath: '/work/augustyniak-capture',
      sessionName: 'augustyniak-capture-work',
      agentSettings: <AgentKind, AgentSettings>{
        AgentKind.claudeCode: AgentSettings(
          additionalArgs: <String>['--model', 'sonnet'],
          initialPrompt: 'Read AGENTS.md.',
        ),
      },
    );

    final AgentSessionLaunchResult? result = await controller.launch(
      project,
      AgentKind.claudeCode,
    );

    expect(result!.sessionName, 'test-session');
    final AgentSessionLaunchRequest request = launcher.requests.single;
    expect(request.detached, isFalse);
    expect(request.projectId, 'augustyniak-capture');
    expect(request.projectName, 'Augustyniak Capture');
    expect(request.repoPath, '/work/augustyniak-capture');
    expect(request.sessionName, 'augustyniak-capture-work');
    expect(request.agent, ProjectAgent.claude);
    expect(request.arguments, <String>['--model', 'sonnet']);
    expect(request.prompt, 'Read AGENTS.md.');
    expect(controller.isLaunching(project.id, AgentKind.claudeCode), isFalse);
  });

  test(
    'a detached launch is passed through, and attach goes by name',
    () async {
    final _CapturingLauncher launcher = _CapturingLauncher();
    final ProjectsController controller = ProjectsController(
      repository: repository,
      launcher: launcher,
    );
      const Project project = Project(id: 'p', name: 'P', repoPath: '/work/p');

    final AgentSessionLaunchResult? result = await controller.launch(
      project,
      AgentKind.codex,
      detached: true,
    );
    await controller.attach(result!.sessionName);

    expect(launcher.requests.single.detached, isTrue);
    expect(result.detached, isTrue);
    expect(launcher.attached, <String>['test-session']);
    },
  );

  test(
    'an explicit launch prompt overrides the saved project prompt',
    () async {
      final _CapturingLauncher launcher = _CapturingLauncher();
      final ProjectsController controller = ProjectsController(
        repository: repository,
        launcher: launcher,
      );
      const Project project = Project(
        id: 'p',
        name: 'P',
        repoPath: '/work/p',
        agentSettings: <AgentKind, AgentSettings>{
          AgentKind.codex: AgentSettings(initialPrompt: 'saved prompt'),
        },
      );

      await controller.launch(
        project,
        AgentKind.codex,
        detached: true,
        prompt: 'prompt from dialog',
      );

      expect(launcher.requests.single.prompt, 'prompt from dialog');
    },
  );

  test('launch maps Antigravity to AGY interactive prompt arguments', () async {
    final _CapturingLauncher launcher = _CapturingLauncher();
    final ProjectsController controller = ProjectsController(
      repository: repository,
      launcher: launcher,
    );
    const Project project = Project(
      id: 'legal-ai',
      name: 'Legal AI',
      repoPath: '/work/legal-ai',
      agentSettings: <AgentKind, AgentSettings>{
        AgentKind.antigravity: AgentSettings(
          additionalArgs: <String>['--model', 'gemini-2.5-pro'],
          initialPrompt: 'Read AGENTS.md.',
        ),
      },
    );

    await controller.launch(project, AgentKind.antigravity);

    final AgentSessionLaunchRequest request = launcher.requests.single;
    expect(request.agent, ProjectAgent.antigravity);
    expect(request.agent.executable, 'agy');
    expect(request.arguments, <String>['--model', 'gemini-2.5-pro']);
    expect(request.prompt, 'Read AGENTS.md.');
  });

  test('skip permissions passes each agent its own flag', () async {
    final _CapturingLauncher launcher = _CapturingLauncher();
    final ProjectsController controller = ProjectsController(
      repository: repository,
      launcher: launcher,
    );
    const Project project = Project(
      id: 'p',
      name: 'P',
      repoPath: '/work/p',
      agentSettings: <AgentKind, AgentSettings>{
        AgentKind.codex: AgentSettings(
          skipPermissions: true,
          initialPrompt: 'Go.',
        ),
        AgentKind.claudeCode: AgentSettings(skipPermissions: true),
      },
    );

    await controller.launch(project, AgentKind.codex);
    await controller.launch(project, AgentKind.claudeCode);

    expect(launcher.requests.first.arguments, <String>[
      '--dangerously-bypass-approvals-and-sandbox',
    ]);
    expect(launcher.requests.first.prompt, 'Go.');
    expect(launcher.requests.last.arguments, <String>[
      '--dangerously-skip-permissions',
    ]);
  });

  test('failed save does not replace in-memory state', () async {
    final ProjectsController controller = ProjectsController(
      repository: _FailingRepository(directory),
    );
    await controller.initialize();

    await expectLater(
      controller.create(
        name: 'Augustyniak Capture',
        repoPath: '/work/augustyniak-capture',
      ),
      throwsA(isA<FileSystemException>()),
    );

    expect(controller.projects, isEmpty);
    expect(controller.error, isNotNull);
  });

  test('applySyncedProjects survives a concurrent select — I3', () async {
    final ProjectsController controller = ProjectsController(
      repository: repository,
    );
    await controller.initialize();
    final Project local = await controller.create(
      name: 'Local',
      repoPath: '/work/local',
    );

    // A pulled project, applied the way `RepositorySyncApplier` does — not
    // through a second `ProjectsRepository` writing underneath this
    // controller, which is the shape that used to lose it.
    await controller.applySyncedProjects(<Project>[
      const Project(id: 'pulled', name: 'Pulled', repoPath: '/work/pulled'),
    ]);
    expect(
      controller.projects.map((Project p) => p.id),
      containsAll(<String>[local.id, 'pulled']),
    );

    // The user's next action — unrelated to sync — must not rewrite
    // `projects.json` from a pre-sync `_projects` and drop the pulled row.
    await controller.select(local.id);

    final ProjectsController reloaded = ProjectsController(
      repository: ProjectsRepository(directoryProvider: () async => directory),
    );
    await reloaded.initialize();
    expect(
      reloaded.projects.map((Project p) => p.id),
      containsAll(<String>[local.id, 'pulled']),
    );
  });

  test(
    'applySyncedProjectDelete does not resurrect on the next select — I3',
    () async {
    final ProjectsController controller = ProjectsController(
      repository: repository,
    );
    await controller.initialize();
    final Project first = await controller.create(
      name: 'First',
      repoPath: '/work/first',
    );
    final Project second = await controller.create(
      name: 'Second',
      repoPath: '/work/second',
    );

    // Unknown id: no-op, per the SyncApplier "tolerate an unknown id" rule.
    await controller.applySyncedProjectDelete('does-not-exist');
    expect(controller.projects, hasLength(2));

    await controller.applySyncedProjectDelete(second.id);
    expect(controller.projects.map((Project p) => p.id), <String>[first.id]);

    // A later, unrelated select must not bring the deleted project back.
    await controller.select(first.id);
    final ProjectsController reloaded = ProjectsController(
        repository: ProjectsRepository(
          directoryProvider: () async => directory,
        ),
    );
    await reloaded.initialize();
    expect(reloaded.projects.map((Project p) => p.id), <String>[first.id]);
    expect(reloaded.activeProjectId, first.id);
    },
  );

  test(
    'applySyncedProjects after dispose does not throw and still writes — round 2 LOW 2',
    () async {
      final ProjectsController controller = ProjectsController(
        repository: repository,
      );
      await controller.initialize();
      controller.dispose();

      // Reachable from the unawaited launch-run sync after the owning
      // widget — and this controller — has already been disposed.
      await controller.applySyncedProjects(<Project>[
        const Project(id: 'pulled', name: 'Pulled', repoPath: '/work/pulled'),
      ]);

      final ProjectsController reloaded = ProjectsController(
        repository: ProjectsRepository(
          directoryProvider: () async => directory,
        ),
      );
      await reloaded.initialize();
      expect(reloaded.projects.map((Project p) => p.id), <String>['pulled']);
    },
  );
}

class _CapturingLauncher implements AgentSessionLauncher {
  final List<AgentSessionLaunchRequest> requests =
      <AgentSessionLaunchRequest>[];

  @override
  Future<AgentSessionLaunchResult> launch(
    AgentSessionLaunchRequest request,
  ) async {
    requests.add(request);
    return AgentSessionLaunchResult(
      sessionName: 'test-session',
      attachedToExistingSession: false,
      detached: request.detached,
    );
  }

  final List<String> attached = <String>[];

  @override
  Future<void> attach(String sessionName) async {
    attached.add(sessionName);
  }
}

class _FailingRepository extends ProjectsRepository {
  _FailingRepository(Directory directory)
    : super(directoryProvider: () async => directory);

  @override
  Future<void> saveAll(List<Project> projects, {String? activeProjectId}) {
    throw const FileSystemException('disk full');
  }
}
