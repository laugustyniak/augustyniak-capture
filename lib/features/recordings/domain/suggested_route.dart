import 'route_record.dart';

/// Where enrichment thinks a capture should go next.
///
/// The three delivery kinds mirror `RouteKind` (`file`, `command`, `agent`),
/// but this is its own enum on purpose: it also carries [none], which is not a
/// destination at all but an answer — "the model looked and would leave this on
/// the desk" — and `RouteKind` is persisted history of what *happened*, where a
/// `none` would be a lie.
enum SuggestedRouteKind {
  /// Append to the project's `inbox.md`.
  file,

  /// File a brief with the project's bound Command workspace.
  command,

  /// Open the handoff sheet for a coding agent on this machine.
  agent,

  /// Leave it on the desk.
  none;

  /// Null for an unknown name, so a row written by a newer build degrades to
  /// "no suggestion" rather than a guessed destination.
  static SuggestedRouteKind? fromName(Object? name) {
    for (final SuggestedRouteKind kind in SuggestedRouteKind.values) {
      if (kind.name == name) return kind;
    }
    return null;
  }
}

/// A model-proposed destination, kept on the capture.
///
/// Holds the kind and a short reason only — the project is the capture's own
/// `projectId`, never a second copy here. [auto] is the ownership flag, the
/// same idea as `Recording.projectAuto`: true while the model wrote it and may
/// replace it, false once the user dismissed it, after which enrichment never
/// writes it again.
class SuggestedRoute {
  const SuggestedRoute({
    required this.kind,
    this.reason,
    this.auto = true,
    this.ruleId,
    this.agent,
  });

  static const int maxReasonChars = 200;

  final SuggestedRouteKind kind;
  final String? reason;
  final bool auto;

  /// The Switchboard rule that produced this suggestion (`R10`, ...), absent
  /// for the model's own answer and on every row written before it existed;
  /// the key stays out of the JSON then, so such a row serialises byte for
  /// byte as before.
  final String? ruleId;

  /// The agent id (`AgentKind.name`) a rule proposed; set by R20 only, absent
  /// otherwise and on every earlier row, with the key out of the JSON then. A
  /// plain string because this layer does not know `AgentKind`.
  final String? agent;

  /// This suggestion after the user turned it down: same content, user-owned.
  SuggestedRoute dismissed() =>
      SuggestedRoute(
        kind: kind,
        reason: reason,
        auto: false,
        ruleId: ruleId,
        agent: agent,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'kind': kind.name,
    if (reason != null) 'reason': reason,
    'auto': auto,
    if (ruleId != null) 'ruleId': ruleId,
    if (agent != null) 'agent': agent,
  };

  /// Null for anything unreadable, which reads as "never proposed". `auto`
  /// defaults to false when absent: a hand-written or damaged entry is not the
  /// model's to overwrite, nor the card's to advertise.
  static SuggestedRoute? fromJson(Object? json) {
    if (json is! Map) return null;
    final SuggestedRouteKind? kind = SuggestedRouteKind.fromName(json['kind']);
    if (kind == null) return null;
    final Object? reason = json['reason'];
    final Object? ruleId = json['ruleId'];
    final Object? agent = json['agent'];
    return SuggestedRoute(
      kind: kind,
      reason: reason is String && reason.trim().isNotEmpty
          ? reason.trim()
          : null,
      auto: json['auto'] == true,
      ruleId: ruleId is String && ruleId.trim().isNotEmpty
          ? ruleId.trim()
          : null,
      agent: agent is String && agent.trim().isNotEmpty ? agent.trim() : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SuggestedRoute &&
      other.kind == kind &&
      other.reason == reason &&
      other.auto == auto &&
      other.ruleId == ruleId &&
      other.agent == agent;

  @override
  int get hashCode => Object.hash(kind, reason, auto, ruleId, agent);
}

/// What the card may draw for a suggestion, after it was re-checked against the
/// item as it is *now*. Built only for a destination the existing entry point
/// would perform, so a control is never drawn that cannot deliver.
class SuggestedRouteAction {
  const SuggestedRouteAction({
    required this.kind,
    this.reason,
    this.agentLabel,
    this.agentId,
    this.ruleId,
    this.delivers,
  });

  /// Never [SuggestedRouteKind.none].
  final SuggestedRouteKind kind;
  final String? reason;

  /// The agent the handoff sheet will preselect; set only for
  /// [SuggestedRouteKind.agent].
  final String? agentLabel;

  /// The id behind [agentLabel], so the sheet can preselect the same agent.
  final String? agentId;

  /// The Switchboard rule behind the suggestion, null for the model's own.
  final String? ruleId;

  /// The destination accepting this suggestion would really deliver to, for a
  /// [SuggestedRouteKind.command] suggestion — [RouteKind.hermes] when the
  /// project's control plane is Hermes, so the label can say so. Never stored.
  final RouteKind? delivers;
}
