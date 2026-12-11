import 'dart:convert';

import '../../projects/data/executable_resolver.dart';
import '../../projects/data/process_runner.dart';
import '../domain/hermes_status_client.dart';
import '../domain/route_record.dart';

/// Reads a task's status with `hermes kanban show <id> --json`.
class HermesCliStatusClient implements HermesStatusClient {
  const HermesCliStatusClient({
    required ProcessRunner runner,
    required ExecutableResolver executables,
  }) : _runner = runner,
       _executables = executables;

  final ProcessRunner _runner;
  final ExecutableResolver _executables;

  /// Hermes statuses folded onto the existing states, so no new enum value
  /// reaches a row an older build must read. `archived` and anything newer map
  /// to null: the state the app already holds stays.
  static const Map<String, CommandState> _states = <String, CommandState>{
    'triage': CommandState.submitted,
    'todo': CommandState.submitted,
    'ready': CommandState.submitted,
    'scheduled': CommandState.submitted,
    'running': CommandState.inProgress,
    'blocked': CommandState.blocked,
    'done': CommandState.done,
    'review': CommandState.needsReview,
  };

  @override
  Future<HermesTaskStatus> status(String taskId) async {
    if (!isSafeHermesTaskId(taskId)) {
      throw ArgumentError.value(taskId, 'taskId', 'Not a Hermes task id');
    }
    final String? hermes = await _executables.resolve('hermes');
    if (hermes == null) {
      throw StateError('The `hermes` command was not found on this machine.');
    }
    final CommandResult result = await _runner.run(hermes, <String>[
      'kanban',
      'show',
      taskId,
      '--json',
    ]);
    if (result.exitCode != 0) {
      final String detail = result.stderr.trim();
      if (detail.startsWith('no such task')) {
        throw HermesTaskGoneException(taskId);
      }
      throw StateError(
        'hermes kanban show failed (exit ${result.exitCode})'
        '${detail.isEmpty ? '' : ': $detail'}',
      );
    }
    final Object? json = jsonDecode(result.stdout);
    if (json is! Map) {
      throw const FormatException('hermes kanban show printed no object');
    }
    final Object? task = json['task'];
    final Object? status = task is Map ? task['status'] : null;
    final Object? summary = json['latest_summary'];
    return HermesTaskStatus(
      state: status is String ? _states[status] : null,
      summary: summary is String && summary.trim().isNotEmpty
          ? summary.trim()
          : null,
    );
  }
}
