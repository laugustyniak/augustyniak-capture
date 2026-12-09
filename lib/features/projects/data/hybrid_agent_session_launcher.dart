import '../domain/agent_session_launcher.dart';
import '../domain/native_agent_types.dart';
import 'native_agent_jobs.dart';

/// Uses native jobs for background work and the configured session host
/// (Herdr or Zellij) for windows.
class HybridAgentSessionLauncher implements AgentSessionLauncher {
  HybridAgentSessionLauncher({
    required AgentSessionLauncher Function() windowed,
    required NativeAgentJobs jobs,
  }) : _windowed = windowed,
       _jobs = jobs;

  /// A resolver, not a snapshot: a Config change reaches the next launch and
  /// never redirects one already in flight.
  final AgentSessionLauncher Function() _windowed;
  final NativeAgentJobs _jobs;

  @override
  Future<AgentSessionLaunchResult> launch(
    AgentSessionLaunchRequest request,
  ) async {
    if (!request.detached) return _windowed().launch(request);
    final NativeAgentJobHandle job = await _jobs.launch(request);
    return AgentSessionLaunchResult(
      sessionName: job.id,
      attachedToExistingSession: false,
      detached: true,
      job: job,
    );
  }

  @override
  Future<void> attach(String sessionName) => _windowed().attach(sessionName);
}
