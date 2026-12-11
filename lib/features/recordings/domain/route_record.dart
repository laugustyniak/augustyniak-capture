import '../../projects/domain/native_agent_types.dart';

/// Where a capture was sent, and when.
///
/// The queue exists to move a thought somewhere — `CaptureCategory` is a set of
/// *routing destinations*, not topics. Until this existed nothing consumed that
/// classification: an item could be filed as `agentTask`, and the only way to
/// act on it was to copy the transcript by hand. `isProcessedByUser` was the
/// stand-in, and it recorded that something happened without recording *what*,
/// so "where did that thought go" was a question only the user's memory could
/// answer.
enum RouteKind {
  /// Appended to a markdown inbox inside the project's repository.
  file,

  /// Handed to a coding agent as the opening prompt of a session.
  agent,

  /// Delivered to the Command control plane as a brief, which then plans the
  /// work on a host in the fleet.
  ///
  /// **Not `agent`, and reusing it was considered and rejected.** That kind
  /// means a session was opened on this capture's own text; Command receives a
  /// brief and plans issues from it, on a machine this app does not own and
  /// with an outcome that comes back later. Collapsing the two would make the
  /// one line the card prints about a capture say the same thing about two
  /// materially different journeys.
  ///
  /// The cost is stated rather than hidden: an older build reading a row with
  /// this kind drops it, because [fromName] refuses to guess. The capture
  /// survives; only its "where did it go" line does not.
  command,

  /// Sent to a general-purpose assistant — a web page, the system share sheet,
  /// the clipboard — rather than to anything this app can watch.
  ///
  /// **Not `agent`, and reusing it was considered and rejected.** That kind
  /// means a session was opened on this machine, in the capture's repository,
  /// and the app saw it start. Here nothing is opened that the app can see:
  /// `launchUrl` returning true means a browser opened, not that a prompt was
  /// sent, and a share sheet or a clipboard write confirms even less. Delivery
  /// is unconfirmed, which is why the capture is *not* closed by recording one.
  ///
  /// The cost is the same as [command] was accepted at: an older build reading
  /// a row with this kind drops it, because [fromName] refuses to guess.
  assistant,

  /// Closed by an external agent (over MCP `submit_decision`) that did the work
  /// itself, somewhere this app cannot see. [RouteRecord.target] is the agent's
  /// name and `decision.did` says what it did.
  ///
  /// **Not `agent`**: that kind means a session this app opened. The cost is
  /// the one [command] and [assistant] accepted: an older build reading a row
  /// with this kind drops it, because [fromName] refuses to guess.
  external,

  /// Created as a task on this machine's Hermes kanban board, for the profile
  /// the project is bound to; Hermes' dispatcher then picks it up.
  ///
  /// **Not `command`**: that kind means a brief on the Command control plane.
  /// Here the board is a local CLI and the outcome comes from `kanban show`.
  /// The cost is the one [command] accepted: an older build reading a row
  /// with this kind drops it, because [fromName] refuses to guess.
  hermes;

  /// Null for an unrecognised name, which drops that one row on load.
  ///
  /// Deliberately unlike [CaptureType.fromName], which defaults: there is no
  /// sensible destination to assume, and claiming a capture went to a file when
  /// a newer build sent it to something else would be a worse answer than
  /// admitting the row is unreadable. Only the row is lost — the rest of the
  /// item's history survives, the same rule the revisions log follows.
  static RouteKind? fromName(String? name) {
    for (final RouteKind kind in RouteKind.values) {
      if (kind.name == name) return kind;
    }
    return null;
  }
}

/// What the control plane says has become of a brief.
///
/// **Derived on the other side, cached here.** Command reads these states off
/// the issue labels it manages (`agent:todo` → [planned], `agent:in-progress` →
/// [inProgress], and so on), so there is no second source of truth about task
/// state — and fidelity is exactly label fidelity: a human closing an issue by
/// hand reads as [done], and claiming otherwise would need state nobody keeps.
enum CommandState {
  /// Filed, nothing has looked at it yet.
  submitted,

  /// Planned into issues.
  planned,

  /// Something is working on it.
  inProgress,

  /// Finished, by an agent or by a person.
  done,

  /// Stopped and waiting on something.
  blocked,

  /// Finished enough to want a human's eyes.
  needsReview;

  /// Null for a state this build does not know, which drops the whole outcome.
  ///
  /// Unlike [RouteKind], dropping costs nothing durable: an outcome is a cache
  /// of somebody else's state and the next poll refetches it. Guessing would be
  /// worse than a blank line for one refresh — a capture shown as `done`
  /// because a newer build called it something else is a wrong answer that
  /// looks like a right one.
  static CommandState? fromName(String? name) {
    for (final CommandState state in CommandState.values) {
      if (state.name == name) return state;
    }
    return null;
  }
}

