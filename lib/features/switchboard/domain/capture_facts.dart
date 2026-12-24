import '../../recordings/domain/capture_category.dart';
import '../../recordings/domain/proposed_action.dart';
import '../../recordings/domain/suggested_route.dart';

/// Everything a [CapturePolicy] may look at, and nothing else — so a decision
/// can be replayed from its logged facts.
class CaptureFacts {
  const CaptureFacts({
    required this.category,
    required this.projectId,
    required this.availableRouteKinds,
    required this.modelRoute,
    this.preferredAgent,
    this.proposedAction,
    this.proposedActionConfidence,
    this.offeredRouteKinds,
  });

  /// Null while enrichment has never classified the capture.
  final CaptureCategory? category;
  final String? projectId;

  /// What the entry points would perform for the capture right now, as the
  /// controller's `availableRouteKinds` answers it.
  final List<SuggestedRouteKind> availableRouteKinds;

  /// The kind the enrichment model answered, `none` included; null when it
  /// gave no usable answer.
  final SuggestedRouteKind? modelRoute;

  /// The id of the agent the handoff would default to, or null when none is.
  final String? preferredAgent;

  // Stub (#468 F1 red tests): stored, not yet serialised or consulted.
  final ProposedAction? proposedAction;
  final ProposedConfidence? proposedActionConfidence;
  final List<SuggestedRouteKind>? offeredRouteKinds;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'category': ?category?.name,
    'projectId': ?projectId,
    'availableRouteKinds': <String>[
      for (final SuggestedRouteKind kind in availableRouteKinds) kind.name,
    ],
    'modelRoute': ?modelRoute?.name,
    'preferredAgent': ?preferredAgent,
  };
}
