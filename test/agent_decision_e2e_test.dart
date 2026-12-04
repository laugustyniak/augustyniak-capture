import 'dart:convert';
import 'dart:io';

import 'package:augustyniak_capture/features/mcp/data/decision_store.dart';
import 'package:augustyniak_capture/features/mcp/domain/capture_source.dart';
import 'package:augustyniak_capture/features/mcp/domain/capture_tools.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/data/decision_drainer.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/route_record.dart';
import 'package:augustyniak_capture/features/recordings/domain/suggested_route.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/agent_decision_support.dart';

/// `submit_decision` never reads the database, so the source may throw.
class _NoReadSource implements CaptureSource {
  @override
  Future<List<Recording>> recordings() => throw StateError('db read');
  @override
  Future<List<({Recording recording, String payload})>>
  recordingsWithPayload() => throw StateError('db read');
  @override
  Future<List<Project>> projects() => throw StateError('db read');
}

/// The whole path of an unattended Marshal close, on a temp dir: the MCP
/// server writes the decision, the app's drainer picks it up and the
/// controller applies it. Covers behaviour that already exists (#474), so it
/// may pass before #492's runner work lands; it pins the `decisionId` the
/// digest cites to the one in the route record.
void main() {
  late Directory dir;
  late Directory decisions;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('agent_decision_e2e_');
    seedDirectory = dir;
    decisions = Directory(p.join(dir.path, 'decisions'));
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('AC-2 a submitted decision is applied and its route record carries '
      'the returned decisionId', () async {
    final SwitchableRepository repo = SwitchableRepository(
      dir,
      seed: <Recording>[
        seedRecording('r1').copyWith(
          suggestedRoute: const SuggestedRoute(
            kind: SuggestedRouteKind.file,
            reason: 'inbox',
            ruleId: 'R10',
          ),
        ),
      ],
    );
    final ScriptedRouter router = ScriptedRouter();
    final RecordingsController c = await buildController(repo, router: router);
    final CaptureTools tools = CaptureTools(
      _NoReadSource(),
      decisions: DecisionStore(directory: decisions.path),
      allowDecisions: true,
    );

    final Map<String, dynamic> result = await tools
        .call('submit_decision', <String, dynamic>{
          'id': 'r1',
          'version': versionOf(c, 'r1'),
          'action': 'route_file',
          'reason': 'R10: suggested route',
          'agent': 'claude',
        });
    expect(result['isError'], isNull, reason: '$result');
    final String submitted =
        (jsonDecode(
                  ((result['content'] as List<dynamic>).single as Map)['text']
                      as String,
                )
                as Map<String, dynamic>)['decisionId']
            as String;
    expect(
      decisions.listSync().whereType<File>().map(
        (File f) => p.basenameWithoutExtension(f.path),
      ),
      <String>[submitted],
    );

    final int applied = await DecisionDrainer(
      directory: decisions,
      apply: c.applyAgentDecision,
      logSink: CollectingLog(),
    ).drain();

    expect(applied, 1);
    expect(decisions.listSync().whereType<File>(), isEmpty);
    final Recording r = byId(c, 'r1');
    expect(r.isProcessedByUser, isTrue);
    expect(r.routes.single.kind, RouteKind.file);
    final Map<String, dynamic> decision =
        r.routes.single.toJson()['decision'] as Map<String, dynamic>;
    expect(decision['decisionId'], submitted);
    expect(decision['decidedBy'], 'agent:claude');
    expect(decision['ruleId'], 'R10');
  });
}