/// The result of a delivery, as of the last time anything asked.
///
/// Optional on [RouteRecord] and absent on every row written before it existed
/// — and absent, too, on a delivery to a destination that cannot report back.
/// `inbox.md` is a file; it has no state to fetch.
class RouteOutcome {
  RouteOutcome({
    required this.briefId,
    required this.state,
    required this.checkedAt,
    this.issues = const <int>[],
    this.prUrl,
    String? summary,
  }) : summary = _cappedSummary(summary);

  /// The longest summary kept. It syncs with the route row and sits on a card.
  static const int maxSummaryLength = 500;

  static String? _cappedSummary(String? value) {
    if (value == null) return null;
    final String trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    return trimmed.length > maxSummaryLength
        ? trimmed.substring(0, maxSummaryLength)
        : trimmed;
  }

  /// What the control plane calls this brief, and the key every later poll uses.
  final String briefId;

  final CommandState state;

  /// Issue numbers Command planned out of the brief.
  final List<int> issues;

  final String? prUrl;

  /// What the agent last wrote about the task (Hermes' `latest_summary`).
  /// Absent for a destination that has none, and the key stays out of the JSON
  /// then. Synced with the route row, capped at [maxSummaryLength].
  final String? summary;

  /// When this app last got an answer — **not** when the state changed.
  ///
  /// It is the difference between "nothing has happened" and "nobody has
  /// looked", which is the whole reason an unreachable aggregator keeps the
  /// last outcome rather than clearing it.
  final DateTime checkedAt;

  RouteOutcome copyWith({
    CommandState? state,
    List<int>? issues,
    String? prUrl,
    DateTime? checkedAt,
    String? summary,
  }) => RouteOutcome(
    briefId: briefId,
    state: state ?? this.state,
    issues: issues ?? this.issues,
    prUrl: prUrl ?? this.prUrl,
    checkedAt: checkedAt ?? this.checkedAt,
    summary: summary ?? this.summary,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'briefId': briefId,
    'state': state.name,
    'checkedAt': checkedAt.toIso8601String(),
    if (issues.isNotEmpty) 'issues': issues,
    if (prUrl != null) 'prUrl': prUrl,
    if (summary != null) 'summary': summary,
  };

  /// Null when the row cannot be trusted. The *record* survives that — only its
  /// outcome is dropped, so a capture still says where it went even when this
  /// build cannot read what became of it.
  static RouteOutcome? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final Object? briefId = json['briefId'];
    final CommandState? state = CommandState.fromName(json['state'] as String?);
    final Object? checkedAt = json['checkedAt'];
    if (briefId is! String || briefId.isEmpty || state == null) return null;
    final DateTime? parsed = checkedAt is String
        ? DateTime.tryParse(checkedAt)
        : null;
    if (parsed == null) return null;

    final Object? issues = json['issues'];
    final Object? prUrl = json['prUrl'];
    return RouteOutcome(
      briefId: briefId,
      state: state,
      checkedAt: parsed,
      issues: issues is List
          ? issues.whereType<int>().toList(growable: false)
          : const <int>[],
      prUrl: prUrl is String && prUrl.trim().isNotEmpty ? prUrl.trim() : null,
      summary: json['summary'] is String ? json['summary'] as String : null,
    );
  }
}

/// Whether [name] is a session name this app could have produced, and so one
/// that may go into `zellij attach <name>` as an argument and onto a card.
///
/// The launcher builds names from slugs, so a stored name that is anything
/// else — a leading dash that a parser would read as an option, whitespace,
/// a path — came from a hand-edited index, a synced row or an archive, not
/// from a launch. It is dropped on load, the same boundary rule record ids
/// get (#292); the route itself survives.
bool isSafeSessionName(String name) =>
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$').hasMatch(name);

/// Which rule proposed the destination a delivery followed, and why. Only these
/// fields travel with the row (and sync); the full facts the Switchboard rule
/// saw stay in the local `decisions.jsonl`.
///
/// [decidedBy], [did] and [decisionId] record an external agent's decision
/// (#474) through the same shape. All three are absent for the user and the
/// Switchboard, and their keys stay out of the JSON then, so a legacy row
/// serialises byte for byte as before.
class RouteDecision {
  const RouteDecision({
    required this.ruleId,
    required this.reason,
    this.decidedBy,
    this.did,
    this.decisionId,
  });

  final String ruleId;
  final String? reason;

