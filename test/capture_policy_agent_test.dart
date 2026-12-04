import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/suggested_route.dart';
import 'package:augustyniak_capture/features/switchboard/data/rule_table_capture_policy.dart';
import 'package:augustyniak_capture/features/switchboard/domain/capture_facts.dart';
import 'package:augustyniak_capture/features/switchboard/domain/decision.dart';
import 'package:flutter_test/flutter_test.dart';

const SuggestedRouteKind _command = SuggestedRouteKind.command;
const SuggestedRouteKind _agent = SuggestedRouteKind.agent;
const SuggestedRouteKind _file = SuggestedRouteKind.file;

CaptureFacts _facts({
  CaptureCategory? category = CaptureCategory.agentTask,
  List<SuggestedRouteKind> available = const <SuggestedRouteKind>[],
  SuggestedRouteKind? model,
  String? preferredAgent,
}) => CaptureFacts(
  category: category,
  projectId: 'p',
  availableRouteKinds: available,
  modelRoute: model,
  preferredAgent: preferredAgent,
);

final RuleTableCapturePolicy _policy = RuleTableCapturePolicy(
  commandCategories: <CaptureCategory>{CaptureCategory.agentTask},
);

void main() {
  group('CaptureFacts.preferredAgent', () {
    // AC-3
    test('AC-3: in toJson only when non-null', () {
      expect(
        _facts(preferredAgent: 'codex').toJson(),
        containsPair('preferredAgent', 'codex'),
      );
      expect(_facts().toJson().containsKey('preferredAgent'), isFalse);
    });
  });

  group('R20 carries the agent', () {
    // AC-3
    test('AC-3: R20 sets agent to the preferred agent', () {
      final Decision? d = _policy.decide(
        _facts(
          available: <SuggestedRouteKind>[_file, _agent],
          preferredAgent: 'codex',
        ),
      );
      expect(d!.ruleId, 'R20');
      expect(d.agent, 'codex');
    });

    // AC-3
    test('AC-3: R20 with no preferred agent leaves agent null', () {
      final Decision? d = _policy.decide(
        _facts(available: <SuggestedRouteKind>[_agent]),
      );
      expect(d!.ruleId, 'R20');
      expect(d.agent, isNull);
    });

    // AC-3
    test('AC-3: R10, R30, R80 and R90 never set an agent', () {
      final Map<String, Decision?> byRule = <String, Decision?>{
        'R10': _policy.decide(
          _facts(
            available: <SuggestedRouteKind>[_command, _agent],
            preferredAgent: 'codex',
          ),
        ),
        'R30': _policy.decide(
          _facts(
            available: <SuggestedRouteKind>[_file],
            preferredAgent: 'codex',
          ),
        ),
        'R80': _policy.decide(
          _facts(
            category: CaptureCategory.idea,
            available: <SuggestedRouteKind>[_file, _agent],
            model: _agent,
            preferredAgent: 'codex',
          ),
        ),
        'R90': _policy.decide(_facts(preferredAgent: 'codex')),
      };
      for (final MapEntry<String, Decision?> e in byRule.entries) {
        expect(e.value!.ruleId, e.key);
        expect(e.value!.agent, isNull, reason: e.key);
      }
    });
  });
}
