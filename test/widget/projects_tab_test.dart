import 'dart:io';

import 'package:augustyniak_capture/features/command/domain/command_client.dart';
import 'package:augustyniak_capture/features/projects/data/directory_picker.dart';
import 'package:augustyniak_capture/features/projects/data/projects_repository.dart';
import 'package:augustyniak_capture/features/projects/domain/agent_session_launcher.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/projects/presentation/projects_controller.dart';
import 'package:augustyniak_capture/features/projects/presentation/projects_tab.dart';
import 'package:augustyniak_capture/features/settings/domain/session_host.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

/// Waits for real filesystem work started inside the fake-async zone by asking
/// whether it has landed, rather than by counting rounds. A project save is a
/// chain — the JSON write, the rename, the SQLite mirror — and a round costs
/// whatever the machine gives it, so a fixed count measures the machine and not
/// the save. At 24 rounds this failed roughly one idle run in three and passed
/// under full-suite load, where every round takes long enough for the IO to win
/// the race. Same rule `_until` encodes in `recording_limit_test.dart`, with the
/// polarity inverted: there a busy machine broke a fixed span, here an idle one
/// does. The bound is a backstop, not a schedule — a run that meets the
/// condition on the first check pays for one round.
Future<void> _untilIo(
  WidgetTester tester,
  bool Function() condition, {
  int maxRounds = 200,
}) async {
  for (int i = 0; i < maxRounds && !condition(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  late Directory directory;
  late ProjectsController controller;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'augustyniak-capture-projects-ui-',
    );
    controller = ProjectsController(
      repository: ProjectsRepository(directoryProvider: () async => directory),
    );
    await controller.initialize();
    await controller.create(
      name: 'Augustyniak Capture',
      repoPath: '/work/augustyniak-capture',
    );
  });

  tearDown(() async {
    controller.dispose();
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  testWidgets('renders a durable project and opens its editor', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller,
            builder: (BuildContext context, Widget? child) =>
                ProjectsTab(controller: controller),
          ),
        ),
      ),
    );

    expect(find.text('Augustyniak Capture'), findsOneWidget);
    expect(find.text('/work/augustyniak-capture'), findsOneWidget);
    expect(find.text('ACTIVE'), findsOneWidget);
    expect(find.text('CODEX'), findsOneWidget);
    expect(find.text('CLAUDE CODE'), findsOneWidget);
    expect(find.text('ANTIGRAVITY'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('add-project')));
    // The autofocus cursor blinks forever, so this sheet never settles.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Add project'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('project-repo-path-field')),
      findsOneWidget,
    );

    // Close the route explicitly so the focused editable text and its cursor
    // ticker do not outlive the test binding during finalization.
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('a background launch asks for an editable prompt', (
    WidgetTester tester,
  ) async {
    controller.dispose();
    final _FakeLauncher launcher = _FakeLauncher();
    controller = ProjectsController(
      repository: ProjectsRepository(directoryProvider: () async => directory),
      launcher: launcher,
    );
    await tester.runAsync(controller.initialize);
    final Project project = controller.projects.single;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: ProjectsTab(
            controller: controller,
            sessionHost: SessionHost.zellij,
          ),
        ),
      ),
    );

    await tester.tap(
      find.byKey(ValueKey<String>('launch-${project.id}-codex')),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('project-background-prompt')),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('project-background-prompt')),
      'Inspect the failing test',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('project-run-background')),
    );
    await tester.pump();

    expect(launcher.requests.single.prompt, 'Inspect the failing test');
    expect(launcher.requests.single.detached, isTrue);
  });

  testWidgets('under Herdr a tap opens the window, a long press is a job', (
    WidgetTester tester,
  ) async {
    controller.dispose();
    final _FakeLauncher launcher = _FakeLauncher();
    controller = ProjectsController(
      repository: ProjectsRepository(directoryProvider: () async => directory),
      launcher: launcher,
    );
    await tester.runAsync(controller.initialize);
    final Project project = controller.projects.single;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: ProjectsTab(controller: controller)),
      ),
    );
    final Finder button = find.byKey(
      ValueKey<String>('launch-${project.id}-codex'),
    );
    expect(
      tester
          .widget<Tooltip>(
            find.ancestor(of: button, matching: find.byType(Tooltip)),
          )
          .message,
      'Tap: open in Herdr · Long press: start a background job',
    );

    await tester.tap(button);
    await tester.pump();

    // No prompt dialog: that belongs to the background path.
    expect(
      find.byKey(const ValueKey<String>('project-background-prompt')),
      findsNothing,
    );
    expect(launcher.requests.single.detached, isFalse);
  });

  testWidgets('under Herdr a long press starts a background job', (
    WidgetTester tester,
  ) async {
    controller.dispose();
    final _FakeLauncher launcher = _FakeLauncher();
    controller = ProjectsController(
      repository: ProjectsRepository(directoryProvider: () async => directory),
      launcher: launcher,
    );
    await tester.runAsync(controller.initialize);
    final Project project = controller.projects.single;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(body: ProjectsTab(controller: controller)),
      ),
    );

    await tester.longPress(
      find.byKey(ValueKey<String>('launch-${project.id}-codex')),
    );
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey<String>('project-background-prompt')),
      'Inspect the failing test',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('project-run-background')),
    );
    await tester.pump();

    expect(launcher.requests.single.detached, isTrue);
  });

  testWidgets('under Herdr OpenCode and Gemini only have the window action', (
    WidgetTester tester,
  ) async {
    controller.dispose();
    controller = ProjectsController(
      repository: ProjectsRepository(directoryProvider: () async => directory),
      launcher: _FakeLauncher(),
    );
    await tester.runAsync(controller.initialize);
    final Project project = controller.projects.single;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: ProjectsTab(
            controller: controller,
            // Herdr is the default; named here because the case is about it.
            sessionHost: SessionHost.herdr,
          ),
        ),
      ),
    );

    for (final String agent in <String>['opencode', 'geminiCli']) {
      final OutlinedButton button = tester.widget<OutlinedButton>(
        find.byKey(ValueKey<String>('launch-${project.id}-$agent')),
      );
      expect(button.onPressed, isNotNull, reason: agent);
      expect(button.onLongPress, isNull, reason: agent);
    }
  });

  testWidgets('the folder dialog fills the repository path field', (
    WidgetTester tester,
  ) async {
    final _FakeDirectoryPicker picker = _FakeDirectoryPicker(
      chosen: '/work/picked',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller,
            builder: (BuildContext context, Widget? child) =>
                ProjectsTab(controller: controller, directoryPicker: picker),
          ),
        ),
      ),
    );

    // Editing an existing project, so the sheet opens unfocused and the dialog
    // starts at the path already stored.
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Edit').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(
      find.byKey(const ValueKey<String>('project-repo-path-browse')),
    );
    await tester.pump();

    expect(picker.initialDirectories, <String?>['/work/augustyniak-capture']);
    final TextFormField field = tester.widget<TextFormField>(
      find.byKey(const ValueKey<String>('project-repo-path-field')),
    );
    expect(field.controller!.text, '/work/picked');

    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('a picker the platform cannot offer draws no browse button', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller,
            builder: (BuildContext context, Widget? child) => ProjectsTab(
              controller: controller,
              directoryPicker: _FakeDirectoryPicker(available: false),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Edit').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      find.byKey(const ValueKey<String>('project-repo-path-field')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('project-repo-path-browse')),
      findsNothing,
    );

    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('binding walks two pickers and stores the pair', (
    WidgetTester tester,
  ) async {
    final _FakeCommandClient client = _FakeCommandClient();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller,
            builder: (BuildContext context, Widget? child) =>
                ProjectsTab(controller: controller, commandClient: client),
          ),
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Edit').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // The sheet has its own scrollable on top of the tab's list, so the target
    // has to be named — `scrollUntilVisible` refuses to guess between two.
    await tester.scrollUntilVisible(
      find.text('COMMAND BINDING'),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump();
    expect(find.text('Not bound — work stays local.'), findsOneWidget);

    await tester.tap(find.text('HOSTS'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Studio (macOS)'), findsOneWidget);

    await tester.tap(find.text('Studio (macOS)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // Workspaces are read for the host that was picked, never listed globally.
    expect(client.workspacesFor, <String>['studio']);

    await tester.tap(find.text('capture'));
    await tester.pump();

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('save-project')),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('save-project')),
      warnIfMissed: true,
    );
    // Saving writes `projects.json`, which is real IO the fake-async zone does
    // not pump. Wait for the binding to actually be there rather than for a
    // number of rounds to go by.
    await _untilIo(
      tester,
      () => controller.projects.single.commandHost != null,
    );

    final Project saved = controller.projects.single;
    expect(saved.commandHost, 'studio');
    expect(saved.commandWorkspace, 'capture');
    expect(saved.isBoundToCommand, isTrue);
    expect(saved.commandBoundAt, isNotNull);
  });

  Future<void> openEditor(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller,
            builder: (BuildContext context, Widget? child) => ProjectsTab(
              controller: controller,
              sessionHost: SessionHost.zellij,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Edit').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> save(WidgetTester tester) async {
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('save-project')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('save-project')));
    await tester.pump();
  }

  Future<void> pumpTab(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(useMaterial3: true),
      home: Scaffold(
        body: ListenableBuilder(
          listenable: controller,
          builder: (BuildContext context, Widget? child) =>
              ProjectsTab(controller: controller),
        ),
      ),
    ),
  );

  testWidgets('a card flags approvals off only for a project that has it', (
    WidgetTester tester,
  ) async {
    final String plainId = controller.projects.single.id;
    final Project armed =
        await tester.runAsync(
      () => controller.create(
        name: 'Armed',
        repoPath: '/work/armed',
        agentSettings: const <AgentKind, AgentSettings>{
          AgentKind.codex: AgentSettings(skipPermissions: true),
        },
      ),
            )
            as Project;

    await pumpTab(tester);

    expect(
      find.byKey(ValueKey<String>('project-approvals-off-${armed.id}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey<String>('project-approvals-off-$plainId')),
      findsNothing,
    );
    expect(find.text('APPROVALS OFF'), findsOneWidget);
  });

  testWidgets('the skip-permissions switch warns about steerable text', (
    WidgetTester tester,
  ) async {
    await openEditor(tester);

    await tester.scrollUntilVisible(
      find.text('CODEX').last,
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('CODEX').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      find.text(
        'The agent runs tools without asking. A capture\'s text can steer it, '
        'so leave this off for imported, OCR and clipboard captures.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('OpenCode has no skip switch and no background launch', (
    WidgetTester tester,
  ) async {
    await openEditor(tester);

    await tester.scrollUntilVisible(
      find.text('CODEX').last,
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('CODEX').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey<String>('skip-permissions-codex')),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.text('OPENCODE').last,
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('OPENCODE').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // The tile is open: its own argument field is there, the switch is not.
    expect(
      find.byKey(const ValueKey<String>('agent-arguments-opencode')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('skip-permissions-opencode')),
      findsNothing,
    );
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final Finder launch = find.byKey(
      ValueKey<String>('launch-${controller.projects.single.id}-opencode'),
    );
    expect(
      tester.widget<OutlinedButton>(launch).onPressed,
      isNull,
    );
    expect(
      tester
          .widget<Tooltip>(
            find.ancestor(of: launch, matching: find.byType(Tooltip)),
          )
          .message,
      'OpenCode: long press to open in a window',
    );
  });

  testWidgets('skip permissions is a per-agent switch that saves', (
    WidgetTester tester,
  ) async {
    await openEditor(tester);

    await tester.scrollUntilVisible(
      find.text('CODEX').last,
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('CODEX').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final Finder toggle = find.byKey(
      const ValueKey<String>('skip-permissions-codex'),
    );
    await tester.ensureVisible(toggle);
    await tester.pump();
    await tester.tap(toggle);
    await tester.pump();

    await save(tester);
    await _untilIo(
      tester,
      () => controller.projects.single
          .settingsFor(AgentKind.codex)
          .skipPermissions,
    );

    final Project saved = controller.projects.single;
    expect(saved.settingsFor(AgentKind.codex).skipPermissions, isTrue);
    expect(saved.settingsFor(AgentKind.claudeCode).skipPermissions, isFalse);
  });

  testWidgets('a misspelled permission flag is refused on save', (
    WidgetTester tester,
  ) async {
    final Project original = controller.projects.single;
    // Real file IO, which the fake-async zone does not pump.
    await tester.runAsync(
      () => controller.update(
        project: original,
        name: original.name,
        repoPath: original.repoPath,
        agentSettings: const <AgentKind, AgentSettings>{
          AgentKind.claudeCode: AgentSettings(
            additionalArgs: <String>['--dangerously-skip-premissions'],
          ),
        },
      ),
    );
    await openEditor(tester);

    // The saved typo opens its agent's section, so the error is on screen.
    final Finder field = find.byKey(
      const ValueKey<String>('agent-arguments-claudeCode'),
    );
    expect(field, findsOneWidget);

    await save(tester);
    expect(
      find.textContaining('Remove --dangerously-skip-premissions'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey<String>('save-project')), findsOneWidget);

    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('an unconfigured control plane says so instead of hiding', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller,
            builder: (BuildContext context, Widget? child) => ProjectsTab(
              controller: controller,
              commandClient: _FakeCommandClient(configured: false),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Edit').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // The sheet has its own scrollable on top of the tab's list, so the target
    // has to be named — `scrollUntilVisible` refuses to guess between two.
    await tester.scrollUntilVisible(
      find.text('COMMAND BINDING'),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump();
    expect(find.textContaining('No control plane configured'), findsOneWidget);
    expect(find.text('HOSTS'), findsNothing);

    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  });
}

/// Answers from a table instead of a control plane, and records which host it
/// was asked about — the fake that proves the picker asks per host rather than
/// listing everything once.
class _FakeCommandClient implements CommandClient {
  _FakeCommandClient({this.configured = true});

  final bool configured;
  final List<String> workspacesFor = <String>[];

  @override
  bool get isConfigured => configured;

  @override
  Future<List<CommandHost>> hosts() async => const <CommandHost>[
    CommandHost(id: 'studio', label: 'Studio (macOS)'),
    CommandHost(id: 'rack-01', label: 'Rack 01'),
  ];

  @override
  Future<List<CommandWorkspace>> workspaces(String hostId) async {
    workspacesFor.add(hostId);
    return <CommandWorkspace>[
      CommandWorkspace(name: hostId == 'studio' ? 'capture' : 'command'),
    ];
  }

  // Binding never delivers anything, so the two writes are out of this fake's
  // scope — reaching them from the project editor would itself be the bug.
  @override
  Future<CommandBrief> putBrief({
    required String host,
    required String workspace,
    required String captureId,
    required String content,
  }) async => throw UnimplementedError();

  @override
  Future<CommandSession> startSession({
    required String host,
    required String workspace,
    required String briefId,
  }) async => throw UnimplementedError();

  @override
  Future<CommandBriefStatus> briefStatus(String briefId) async =>
      throw UnimplementedError();
}

/// Stands in for the native folder dialog, the way `_FakeRegistrar` stands in
/// for the OS hotkey table — the widget suite must not reach `file_picker`.
class _FakeDirectoryPicker implements DirectoryPicker {
  _FakeDirectoryPicker({this.chosen, this.available = true});

  final String? chosen;
  final bool available;
  final List<String?> initialDirectories = <String?>[];

  @override
  bool get isAvailable => available;

  @override
  Future<String?> pick({String? initialDirectory}) async {
    initialDirectories.add(initialDirectory);
    return chosen;
  }
}

class _FakeLauncher implements AgentSessionLauncher {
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
      detached: false,
    );
  }

  @override
  Future<void> attach(String sessionName) async {}
}
