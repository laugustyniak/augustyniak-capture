import 'dart:io';

import 'package:augustyniak_capture/app/ui_kit.dart';
import 'package:augustyniak_capture/features/projects/domain/agent_session_launcher.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/data/project_agent_handoff.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/handoff_sheet.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/settings/domain/session_host.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/harness.dart';

class _FakeLauncher implements AgentSessionLauncher {
  final List<AgentSessionLaunchRequest> requests =
      <AgentSessionLaunchRequest>[];

  @override
  Future<AgentSessionLaunchResult> launch(
    AgentSessionLaunchRequest request,
  ) async {
    requests.add(request);
    return AgentSessionLaunchResult(
      sessionName: 'session-${request.agent.executable}',
      attachedToExistingSession: false,
      detached: request.detached,
    );
  }

  @override
  Future<void> attach(String sessionName) async {}
}

void main() {
  late Directory appDir;
  late Directory repoA;
  late Directory repoB;
  late Directory sessions;

  setUp(() {
    appDir = Directory.systemTemp.createTempSync('sheet-host-app-');
    repoA = Directory.systemTemp.createTempSync('sheet-host-repo-a-');
    repoB = Directory.systemTemp.createTempSync('sheet-host-repo-b-');
    sessions = Directory('${appDir.path}/sessions');
  });

  tearDown(() {
    appDir.deleteSync(recursive: true);
    repoA.deleteSync(recursive: true);
    repoB.deleteSync(recursive: true);
  });

  Future<RecordingsController> build(
    _FakeLauncher launcher, {
    SessionHost host = SessionHost.zellij,
    String? projectId,
    String? activeProjectId,
    List<Project> extraProjects = const <Project>[],
    Object? saveError,
  }) async {
    final List<Project> projects = <Project>[
      Project(id: 'pA', name: 'Alpha', repoPath: repoA.path),
      Project(id: 'pB', name: 'Beta', repoPath: repoB.path),
      ...extraProjects,
    ];
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      repository: FakeRecordingsRepository(
        appDir,
        seed: <Recording>[
          makeRecording(id: 'r1', projectId: projectId, transcript: 'Body.'),
        ],
        saveError: saveError,
      ),
      sessionHost: host,
      projectsResolver: () => projects,
      agentHandoff: ProjectAgentHandoff(
        projectById: (String id) =>
            projects.where((Project p) => p.id == id).firstOrNull,
        launcher: launcher,
        sessionsRoot: () => sessions,
      ),
    );
    controller.activeProjectId = activeProjectId;
    return controller;
  }

  Future<void> open(
    WidgetTester tester,
    RecordingsController controller,
  ) async {
    await tester.pumpWidget(
      hostTab(
        () => Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => showHandoffSheet(
              context,
              controller: controller,
              recording: controller.recordings.single,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  /// The launch writes a brief to the real filesystem, which the fake-async
  /// zone does not pump; poll for the fact instead of counting rounds.
  Future<void> settle(WidgetTester tester, bool Function() until) async {
    final Stopwatch waited = Stopwatch()..start();
    while (!until() && waited.elapsed < const Duration(seconds: 10)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('under Herdr the window mode is the default and says HERDR', (
    WidgetTester tester,
  ) async {
    final _FakeLauncher launcher = _FakeLauncher();
    final RecordingsController controller = await build(
      launcher,
      host: SessionHost.herdr,
      projectId: 'pA',
    );

    await open(tester, controller);

    expect(find.text('HERDR'), findsOneWidget);
    expect(find.text('BACKGROUND JOB'), findsOneWidget);
    expect(find.text('DETACHED · NO ZELLIJ'), findsNothing);
    expect(find.text('WINDOW · ZELLIJ'), findsNothing);

    await tester.ensureVisible(find.text('LAUNCH SESSION'));
    await tester.tap(find.text('LAUNCH SESSION'));
    await settle(tester, () => launcher.requests.isNotEmpty);

    expect(launcher.requests.single.detached, isFalse);
  });

  testWidgets('under Zellij the labels and the default are unchanged', (
    WidgetTester tester,
  ) async {
    final _FakeLauncher launcher = _FakeLauncher();
    final RecordingsController controller = await build(
      launcher,
      projectId: 'pA',
    );

    await open(tester, controller);

    expect(find.text('DETACHED · NO ZELLIJ'), findsOneWidget);
    expect(find.text('WINDOW · ZELLIJ'), findsOneWidget);
    expect(find.text('HERDR'), findsNothing);
    expect(find.text('BACKGROUND JOB'), findsNothing);

    await tester.ensureVisible(find.text('LAUNCH SESSION'));
    await tester.tap(find.text('LAUNCH SESSION'));
    await settle(tester, () => launcher.requests.isNotEmpty);

    expect(launcher.requests.single.detached, isTrue);
  });

  testWidgets(
    'picking a project for a projectless capture assigns it and runs there',
    (WidgetTester tester) async {
      final _FakeLauncher launcher = _FakeLauncher();
      final RecordingsController controller = await build(
        launcher,
        host: SessionHost.herdr,
      );

      await open(tester, controller);
      // Nothing is active and the capture has no project: scratch is the
      // honest preselection, and the line says where it runs.
      expect(find.textContaining('Runs in a scratch folder'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('handoff-project-pB')),
      );
      await tester.pump();
      expect(find.text('Runs in ${repoB.path}'), findsOneWidget);
      expect(find.textContaining('scratch folder:'), findsNothing);

      await tester.ensureVisible(find.text('LAUNCH SESSION'));
      await tester.tap(find.text('LAUNCH SESSION'));
      await settle(
        tester,
        () =>
            launcher.requests.isNotEmpty &&
            controller.recordings.single.isProcessedByUser,
      );

      expect(controller.recordings.single.projectId, 'pB');
      expect(launcher.requests.single.repoPath, repoB.path);
      expect(launcher.requests.single.projectId, 'pB');
    },
  );

  testWidgets('the active project is preselected for a projectless capture', (
    WidgetTester tester,
  ) async {
    final _FakeLauncher launcher = _FakeLauncher();
    final RecordingsController controller = await build(
      launcher,
      activeProjectId: 'pA',
    );

    await open(tester, controller);
    expect(find.text('Runs in ${repoA.path}'), findsOneWidget);

    await tester.ensureVisible(find.text('LAUNCH SESSION'));
    await tester.tap(find.text('LAUNCH SESSION'));
    await settle(tester, () => launcher.requests.isNotEmpty);

    expect(controller.recordings.single.projectId, 'pA');
    expect(launcher.requests.single.repoPath, repoA.path);
  });

  testWidgets('scratch stays selectable and assigns no project', (
    WidgetTester tester,
  ) async {
    final _FakeLauncher launcher = _FakeLauncher();
    final RecordingsController controller = await build(
      launcher,
      activeProjectId: 'pA',
    );

    await open(tester, controller);
    await tester.tap(
      find.byKey(const ValueKey<String>('handoff-project-scratch')),
    );
    await tester.pump();
    expect(
      find.textContaining('Runs in a scratch folder: ${sessions.path}'),
      findsOneWidget,
    );

    await tester.ensureVisible(find.text('LAUNCH SESSION'));
    await tester.tap(find.text('LAUNCH SESSION'));
    await settle(tester, () => launcher.requests.isNotEmpty);

    expect(controller.recordings.single.projectId, isNull);
    expect(launcher.requests.single.repoPath, '${sessions.path}/r1');
  });

  testWidgets('a capture with its own project keeps it and has no scratch', (
    WidgetTester tester,
  ) async {
    final _FakeLauncher launcher = _FakeLauncher();
    final RecordingsController controller = await build(
      launcher,
      projectId: 'pB',
      activeProjectId: 'pA',
    );

    await open(tester, controller);

    expect(find.text('Runs in ${repoB.path}'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('handoff-project-scratch')),
      findsNothing,
    );
  });

  testWidgets('a failed assignment launches nothing, says why and resets', (
    WidgetTester tester,
  ) async {
    final _FakeLauncher launcher = _FakeLauncher();
    final RecordingsController controller = await build(
      launcher,
      host: SessionHost.herdr,
      saveError: const FileSystemException('disk full'),
    );

    await open(tester, controller);
    await tester.tap(find.byKey(const ValueKey<String>('handoff-project-pB')));
    await tester.pump();
    await tester.ensureVisible(find.text('LAUNCH SESSION'));
    await tester.tap(find.text('LAUNCH SESSION'));
    await settle(tester, () => find.byType(ErrorBanner).evaluate().isNotEmpty);

    expect(find.textContaining('disk full'), findsOneWidget);
    expect(launcher.requests, isEmpty);
    // Rolled back, and not stuck busy: the button is a button again.
    expect(controller.recordings.single.projectId, isNull);
    expect(find.text('LAUNCHING…'), findsNothing);
    expect(find.text('LAUNCH SESSION'), findsOneWidget);
  });

  group('which projects a handoff may use', () {
    final Project bound = Project(
      id: 'pBound',
      name: 'Bound',
      repoPath: '/somewhere',
      commandHost: 'host',
      commandWorkspace: 'workspace',
    );
    final Project noRepo = Project(id: 'pNone', name: 'None', repoPath: '  ');

    test(
      'handoffProjects drops Command-bound and repository-less ones',
      () async {
        final RecordingsController controller = await build(
          _FakeLauncher(),
          extraProjects: <Project>[bound, noRepo],
        );

        expect(controller.handoffProjects().map((Project p) => p.id), <String>[
          'pA',
          'pB',
        ]);
      },
    );

    test('a capture bound to Command gets no picker', () async {
      final RecordingsController controller = await build(
        _FakeLauncher(),
        projectId: 'pBound',
        extraProjects: <Project>[bound],
      );

      expect(
        controller.canPickHandoffProject(controller.recordings.single),
        isFalse,
      );
    });

    test('a projectless capture does get one', () async {
      final RecordingsController controller = await build(_FakeLauncher());

      expect(
        controller.canPickHandoffProject(controller.recordings.single),
        isTrue,
      );
    });
  });
}
