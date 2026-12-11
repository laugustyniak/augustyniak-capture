import 'dart:convert';

import '../../projects/data/executable_resolver.dart';
import '../../projects/data/process_runner.dart';
import '../../projects/domain/agent_session_launcher.dart';
import '../../projects/domain/project.dart';
import '../domain/capture_prompt.dart';
import '../domain/capture_router.dart';
import '../domain/hermes_status_client.dart';
import '../domain/route_record.dart';

/// Creates a capture as a task on this machine's Hermes kanban board, for the
/// profile the project is bound to; Hermes' own dispatcher picks it up.
///
/// Same rules as every destination behind `CaptureRouter`: delivery first, and
/// a throw leaves the capture open and retryable. The retry is safe because
/// the capture id is the task's `--idempotency-key`, so a second create returns
/// the task the first one made. A failed send appends no route, so its retry
/// keeps that key; a follow-up after REPLY has one more route and gets
/// `<id>-<deliveries>`, a new task rather than the first one handed back.
///
/// Process arguments are a list, never a shell string, and nothing capture-
/// derived can be read as an option: the title is a positional that is
/// disarmed when it starts with a dash, and the body is one `--body=<text>`.
class HermesRouter implements CaptureRouter {
  const HermesRouter({
    required Project? Function(String projectId) projectById,
    required ProcessRunner runner,
    required ExecutableResolver executables,
    required bool Function() available,
  }) : _projectById = projectById,
       _runner = runner,
       _executables = executables,
       _available = available;

  final Project? Function(String projectId) _projectById;
  final ProcessRunner _runner;
  final ExecutableResolver _executables;

  /// Whether `hermes` exists on this machine. A resolver, because it is found
  /// asynchronously after the controller is built.
  final bool Function() _available;

  Project? _resolve(String? projectId) {
    if (!_available() || projectId == null || projectId.isEmpty) return null;
    final Project? project = _projectById(projectId);
    return project != null && project.isBoundToHermes ? project : null;
  }

  /// Configuration, never a process: the card gates its button on this in
  /// `build`.
  @override
  bool canRoute(String? projectId) => _resolve(projectId) != null;

  @override
  RouteKind? resolvedKind(RoutedCapture capture) =>
      _resolve(capture.projectId) == null ? null : RouteKind.hermes;

  static String _titleFor(RoutedCapture capture) {
    final String own = capture.rawTitle?.trim() ?? '';
    if (own.isNotEmpty) return own;
    for (final String line in const LineSplitter().convert(capture.body)) {
      if (line.trim().isNotEmpty) return line.trim();
    }
    return 'Capture';
  }

  @override
  Future<RouteRecord> route(RoutedCapture capture) async {
    final Project? project = _resolve(capture.projectId);
    if (project == null) throw const CaptureRoutingUnavailableException();

    final String? hermes = await _executables.resolve('hermes');
    if (hermes == null) {
      throw StateError('The `hermes` command was not found on this machine.');
    }
    final String profile = project.hermesProfile!.trim();
    final String repoPath = project.repoPath.trim();
    final String key = capture.deliveries == 0
        ? capture.id
        : '${capture.id}-${capture.deliveries}';

    final CommandResult result = await _runner.run(hermes, <String>[
      'kanban',
      'create',
      ProjectAgent.disarmOptionLookalike(_titleFor(capture)),
      '--body=${capturePrompt(capture)}',
      '--assignee',
      profile,
      '--idempotency-key=$key',
      // An autonomous worker never starts in the main checkout.
      if (repoPath.isNotEmpty) ...<String>['--workspace', 'worktree:$repoPath'],
      '--json',
    ]);
    if (result.exitCode != 0) {
      final String detail = result.stderr.trim();
      throw StateError(
        'Hermes could not create the task (exit ${result.exitCode})'
        '${detail.isEmpty ? '' : ': $detail'}',
      );
    }
    final String? taskId = _taskId(result.stdout);
    if (taskId == null) {
      throw StateError('Hermes created no task id; nothing was recorded.');
    }

    return RouteRecord(
      at: DateTime.now(),
      kind: RouteKind.hermes,
      target: 'hermes · $profile · $taskId',
      outcome: RouteOutcome(
        briefId: taskId,
        state: CommandState.submitted,
        checkedAt: DateTime.now(),
      ),
    );
  }

  static String? _taskId(String stdout) {
    try {
      final Object? json = jsonDecode(stdout);
      final Object? id = json is Map ? json['id'] : null;
      return id is String && isSafeHermesTaskId(id) ? id : null;
    } on FormatException {
      return null;
    }
  }
}
