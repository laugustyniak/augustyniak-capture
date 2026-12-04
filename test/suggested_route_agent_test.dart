import 'dart:convert';

import 'package:augustyniak_capture/features/recordings/domain/suggested_route.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // AC-3
  test('AC-3: agent round-trips through JSON', () {
    const SuggestedRoute route = SuggestedRoute(
      kind: SuggestedRouteKind.agent,
      reason: 'r',
      ruleId: 'R20',
      agent: 'codex',
    );
    expect(route.toJson()['agent'], 'codex');
    expect(SuggestedRoute.fromJson(route.toJson()), route);
    expect(SuggestedRoute.fromJson(route.toJson())!.agent, 'codex');
  });

  // AC-4
  test('AC-4: the agent key stays out of the JSON while null', () {
    const SuggestedRoute route = SuggestedRoute(
      kind: SuggestedRouteKind.agent,
      ruleId: 'R20',
    );
    expect(route.toJson().containsKey('agent'), isFalse);
    expect(
      jsonEncode(route.toJson()),
      '{"kind":"agent","auto":true,"ruleId":"R20"}',
    );
  });

  // AC-4
  test('AC-4: legacy JSON without agent loads and serialises unchanged', () {
    final Map<String, dynamic> legacy = <String, dynamic>{
      'kind': 'agent',
      'reason': 'because',
      'auto': true,
      'ruleId': 'R20',
    };
    final SuggestedRoute? loaded = SuggestedRoute.fromJson(legacy);
    expect(loaded, isNotNull);
    expect(loaded!.agent, isNull);
    expect(jsonEncode(loaded.toJson()), jsonEncode(legacy));
  });

  // AC-3
  test('AC-3: a blank or non-string agent reads as absent', () {
    for (final Object? bad in <Object?>['', '  ', 7, true]) {
      expect(
        SuggestedRoute.fromJson(<String, dynamic>{
          'kind': 'agent',
          'auto': true,
          'agent': bad,
        })!.agent,
        isNull,
        reason: '$bad',
      );
    }
  });

  // AC-3
  test('AC-3: dismissed() keeps the agent', () {
    const SuggestedRoute route = SuggestedRoute(
      kind: SuggestedRouteKind.agent,
      ruleId: 'R20',
      agent: 'codex',
    );
    final SuggestedRoute dismissed = route.dismissed();
    expect(dismissed.auto, isFalse);
    expect(dismissed.agent, 'codex');
  });

  // AC-3
  test('AC-3: equality and hashCode include the agent', () {
    const SuggestedRoute a = SuggestedRoute(
      kind: SuggestedRouteKind.agent,
      agent: 'codex',
    );
    const SuggestedRoute b = SuggestedRoute(
      kind: SuggestedRouteKind.agent,
      agent: 'codex',
    );
    const SuggestedRoute c = SuggestedRoute(
      kind: SuggestedRouteKind.agent,
      agent: 'opencode',
    );
    const SuggestedRoute d = SuggestedRoute(kind: SuggestedRouteKind.agent);
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a, isNot(c));
    expect(a, isNot(d));
  });

  // AC-6
  test('AC-6: SuggestedRouteAction carries agentId and ruleId', () {
    const SuggestedRouteAction action = SuggestedRouteAction(
      kind: SuggestedRouteKind.agent,
      agentLabel: 'Codex',
      agentId: 'codex',
      ruleId: 'R20',
    );
    expect(action.agentId, 'codex');
    expect(action.ruleId, 'R20');
  });
}
