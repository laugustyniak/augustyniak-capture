import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../data/projects_repository.dart';
import '../domain/agent_session_launcher.dart';
import '../domain/project.dart';

/// Owns the durable project collection and the transient active-project and
/// launch state used by the Projects tab.
class ProjectsController extends ChangeNotifier {
  ProjectsController({
    ProjectsRepository? repository,
    AgentSessionLauncher? launcher,
    Uuid uuid = const Uuid(),
  }) : _repository = repository ?? ProjectsRepository(),
       _launcher = launcher,
       _uuid = uuid;

  final ProjectsRepository _repository;
  final AgentSessionLauncher? _launcher;
  final Uuid _uuid;

  List<Project> _projects = const <Project>[];
  String? _activeProjectId;
  String? _error;
  bool _isLoading = false;
  final Set<String> _launchesInProgress = <String>{};
  // `applySyncedProjects`/`applySyncedProjectDelete` are reachable from the
  // unawaited launch-run sync after this controller's owning widget — and
  // this controller — has been disposed. Guarded the same way
  // `RecordingsController` guards its own `notifyListeners` calls.
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  List<Project> get projects => List<Project>.unmodifiable(_projects);
  String? get activeProjectId => _activeProjectId;
  String? get error => _error;
  bool get isLoading => _isLoading;
  bool get canLaunch => _launcher != null;

  Project? get activeProject {
    for (final Project project in _projects) {
      if (project.id == _activeProjectId) return project;
    }
    return null;
  }

  bool isLaunching(String projectId, AgentKind agent) =>
      _launchesInProgress.contains(_launchKey(projectId, agent));

