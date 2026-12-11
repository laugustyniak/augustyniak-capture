import 'route_record.dart';

/// What the Hermes board says about one task.
class HermesTaskStatus {
  const HermesTaskStatus({required this.state, required this.summary});

  /// The task's status mapped onto [CommandState], or null when it has no
  /// counterpart (archived, or a status a newer Hermes added). Null leaves the
  /// state the app already holds.
  final CommandState? state;

  /// The task's `latest_summary`, when the agent wrote one.
  final String? summary;
}

/// Reads back what became of a task created on the Hermes board.
///
/// The seam shape: a default that degrades, the real implementation in `data/`.
abstract interface class HermesStatusClient {
  /// Throws [HermesTaskGoneException] when Hermes no longer has the task, and
  /// any other error when it could not be asked (retry later).
  Future<HermesTaskStatus> status(String taskId);
}

class DisabledHermesStatusClient implements HermesStatusClient {
  const DisabledHermesStatusClient();

  @override
  Future<HermesTaskStatus> status(String taskId) async {
    throw StateError('Hermes is not configured on this install.');
  }
}

/// The one failure that will not come right by waiting: Hermes has no such
/// task, so asking again only repeats the answer.
class HermesTaskGoneException implements Exception {
  const HermesTaskGoneException(this.taskId);

  final String taskId;

  @override
  String toString() => 'Hermes no longer has task $taskId.';
}

/// Whether [id] has the shape of a Hermes task id (`t_8cea0ece`). It goes into
/// argv, so anything a parser could read as an option never qualifies.
bool isSafeHermesTaskId(String id) => RegExp(r'^t_[0-9a-z]+$').hasMatch(id);