  /// `agent:<name>` when an external agent decided; absent for the user.
  final String? decidedBy;

  /// What the agent itself did, when it acted before closing the capture.
  final String? did;

  /// The id of the decision file this came from: what makes a replay a no-op.
  final String? decisionId;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ruleId': ruleId,
    if (reason != null) 'reason': reason,
    if (decidedBy != null) 'decidedBy': decidedBy,
    if (did != null) 'did': did,
    if (decisionId != null) 'decisionId': decisionId,
  };

  static String? _text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;

  /// Null without a usable `ruleId`: a reason with no rule names nothing.
  static RouteDecision? fromJson(Object? json) {
    if (json is! Map) return null;
    final Object? ruleId = json['ruleId'];
    if (ruleId is! String || ruleId.trim().isEmpty) return null;
    return RouteDecision(
      ruleId: ruleId.trim(),
      reason: _text(json['reason']),
      decidedBy: _text(json['decidedBy']),
      did: _text(json['did']),
      decisionId: _text(json['decisionId']),
    );
  }
}

/// One delivery. Append-only in practice: routing the same capture twice adds a
/// second record rather than replacing the first, because both deliveries
/// really happened and the second does not undo the first.
class RouteRecord {
  const RouteRecord({
    required this.at,
    required this.kind,
    required this.target,
    this.outcome,
    this.session,
    this.agentJob,
    this.decision,
  });

  final DateTime at;
  final RouteKind kind;

  /// Human-meaningful destination — the file that was appended to, or the agent
  /// session that was opened. Rendered verbatim, so it must stay short enough
  /// to sit on a card.
  final String target;

  /// What came back, when anything can. Null for a destination that reports
  /// nothing — a file has no state — and null on every row written before the
  /// return path existed.
  ///
  /// This is the field `docs/plans/2026-08-05-handoff-vocabulary-design.md`
  /// named as the thing that would have to change if a hand-off ever stopped
  /// being terminal. It has.
  final RouteOutcome? outcome;

  /// The multiplexer session an [RouteKind.agent] delivery opened, exactly as
  /// the launcher named it — the handle the card attaches with later.
  ///
  /// Kept beside [target] rather than parsed out of it: the target is a label
  /// built for a human (`Claude Code · augustyniak-…`), and a label is not a
  /// contract. Null on every row written before it existed and on every kind
  /// that opens no session; the key stays out of the JSON then, so an older
  /// row serialises byte for byte as before.
  final String? session;
  final NativeAgentJobHandle? agentJob;

  /// The Switchboard rule this delivery followed, when the user accepted its
  /// automatic suggestion. Null on every other row, and the key stays out of
  /// the JSON then.
  final RouteDecision? decision;

  RouteRecord withOutcome(RouteOutcome? next) => RouteRecord(
    at: at,
    kind: kind,
    target: target,
    outcome: next,
    session: session,
    agentJob: agentJob,
    decision: decision,
  );

  /// This record carrying [next] as its decision.
  RouteRecord withDecision(RouteDecision? next) => RouteRecord(
    at: at,
    kind: kind,
    target: target,
    outcome: outcome,
    session: session,
    agentJob: agentJob,
    decision: next,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'at': at.toIso8601String(),
    'kind': kind.name,
    'target': target,
    if (outcome != null) 'outcome': outcome!.toJson(),
    if (session != null) 'session': session,
    if (agentJob != null) 'agentJob': agentJob!.toJson(),
    if (decision != null) 'decision': decision!.toJson(),
  };

  /// Null when the row cannot be trusted, so the caller can drop exactly that
  /// entry. A hand-edited `recordings.json` must not be able to take the whole
  /// index down through this field.
  static RouteRecord? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final RouteKind? kind = RouteKind.fromName(json['kind'] as String?);
    final Object? at = json['at'];
    final Object? target = json['target'];
    if (kind == null || at is! String || target is! String) return null;
    final DateTime? parsed = DateTime.tryParse(at);
    if (parsed == null) return null;
    final Object? session = json['session'];
    return RouteRecord(
      at: parsed,
      kind: kind,
      target: target,
      outcome: RouteOutcome.fromJson(json['outcome']),
      session: session is String && isSafeSessionName(session) ? session : null,
      agentJob: NativeAgentJobHandle.fromJson(json['agentJob']),
      decision: RouteDecision.fromJson(json['decision']),
    );
  }

  static List<RouteRecord> listFromJson(Object? json) {
    if (json is! List) return const <RouteRecord>[];
    return json
        .map(RouteRecord.fromJson)
        .whereType<RouteRecord>()
        .toList(growable: false);
  }
}