  Future<void> initialize() async {
    _isLoading = true;
    _error = null;
    if (!_disposed) notifyListeners();
    try {
      _projects = await _repository.loadAll();
      _activeProjectId = _resolveActive(
        _projects,
        _repository.loadedActiveProjectId,
      );
    } catch (exception) {
      _error = exception.toString();
    } finally {
      _isLoading = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<Project> create({
    required String name,
    required String repoPath,
    String? description,
    String? sessionName,
    AgentKind? defaultAgent,
    Map<AgentKind, AgentSettings> agentSettings =
        const <AgentKind, AgentSettings>{},
    String? commandHost,
    String? commandWorkspace,
    String? hermesProfile,
  }) async {
    final Project project = _bind(
      Project(
        id: _uuid.v4(),
        name: _required(name, 'Project name'),
        repoPath: _required(repoPath, 'Repository path'),
        description: _optional(description),
        sessionName: _optional(sessionName),
        defaultAgent: defaultAgent,
        agentSettings: Map<AgentKind, AgentSettings>.unmodifiable(agentSettings),
      ),
      host: commandHost,
      workspace: commandWorkspace,
      hermesProfile: hermesProfile,
      previous: null,
    );
    final String nextActive = _activeProjectId ?? project.id;
    await _save(<Project>[..._projects, project], activeProjectId: nextActive);
    return project;
  }

  Future<void> update({
    required Project project,
    required String name,
    required String repoPath,
    String? description,
    String? sessionName,
    AgentKind? defaultAgent,
    Map<AgentKind, AgentSettings>? agentSettings,
    String? commandHost,
    String? commandWorkspace,
    String? hermesProfile,
  }) async {
    if (!_projects.any((Project item) => item.id == project.id)) {
      throw StateError('Project ${project.id} no longer exists.');
    }
    final Project replacement = _bind(
      Project(
        id: project.id,
        name: _required(name, 'Project name'),
        repoPath: _required(repoPath, 'Repository path'),
        description: _optional(description),
        sessionName: _optional(sessionName),
        defaultAgent: defaultAgent,
        agentSettings: Map<AgentKind, AgentSettings>.unmodifiable(
          agentSettings ?? project.agentSettings,
        ),
      ),
      host: commandHost,
      workspace: commandWorkspace,
      hermesProfile: hermesProfile,
      previous: project,
    );
    await _save(
      _projects
          .map((Project item) => item.id == project.id ? replacement : item)
          .toList(),
      activeProjectId: _activeProjectId,
    );
  }

  /// Applies a `(host, workspace)` pair to [project], stamping [commandBoundAt]
  /// only when the pair actually changed.
  ///
  /// Re-stamping on every unrelated save — a renamed project, a corrected repo
  /// path — would make the timestamp measure the last edit rather than the age
  /// of the binding, which is the one question it exists to answer. Half a pair
  /// clears the binding rather than storing it: see [Project.isBoundToCommand].
  static Project _bind(
    Project project, {
    required String? host,
    required String? workspace,
    required String? hermesProfile,
    required Project? previous,
  }) {
    final String? boundHost = _optional(host);
    final String? boundWorkspace = _optional(workspace);
    if (boundHost == null || boundWorkspace == null) {
      // Command wins when both are given; without it, Hermes may bind. A null
      // profile clears it, so the caller passes the current one to keep it.
      final String? profile = _optional(hermesProfile);
      return profile == null
          ? project.copyWith(
              clearCommandBinding: true,
              clearHermesBinding: true,
            )
          : project.copyWith(
              clearCommandBinding: true,
              hermesProfile: profile,
            );
    }
    final bool unchanged =
        previous?.commandHost == boundHost &&
        previous?.commandWorkspace == boundWorkspace;
    return project.copyWith(
      clearHermesBinding: true,
      commandHost: boundHost,
      commandWorkspace: boundWorkspace,
      commandBoundAt: unchanged ? previous?.commandBoundAt : DateTime.now(),
    );
  }

  Future<void> delete(String id) async {
    if (!_projects.any((Project item) => item.id == id)) return;
    final List<Project> remaining = _projects
        .where((Project item) => item.id != id)
        .toList();
    await _save(
      remaining,
      activeProjectId: _resolveActive(remaining, _activeProjectId),
    );
  }

  /// The project captures inherit: [candidate] when it is in [projects],
  /// otherwise the oldest project. Null only when there is no project at all,
  /// so a capture is never filed under nothing while one exists to hold it.
  static String? _resolveActive(List<Project> projects, String? candidate) {
    if (projects.any((Project item) => item.id == candidate)) return candidate;
    return projects.isEmpty ? null : projects.first.id;
  }

  /// A Supabase pull's upserted rows, applied through the same funnel every
  /// other mutation here uses — merge by id into `_projects`, then `_save`
  /// — rather than through a second `ProjectsRepository` instance writing
  /// underneath this controller. That second-writer shape is exactly what
  /// let a pulled project vanish the next time this controller saved: its
  /// own next `create`/`update`/`select` would rewrite `projects.json` from
  /// its `_projects`, which the other writer never touched. See
  /// `docs/architecture/sync.md`.
  ///
  /// An existing id is replaced in place (keeping its position); a new one
  /// is appended, the same order `create` already builds.
  Future<void> applySyncedProjects(List<Project> upserts) async {
    if (upserts.isEmpty) return;
    final Map<String, Project> byId = <String, Project>{
      for (final Project p in _projects) p.id: p,
    };
    for (final Project p in upserts) {
      final Project? mine = byId[p.id];
      // Launch settings never travel (SyncRowCodec.project): an existing
      // project keeps this device's own and a new one starts with none.
      final Project incoming = p.copyWith(
        agentSettings: mine?.agentSettings ?? const <AgentKind, AgentSettings>{},
        clearHermesBinding: true,
      );
      byId[p.id] = mine?.hermesProfile == null
          ? incoming
          : incoming.copyWith(hermesProfile: mine!.hermesProfile);
    }
    await _save(byId.values.toList(), activeProjectId: _activeProjectId);
  }

  /// A pulled tombstone. Identical to [delete] — including its tolerance of
  /// an id this device never had, which is the `SyncApplier` contract's
  /// "every `delete*` no-ops on an unknown id" — kept as its own name so a
  /// sync-originated removal reads distinctly from a user's own delete
  /// wherever this is called from.
  Future<void> applySyncedProjectDelete(String id) => delete(id);

  Future<void> select(String? projectId) async {
    if (projectId != null &&
        !_projects.any((Project item) => item.id == projectId)) {
      throw ArgumentError.value(projectId, 'projectId', 'Unknown project');
    }
    if (_activeProjectId == projectId) return;
    await _save(_projects, activeProjectId: projectId);
  }

  /// Start the agent's session for [project], or attach to the running one.
  ///
  /// [detached] starts it in the background with no window; the result says
  /// which session to attach to, and [attach] opens it. Returns the launcher's
  /// result so the card can say whether a window opened, a session was
  /// started in the background, or an existing one was found; null when a
  /// launch for this pair is already in flight.
  Future<AgentSessionLaunchResult?> launch(
    Project project,
    AgentKind agent, {
    bool detached = false,
    String? prompt,
  }) async {
    final AgentSessionLauncher? launcher = _launcher;
    if (launcher == null) {
      throw StateError('No agent session launcher is configured.');
    }
    final String key = _launchKey(project.id, agent);
    if (!_launchesInProgress.add(key)) return null;
    _error = null;
    if (!_disposed) notifyListeners();
    try {
      final AgentSettings settings = project.settingsFor(agent);
      return await launcher.launch(
        AgentSessionLaunchRequest(
          projectId: project.id,
          projectName: project.name,
          repoPath: project.repoPath,
          agent: _launcherAgent(agent),
          sessionName: project.sessionName,
          arguments: _launchArguments(agent, settings),
          prompt: prompt ?? settings.initialPrompt,
          detached: detached,
        ),
      );
    } catch (exception) {
      _error = exception.toString();
      rethrow;
    } finally {
      _launchesInProgress.remove(key);
      if (!_disposed) notifyListeners();
    }
  }

  /// Open a terminal on the running session [sessionName]. Throws when it is
  /// not running or no terminal can open; the card shows the message.
  Future<void> attach(String sessionName) async {
    final AgentSessionLauncher? launcher = _launcher;
    if (launcher == null) {
      throw StateError('No agent session launcher is configured.');
    }
    // Same single-flight set as launch: a double tap must not open two windows.
    final String key = 'attach:$sessionName';
    if (!_launchesInProgress.add(key)) return;
    _error = null;
    try {
      await launcher.attach(sessionName);
    } catch (exception) {
      _error = exception.toString();
      rethrow;
    } finally {
      _launchesInProgress.remove(key);
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _save(
    List<Project> next, {
    required String? activeProjectId,
  }) async {
    _error = null;
    try {
      await _repository.saveAll(next, activeProjectId: activeProjectId);
      _projects = List<Project>.unmodifiable(next);
      _activeProjectId = activeProjectId;
      if (!_disposed) notifyListeners();
    } catch (exception) {
      _error = exception.toString();
      if (!_disposed) notifyListeners();
      rethrow;
    }
  }

  static String _required(String value, String label) {
    final String normalized = value.trim();
    if (normalized.isEmpty) throw ArgumentError('$label is required.');
    return normalized;
  }

  static String? _optional(String? value) {
    final String normalized = value?.trim() ?? '';
    return normalized.isEmpty ? null : normalized;
  }

  static String _launchKey(String projectId, AgentKind agent) =>
      '$projectId:${agent.name}';

  static ProjectAgent _launcherAgent(AgentKind agent) => switch (agent) {
    AgentKind.codex => ProjectAgent.codex,
    AgentKind.claudeCode => ProjectAgent.claude,
    AgentKind.antigravity => ProjectAgent.antigravity,
    AgentKind.geminiCli => ProjectAgent.gemini,
    AgentKind.opencode => ProjectAgent.opencode,
  };

  static List<String> _launchArguments(
    AgentKind agent,
    AgentSettings settings,
  ) => <String>[
    ...settings.additionalArgs,
    if (settings.skipPermissions)
      ..._launcherAgent(agent).skipPermissionsArguments,
  ];
}
