import 'package:augustyniak_capture/features/projects/data/hybrid_agent_session_launcher.dart';
import 'package:augustyniak_capture/features/projects/data/native_agent_jobs.dart';
import 'package:augustyniak_capture/features/projects/domain/agent_session_launcher.dart';
import 'package:flutter_test/flutter_test.dart';

class _Named implements AgentSessionLauncher {
  _Named(this.name);

  final String name;
  int launches = 0;
  final List<String> attached = <String>[];

  @override
  Future<AgentSessionLaunchResult> launch(
    AgentSessionLaunchRequest request,
  ) async {
    launches++;
    return AgentSessionLaunchResult(
      sessionName: name,
      attachedToExistingSession: false,
    );
  }

  @override
  Future<void> attach(String sessionName) async => attached.add(sessionName);
}

void main() {
  test('the windowed host is resolved at each launch and attach', () async {
    final _Named herdr = _Named('herdr');
    final _Named zellij = _Named('zellij');
    AgentSessionLauncher active = herdr;
    final HybridAgentSessionLauncher hybrid = HybridAgentSessionLauncher(
      windowed: () => active,
      // Never reached by a windowed request.
      jobs: NativeAgentJobs(jobsRoot: () => throw StateError('unused')),
    );
    const AgentSessionLaunchRequest request = AgentSessionLaunchRequest(
      projectId: 'p',
      projectName: 'P',
      repoPath: '/x',
      agent: ProjectAgent.claude,
    );

    expect((await hybrid.launch(request)).sessionName, 'herdr');
    active = zellij;
    expect((await hybrid.launch(request)).sessionName, 'zellij');
    await hybrid.attach('s1');

    expect(herdr.launches, 1);
    expect(zellij.launches, 1);
    expect(zellij.attached, <String>['s1']);
    expect(herdr.attached, isEmpty);
  });
}
