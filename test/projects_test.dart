import 'dart:convert';
import 'dart:io';

import 'package:augustyniak_capture/features/projects/data/projects_repository.dart';
import 'package:augustyniak_capture/features/projects/domain/agent_session_launcher.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Project', () {
    group('Hermes binding (#537)', () {
      const Project plain = Project(
        id: 'p1',
        name: 'Acme',
        repoPath: '/tmp/acme',
      );

      test('a project nobody binds serialises byte for byte as before', () {
        final Map<String, dynamic> legacy = plain.toJson();

        expect(legacy.containsKey('hermesProfile'), isFalse);
        expect(plain.hermesProfile, isNull);
        expect(plain.isBoundToHermes, isFalse);
        expect(
          jsonEncode(Project.fromJson(legacy).toJson()),
          jsonEncode(legacy),
        );
      });

      test('a profile round-trips and travels through copyWith', () {
        final Project bound = plain.copyWith(hermesProfile: 'research');

        final Project back = Project.fromJson(bound.toJson());

        expect(bound.toJson()['hermesProfile'], 'research');
        expect(back.hermesProfile, 'research');
        expect(back.isBoundToHermes, isTrue);
        // An unrelated edit keeps it.
        expect(bound.copyWith(name: 'Renamed').hermesProfile, 'research');
      });

      test('clearHermesBinding removes the profile and its key', () {
        final Project cleared = plain
            .copyWith(hermesProfile: 'research')
            .copyWith(clearHermesBinding: true);

        expect(cleared.hermesProfile, isNull);
        expect(cleared.isBoundToHermes, isFalse);
        expect(cleared.toJson().containsKey('hermesProfile'), isFalse);
      });

      test('a blank stored profile reads as unbound', () {
        final Project read = Project.fromJson(<String, dynamic>{
          ...plain.toJson(),
          'hermesProfile': '   ',
        });

        expect(read.hermesProfile, isNull);
        expect(read.isBoundToHermes, isFalse);
      });

      test('only a profile name is a binding, never an option lookalike', () {
        // The profile arrives from disk, and it ends up in argv: anything a
        // parser could read as a flag is not a binding.
        for (final String bad in <String>[
          '',
          '   ',
          '--x',
          '-h',
          '--assignee',
          'a b',
          'a;b',
          r'$(x)',
          '../x',
          '.hidden',
          '_x',
        ]) {
          expect(
            Project(
              id: 'p1',
              name: 'Acme',
              repoPath: '/tmp/acme',
              hermesProfile: bad,
            ).isBoundToHermes,
            isFalse,
            reason: '"$bad"',
          );
        }
        for (final String good in <String>[
          'default',
          'my-profile.2',
          'Research_1',
          ' default ',
        ]) {
          expect(
            Project(
              id: 'p1',
              name: 'Acme',
              repoPath: '/tmp/acme',
              hermesProfile: good,
            ).isBoundToHermes,
            isTrue,
            reason: '"$good"',
          );
        }
      });
    });

    test('JSON round-trip preserves launch context', () {
      const Project original = Project(
        id: 'augustyniak-capture',
        name: 'Augustyniak Capture',
        repoPath: '/work/augustyniak-capture',
        description: 'Voice capture workflow',
        sessionName: 'augustyniak-capture',
        defaultAgent: AgentKind.codex,
        agentSettings: <AgentKind, AgentSettings>{
          AgentKind.codex: AgentSettings(
            additionalArgs: <String>['--search'],
            initialPrompt: 'Read AGENTS.md first.',
          ),
          AgentKind.claudeCode: AgentSettings(
            additionalArgs: <String>['--model', 'sonnet'],
          ),
        },
      );

      final Project restored = Project.fromJson(original.toJson());

      expect(restored.id, original.id);
      expect(restored.name, original.name);
      expect(restored.repoPath, original.repoPath);
      expect(restored.description, original.description);
      expect(restored.sessionName, original.sessionName);
      expect(restored.defaultAgent, AgentKind.codex);
      expect(restored.settingsFor(AgentKind.codex).additionalArgs, <String>[
        '--search',
      ]);
      expect(
        restored.settingsFor(AgentKind.codex).initialPrompt,
        'Read AGENTS.md first.',
      );
    });

    test('partial and future JSON degrades optional values safely', () {
      final Project restored = Project.fromJson(<String, dynamic>{
        'id': 'future',
        'name': 42,
        'repoPath': null,
        'description': <String>['invalid'],
        'defaultAgent': 'futureAgent',
        'agentSettings': <String, dynamic>{
          'codex': <String, dynamic>{
            'additionalArgs': <dynamic>['--safe', 7],
            'initialPrompt': false,
          },
          'futureAgent': <String, dynamic>{'additionalArgs': <String>[]},
        },
        'futureField': true,
      });

      expect(restored.name, 'Project');
      expect(restored.repoPath, '');
      expect(restored.description, isNull);
      expect(restored.defaultAgent, isNull);
      expect(restored.settingsFor(AgentKind.codex).additionalArgs, <String>[
        '--safe',
      ]);
      expect(restored.settingsFor(AgentKind.codex).initialPrompt, isNull);
      expect(restored.agentSettings, hasLength(1));
    });

    test('legacy agent names and args spelling remain readable', () {
      final Project restored = Project.fromJson(<String, dynamic>{
        'id': 'legacy',
        'defaultAgent': 'gemini',
        'agentSettings': <String, dynamic>{
          'claude': <String, dynamic>{
            'args': <String>['--verbose'],
          },
          'gemini': <String, dynamic>{
            'args': <String>['--model', 'gemini-2.5-pro'],
          },
        },
      });

      expect(restored.defaultAgent, AgentKind.antigravity);
      expect(
        restored.settingsFor(AgentKind.claudeCode).additionalArgs,
        <String>['--verbose'],
      );
      expect(
        restored.settingsFor(AgentKind.antigravity).additionalArgs,
        <String>['--model', 'gemini-2.5-pro'],
      );
    });

    test('geminiCli is its own agent and legacy gemini stays Antigravity', () {
      expect(AgentKind.fromName('gemini'), AgentKind.antigravity);
      expect(AgentKind.fromName('geminiCli'), AgentKind.geminiCli);
      expect(AgentKind.fromName('someFutureAgent'), isNull);

      const Project project = Project(
        id: 'g',
        name: 'G',
        repoPath: '/tmp/g',
        defaultAgent: AgentKind.geminiCli,
        agentSettings: <AgentKind, AgentSettings>{
          AgentKind.geminiCli: AgentSettings(skipPermissions: true),
        },
      );
      final Project restored = Project.fromJson(project.toJson());
      expect(restored.defaultAgent, AgentKind.geminiCli);
      expect(restored.settingsFor(AgentKind.geminiCli).skipPermissions, isTrue);
    });

    test('Gemini CLI prompt and skip flag spellings', () {
      expect(ProjectAgent.gemini.executable, 'gemini');
      expect(ProjectAgent.gemini.promptArguments('do it'), <String>[
        '-i',
        'do it',
      ]);
      expect(ProjectAgent.gemini.promptArguments('--yolo'), <String>[
        '-i',
        ' --yolo',
      ]);
      expect(ProjectAgent.gemini.skipPermissionsArguments, <String>['--yolo']);
    });

    test('opencode is its own agent and legacy names keep their meaning', () {
      expect(AgentKind.fromName('opencode'), AgentKind.opencode);
      expect(AgentKind.fromName('gemini'), AgentKind.antigravity);
      expect(AgentKind.fromName('geminiCli'), AgentKind.geminiCli);
      expect(AgentKind.fromName('someFutureAgent'), isNull);

      const Project project = Project(
        id: 'o',
        name: 'O',
        repoPath: '/tmp/o',
        defaultAgent: AgentKind.opencode,
      );
      final Project restored = Project.fromJson(project.toJson());
      expect(restored.defaultAgent, AgentKind.opencode);
    });

    test('OpenCode prompt and skip flag spellings', () {
      expect(ProjectAgent.opencode.executable, 'opencode');
      expect(ProjectAgent.opencode.promptArguments('do it'), <String>[
        '--prompt',
        'do it',
      ]);
      expect(ProjectAgent.opencode.promptArguments('--yolo'), <String>[
        '--prompt',
        ' --yolo',
      ]);
      expect(ProjectAgent.opencode.skipPermissionsArguments, isEmpty);
    });

    test('skip permissions round-trips and stays out of JSON when off', () {
      const AgentSettings on = AgentSettings(skipPermissions: true);
      expect(AgentSettings.fromJson(on.toJson()).skipPermissions, isTrue);

      const AgentSettings off = AgentSettings(additionalArgs: <String>['-v']);
      expect(off.toJson().containsKey('skipPermissions'), isFalse);
      expect(AgentSettings.fromJson(off.toJson()).skipPermissions, isFalse);
    });

    test('a known permission flag in legacy arguments becomes the switch', () {
      // Codex was handed Claude Code's spelling, which it rejects, so the
      // session opened and the agent exited at once. Every known spelling is
      // lifted out on load so the launcher can pass the right one per agent.
      final AgentSettings restored = AgentSettings.fromJson(<String, dynamic>{
        'additionalArgs': <String>[
          '--search',
          '--dangerously-skip-permissions',
          '--dangerously-bypass-approvals-and-sandbox',
        ],
      });

      expect(restored.skipPermissions, isTrue);
      expect(restored.additionalArgs, <String>['--search']);
    });

    test('a misspelled permission flag is left for the editor to reject', () {
      final AgentSettings restored = AgentSettings.fromJson(<String, dynamic>{
        'additionalArgs': <String>['--dangerously-skip-premissions'],
      });

      expect(restored.skipPermissions, isFalse);
      expect(restored.additionalArgs, <String>[
        '--dangerously-skip-premissions',
      ]);
      expect(
        AgentSettings.permissionFlagLookalike(restored.additionalArgs),
        '--dangerously-skip-premissions',
      );
      expect(
        AgentSettings.permissionFlagLookalike(<String>[
          '--dangerously-bypass-hook-trust',
          '--model',
        ]),
        isNull,
      );
    });

    test('missing or blank id is rejected', () {
      expect(
        () => Project.fromJson(<String, dynamic>{}),
        throwsFormatException,
      );
      expect(
        () => Project.fromJson(<String, dynamic>{'id': '  '}),
        throwsFormatException,
      );
    });
  });

  group('ProjectsRepository', () {
    late Directory temporaryDirectory;
    late ProjectsRepository repository;

    setUp(() async {
      temporaryDirectory = await Directory.systemTemp.createTemp(
        'augustyniak-capture-projects-test-',
      );
      repository = ProjectsRepository(
        directoryProvider: () async => temporaryDirectory,
      );
    });

    tearDown(() async {
      if (await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
    });

    test('missing index loads as an empty collection', () async {
      expect(await repository.loadAll(), isEmpty);
    });

    test('saveAll atomically round-trips projects', () async {
      const List<Project> projects = <Project>[
        Project(
          id: 'one',
          name: 'One',
          repoPath: '/repos/one',
          defaultAgent: AgentKind.antigravity,
        ),
        Project(id: 'two', name: 'Two', repoPath: '/repos/two'),
      ];

      await repository.saveAll(projects, activeProjectId: 'two');

      final File file = await repository.projectsFile();
      expect(await file.exists(), isTrue);
      expect(await File('${file.path}.tmp').exists(), isFalse);
      final List<Project> restored = await repository.loadAll();
      expect(restored.map((Project item) => item.id), <String>['one', 'two']);
      expect(restored.first.defaultAgent, AgentKind.antigravity);
      expect(repository.loadedActiveProjectId, 'two');
    });

    test('loads a future versioned wrapper', () async {
      final File file = await repository.projectsFile();
      await file.writeAsString(
        jsonEncode(<String, dynamic>{
          'schemaVersion': 2,
          'projects': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'wrapped',
              'name': 'Wrapped',
              'repoPath': '/repo',
            },
          ],
        }),
      );

      final List<Project> restored = await repository.loadAll();
      expect(restored.single.id, 'wrapped');
    });

    test('drops malformed rows but preserves a partial backup', () async {
      final File file = await repository.projectsFile();
      await file.writeAsString(
        jsonEncode(<dynamic>[
          <String, dynamic>{
            'id': 'valid',
            'name': 'Valid',
            'repoPath': '/repo',
          },
          <String, dynamic>{'name': 'Missing id'},
          'not an object',
        ]),
      );

      final List<Project> restored = await repository.loadAll();

      expect(restored.single.id, 'valid');
      expect(
        temporaryDirectory.listSync().whereType<File>().map(
          (File item) => item.path,
        ),
        contains(matches(RegExp(r'projects\.partial-.*\.json$'))),
      );
    });

    test('malformed top-level JSON throws and preserves a backup', () async {
      final File file = await repository.projectsFile();
      await file.writeAsString('{broken');

      await expectLater(
        repository.loadAll(),
        throwsA(isA<ProjectsIndexUnreadableException>()),
      );
      expect(
        temporaryDirectory.listSync().whereType<File>().map(
          (File item) => item.path,
        ),
        contains(matches(RegExp(r'projects\.corrupt-.*\.json$'))),
      );
    });
  });
}
