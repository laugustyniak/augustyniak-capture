import 'dart:io';

import 'package:augustyniak_capture/features/projects/data/projects_repository.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/projects/presentation/projects_controller.dart';
import 'package:augustyniak_capture/features/projects/presentation/projects_tab.dart';
import 'package:augustyniak_capture/features/settings/domain/session_host.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Same polling rule as `projects_tab_test.dart`: wait for the save to land,
/// never for a number of rounds to go by.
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

  const Key field = ValueKey<String>('project-hermes-profile-field');
  const Key saveKey = ValueKey<String>('save-project');

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'augustyniak-capture-hermes-editor-',
    );
    controller = ProjectsController(
      repository: ProjectsRepository(directoryProvider: () async => directory),
    );
    await controller.initialize();
    await controller.create(name: 'Acme', repoPath: '/work/acme');
  });

  tearDown(() async {
    controller.dispose();
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  Future<void> openEditor(
    WidgetTester tester, {
    required bool hermesAvailable,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller,
            builder: (BuildContext context, Widget? child) => ProjectsTab(
              controller: controller,
              sessionHost: SessionHost.zellij,
              hermesAvailable: hermesAvailable,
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
    await tester.ensureVisible(find.byKey(saveKey));
    await tester.pump();
    await tester.tap(find.byKey(saveKey));
    await tester.pump();
  }

  Future<void> revealField(WidgetTester tester) async {
    await tester.scrollUntilVisible(
      find.byKey(field),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump();
  }

  testWidgets(
    'the HERMES PROFILE field is hidden while Hermes is unavailable',
    (WidgetTester tester) async {
      await openEditor(tester, hermesAvailable: false);

      expect(find.byKey(field), findsNothing);
      expect(find.text('HERMES PROFILE'), findsNothing);
    },
  );

  testWidgets('the field is offered, empty, once Hermes is available', (
    WidgetTester tester,
  ) async {
    await openEditor(tester, hermesAvailable: true);

    await revealField(tester);

    expect(find.text('HERMES PROFILE'), findsOneWidget);
    expect(
      tester.widget<TextFormField>(find.byKey(field)).controller?.text,
      '',
    );
  });

  testWidgets('a profile that is not a name is refused and nothing is saved', (
    WidgetTester tester,
  ) async {
    await openEditor(tester, hermesAvailable: true);
    await revealField(tester);

    await tester.enterText(find.byKey(field), '--assignee');
    await save(tester);
    await tester.pump(const Duration(milliseconds: 300));

    // The sheet is still open, on the field that is wrong.
    expect(find.byKey(saveKey), findsOneWidget);
    expect(find.byKey(field), findsOneWidget);
    expect(controller.projects.single.hermesProfile, isNull);
  });

  testWidgets('a valid profile is stored on the project', (
    WidgetTester tester,
  ) async {
    await openEditor(tester, hermesAvailable: true);
    await revealField(tester);

    await tester.enterText(find.byKey(field), 'my-profile.2');
    await save(tester);
    await _untilIo(
      tester,
      () => controller.projects.single.hermesProfile != null,
    );

    expect(controller.projects.single.hermesProfile, 'my-profile.2');
    expect(controller.projects.single.isBoundToHermes, isTrue);
  });

  testWidgets('clearing the field unbinds the project', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      await controller.update(
        project: controller.projects.single,
        name: 'Acme',
        repoPath: '/work/acme',
        hermesProfile: 'research',
      );
    });
    await openEditor(tester, hermesAvailable: true);
    await revealField(tester);
    expect(
      tester.widget<TextFormField>(find.byKey(field)).controller?.text,
      'research',
    );

    await tester.enterText(find.byKey(field), '');
    await save(tester);
    await _untilIo(
      tester,
      () => controller.projects.single.hermesProfile == null,
    );

    expect(controller.projects.single.hermesProfile, isNull);
  });
}
