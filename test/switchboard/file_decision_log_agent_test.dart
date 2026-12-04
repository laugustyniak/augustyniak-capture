import 'dart:io';

import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/suggested_route.dart';
import 'package:augustyniak_capture/features/switchboard/data/file_decision_log.dart';
import 'package:augustyniak_capture/features/switchboard/domain/capture_facts.dart';
import 'package:augustyniak_capture/features/switchboard/domain/decision.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Decision _decision({String? agent, String? preferred}) => Decision(
  ruleId: 'R20',
  kind: SuggestedRouteKind.agent,
  reason: 'because',
  agent: agent,
  facts: CaptureFacts(
    category: CaptureCategory.agentTask,
    projectId: 'proj',
    availableRouteKinds: const <SuggestedRouteKind>[SuggestedRouteKind.agent],
    modelRoute: null,
    preferredAgent: preferred,
  ),
);

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('decision_log_ag'));
  tearDown(() => root.deleteSync(recursive: true));

  Future<Map<String, dynamic>> logged(Decision decision) async {
    await FileDecisionLog(directory: () async => root).append(
      at: DateTime.utc(2026, 12, 4, 9),
      captureId: 'rec-1',
      decision: decision,
      applied: true,
    );
    return FileDecisionLog.parse(
      File(p.join(root.path, 'decisions.jsonl')).readAsStringSync(),
    ).single;
  }

  // AC-3
  test(
    'AC-3: the row carries agent, and the preferred agent in facts',
    () async {
      final Map<String, dynamic> row = await logged(
        _decision(agent: 'codex', preferred: 'codex'),
      );
      expect(row['agent'], 'codex');
      expect(row['facts'], containsPair('preferredAgent', 'codex'));
    },
  );

  // AC-3
  test('AC-3: the row has no agent key when the decision has none', () async {
    final Map<String, dynamic> row = await logged(_decision());
    expect(row.containsKey('agent'), isFalse);
    expect((row['facts'] as Map).containsKey('preferredAgent'), isFalse);
  });
}
