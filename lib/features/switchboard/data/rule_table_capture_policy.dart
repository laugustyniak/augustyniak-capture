import '../../recordings/domain/capture_category.dart';
import '../../recordings/domain/proposed_action.dart';
import '../../recordings/domain/suggested_route.dart';
import '../domain/capture_facts.dart';
import '../domain/capture_policy.dart';
import '../domain/context_facts.dart';
import '../domain/decision.dart';

/// The ordered rule table; the first rule that matches wins.
///
/// - R10 command: a command category whose project resolves to Command.
/// - R20 agent: a command category with an agent available.
/// - R30 file: a command category that can only be filed.
/// - R80 model: when the enrichment model answered `proposedAction` this run,
///   that is the sole model input — file/agent/command map to their kind only
///   at confidence medium or better, and only when the kind was offered and is
///   available; `review` leaves it on the desk; anything else falls to R90.
///   Without a proposedAction, the legacy `route` answer is used when
///   available. R80 never names an agent.
/// - R90 none: nothing matched.
///
/// R10 is `ProjectCaptureRouter`'s own condition by construction: the
/// controller derives `availableRouteKinds` from the router's `resolvedKind`,
/// which names Command only for a command category on a bound project.
class RuleTableCapturePolicy implements CapturePolicy {
  const RuleTableCapturePolicy({required this.commandCategories});

  final Set<CaptureCategory> commandCategories;

  @override
  Decision? decide(
    CaptureFacts facts, [
    ContextFacts context = ContextFacts.none,
  ]) {
    final CaptureCategory? category = facts.category;
    if (category == null) return null;
    final List<SuggestedRouteKind> available = facts.availableRouteKinds;
    final bool agentTask = commandCategories.contains(category);

    Decision decision(
      String ruleId,
      SuggestedRouteKind kind,
      String reason, {
      String? agent,
    }) => Decision(
      ruleId: ruleId,
      kind: kind,
      reason: reason,
      agent: agent,
      facts: facts,
      context: context,
    );

    if (agentTask && available.contains(SuggestedRouteKind.command)) {
      return decision(
        'R10',
        SuggestedRouteKind.command,
        'Agent task on a project bound to Command',
      );
    }
    if (agentTask && available.contains(SuggestedRouteKind.agent)) {
      return decision(
        'R20',
        SuggestedRouteKind.agent,
        'Agent task with a coding agent available',
        agent: facts.preferredAgent,
      );
    }
    if (agentTask && available.contains(SuggestedRouteKind.file)) {
      return decision(
        'R30',
        SuggestedRouteKind.file,
        'Agent task that can be filed to the project inbox',
      );
    }
    final ProposedAction? proposed = facts.proposedAction;
    if (proposed != null) {
      if (proposed == ProposedAction.review) {
        return decision(
          'R80',
          SuggestedRouteKind.none,
          'The model would leave it on the desk',
        );
      }
      final SuggestedRouteKind? kind = switch (proposed) {
        ProposedAction.file => SuggestedRouteKind.file,
        ProposedAction.agent => SuggestedRouteKind.agent,
        ProposedAction.command => SuggestedRouteKind.command,
        _ => null,
      };
      final ProposedConfidence? confidence = facts.proposedActionConfidence;
      if (kind != null &&
          confidence != null &&
          confidence.atLeast(ProposedConfidence.medium) &&
          (facts.offeredRouteKinds?.contains(kind) ?? false) &&
          available.contains(kind)) {
        return decision(
          'R80',
          kind,
          'The model proposed a next step that maps to this destination',
        );
      }
      // Answered but not taken: R90, never the legacy route.
      return decision(
        'R90',
        SuggestedRouteKind.none,
        'No rule matched, leave it on the desk',
      );
    }
    final SuggestedRouteKind? model = facts.modelRoute;
    if (model != null &&
        (model == SuggestedRouteKind.none || available.contains(model))) {
      return decision(
        'R80',
        model,
        model == SuggestedRouteKind.none
            ? 'The model would leave it on the desk'
            : 'The model suggested this destination',
      );
    }
    return decision(
      'R90',
      SuggestedRouteKind.none,
      'No rule matched, leave it on the desk',
    );
  }
}
