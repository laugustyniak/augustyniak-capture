import 'dart:io';

import 'package:augustyniak_capture/features/projects/domain/agent_session_launcher.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/data/project_agent_handoff.dart';
import 'package:augustyniak_capture/features/recordings/domain/agent_handoff.dart';
import 'package:flutter_test/flutter_test.dart';

class _NoLauncher implements AgentSessionLauncher {
  @override
  Future<AgentSessionLaunchResult> launch(AgentSessionLaunchRequest request) =>
      throw UnimplementedError();

  @override
  Future<void> attach(String sessionName) async {}
}

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('primary-resolver-'));
  tearDown(() => root.deleteSync(recursive: true));

  ProjectAgentHandoff handoff({
    AgentKind? projectDefault,
    AgentKind? Function()? primaryAgent,
    bool scratch = false,
  }) => ProjectAgentHandoff(
    projectById: (String id) => id == 'p1'
        ? Project(
            id: 'p1',
            name: 'Acme',
            repoPath: root.path,
            defaultAgent: projectDefault,
          )
        : null,
    launcher: _NoLauncher(),
    sessionsRoot: scratch ? () => root : null,
    primaryAgent: primaryAgent,
  );

  List<String> defaults(ProjectAgentHandoff h, [String? projectId = 'p1']) =>
      <String>[
        for (final HandoffAgent a in h.agentsFor(projectId))
          if (a.isDefault) a.id,
      ];

  // AC-2
  test('AC-2: primaryAgent is the default when the project has none', () {
    final ProjectAgentHandoff h = handoff(
      primaryAgent: () => AgentKind.opencode,
    );
    expect(defaults(h), <String>['opencode']);
  });

  // AC-2
  test('AC-2: the project default wins over primaryAgent', () {
    final ProjectAgentHandoff h = handoff(
      projectDefault: AgentKind.antigravity,
      primaryAgent: () => AgentKind.codex,
    );
    expect(defaults(h), <String>['antigravity']);
  });

  // AC-2
  test('AC-2: neither set means no default, as before', () {
    expect(defaults(handoff()), isEmpty);
    expect(defaults(handoff(primaryAgent: () => null)), isEmpty);
  });

  // AC-2
  test('AC-2: the resolver is read per call, not snapshotted', () {
    AgentKind? primary = AgentKind.codex;
    final ProjectAgentHandoff h = handoff(primaryAgent: () => primary);
    expect(defaults(h), <String>['codex']);
    primary = AgentKind.claudeCode;
    expect(defaults(h), <String>['claudeCode']);
    primary = null;
    expect(defaults(h), isEmpty);
  });

  // AC-2
  test('AC-2: a scratch capture with no project gets the primary agent', () {
    final ProjectAgentHandoff h = handoff(
      scratch: true,
      primaryAgent: () => AgentKind.geminiCli,
    );
    expect(defaults(h, null), <String>['geminiCli']);
  });

  // AC-2
  test('AC-2: all agents are still listed, exactly one default', () {
    final ProjectAgentHandoff h = handoff(primaryAgent: () => AgentKind.codex);
    expect(h.agentsFor('p1'), hasLength(AgentKind.values.length));
    expect(defaults(h), hasLength(1));
  });
}
