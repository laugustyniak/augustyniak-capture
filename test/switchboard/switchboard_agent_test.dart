import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_context.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_result.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_service.dart';
import 'package:augustyniak_capture/features/processing/domain/processor.dart';
import 'package:augustyniak_capture/features/processing/domain/processor_registry.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/domain/agent_handoff.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_router.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_segment.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/route_record.dart';
import 'package:augustyniak_capture/features/recordings/domain/suggested_route.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/switchboard/data/rule_table_capture_policy.dart';
import 'package:augustyniak_capture/features/switchboard/domain/capture_facts.dart';
import 'package:augustyniak_capture/features/switchboard/domain/capture_policy.dart';
import 'package:augustyniak_capture/features/switchboard/domain/context_facts.dart';
import 'package:augustyniak_capture/features/switchboard/domain/decision.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';

class _Repo extends RecordingsRepository {
  _Repo(this._dir);
  final Directory _dir;
  List<Recording> saved = <Recording>[];

  @override
  Future<Directory> recordingsDirectory() async => _dir;

  @override
  Future<File> createSourceFile(String id, String extension) async {
    final File file = File(p.join(_dir.path, '$id.$extension'));
    await file.writeAsString('audio');
    return file;
  }

  @override
  Future<List<Recording>> loadAll() async => saved;

  @override
  Future<void> saveAll(List<Recording> recordings) async {
    saved = List<Recording>.from(recordings);
  }
}

class _Echo implements Processor {
  const _Echo();
  @override
  Future<String> process(CaptureSegment segment) async =>
      File(segment.filePath).readAsString();
}

class _Enrichment implements EnrichmentService {
  @override
  Future<EnrichmentResult> enrich(
    String text, {
    EnrichmentContext context = EnrichmentContext.none,
  }) async => const EnrichmentResult(
    title: 'Titled',
    category: CaptureCategory.agentTask,
  );
}

class _GrantingRecorder implements AudioRecorder {
  @override
  Future<bool> hasPermission({bool request = true}) async => true;
  @override
  Future<String?> stop() async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

class _FakePlayer implements AudioPlayer {
  @override
  Stream<void> get onPlayerComplete => const Stream<void>.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

/// No Command, no inbox: only the agent handoff is available.
class _AgentOnlyRouter implements CaptureRouter {
  @override
  bool canRoute(String? projectId) => false;
  @override
  RouteKind? resolvedKind(RoutedCapture capture) => null;
  @override
  Future<RouteRecord> route(RoutedCapture capture) =>
      throw UnimplementedError();
}

class _Agents implements AgentHandoff {
  _Agents(this.agents);
  List<HandoffAgent> agents;

  @override
  List<HandoffAgent> agentsFor(String? projectId) => agents;
  @override
  String taskPathFor(String captureId) => '';
  @override
  String? workspacePathFor(String captureId, String? projectId) => null;
  @override
  Future<void> attach(String sessionName) async {}
  @override
  String promptFor(RoutedCapture capture) => '';
  @override
  Future<AgentHandoffResult> handoff(AgentHandoffRequest request) =>
      throw UnimplementedError();
}

const List<HandoffAgent> _threeAgents = <HandoffAgent>[
  HandoffAgent(id: 'claudeCode', label: 'Claude Code', isDefault: false),
  HandoffAgent(id: 'codex', label: 'Codex', isDefault: true),
  HandoffAgent(id: 'opencode', label: 'OpenCode', isDefault: false),
];

const List<HandoffAgent> _noDefault = <HandoffAgent>[
  HandoffAgent(id: 'claudeCode', label: 'Claude Code', isDefault: false),
  HandoffAgent(id: 'codex', label: 'Codex', isDefault: false),
];

class _Policy implements CapturePolicy {
  _Policy(this.answer);
  Decision? Function(CaptureFacts facts) answer;
  final List<CaptureFacts> seen = <CaptureFacts>[];

  @override
  Decision? decide(
    CaptureFacts facts, [
    ContextFacts context = ContextFacts.none,
  ]) {
    seen.add(facts);
    return answer(facts);
  }
}

Decision _decision(String ruleId, SuggestedRouteKind kind, {String? agent}) =>
    Decision(
      ruleId: ruleId,
      kind: kind,
      reason: 'because',
      agent: agent,
      facts: const CaptureFacts(
        category: CaptureCategory.agentTask,
        projectId: 'a',
        availableRouteKinds: <SuggestedRouteKind>[SuggestedRouteKind.agent],
        modelRoute: null,
      ),
    );

Recording _row({SuggestedRoute? suggestion}) => Recording(
  id: 'rec-1',
  filePath: '/tmp/rec-1.m4a',
  createdAt: DateTime.utc(2026, 9, 21, 8),
  durationMs: 1,
  status: RecordingStatus.completed,
  contentHash: 'a' * 64,
  projectId: 'a',
  suggestedRoute: suggestion,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final String name in <String>[
    'com.llfbandit.record/messages',
    'xyz.luan/audioplayers',
    'xyz.luan/audioplayers.global',
  ]) {
    messenger.setMockMethodCallHandler(
      MethodChannel(name),
      (MethodCall call) async => null,
    );
  }

  late Directory dir;
  late _Repo repo;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('switchboard_agent');
    repo = _Repo(dir);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<RecordingsController> seeded(
    Recording row, {
    required List<HandoffAgent> agents,
    CapturePolicy? policy,
  }) async {
    final File note = File(p.join(dir.path, 'rec-1.txt'))
      ..writeAsStringSync('hello');
    repo.saved = <Recording>[
      Recording.fromJson(<String, dynamic>{
        ...row.toJson(),
        'type': CaptureType.text.name,
        'transcript': 'hello',
        'filePath': note.path,
      }),
    ];
    final RecordingsController c = RecordingsController(
      repository: repo,
      transcriptionService: const DisabledTranscriptionService(),
      recorder: _GrantingRecorder(),
      player: _FakePlayer(),
      enrichmentService: _Enrichment(),
      projectById: (String id) =>
          const Project(id: 'a', name: 'Alpha', repoPath: '/nowhere'),
      captureRouter: _AgentOnlyRouter(),
      agentHandoff: _Agents(agents),
      processorRegistry: ProcessorRegistry(<CaptureType, Processor>{
        CaptureType.text: const _Echo(),
      }),
      capturePolicy:
          policy ??
          RuleTableCapturePolicy(
            commandCategories: <CaptureCategory>{CaptureCategory.agentTask},
          ),
    );
    addTearDown(c.dispose);
    await c.initialize();
    return c;
  }

  Future<void> reEnrich(RecordingsController c) async {
    await c.retryEnrichment('rec-1');
    await c.waitForProcessing();
    while (c.isEnriching('rec-1')) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  group('facts and the written route', () {
    // AC-3
    test('AC-3: facts.preferredAgent is the id of the default agent', () async {
      final _Policy policy = _Policy((CaptureFacts f) => null);
      final RecordingsController c = await seeded(
        _row(),
        agents: _threeAgents,
        policy: policy,
      );
      await reEnrich(c);
      expect(policy.seen.single.preferredAgent, 'codex');
    });

    // AC-3
    test('AC-3: no default agent means no preferredAgent', () async {
      final _Policy policy = _Policy((CaptureFacts f) => null);
      final RecordingsController c = await seeded(
        _row(),
        agents: _noDefault,
        policy: policy,
      );
      await reEnrich(c);
      expect(policy.seen.single.preferredAgent, isNull);
    });

    // AC-3
    test('AC-3: the written SuggestedRoute carries decision.agent', () async {
      final _Policy policy = _Policy(
        (CaptureFacts f) =>
            _decision('R20', SuggestedRouteKind.agent, agent: 'opencode'),
      );
      final RecordingsController c = await seeded(
        _row(),
        agents: _threeAgents,
        policy: policy,
      );
      await reEnrich(c);
      const SuggestedRoute expected = SuggestedRoute(
        kind: SuggestedRouteKind.agent,
        reason: 'because',
        ruleId: 'R20',
        agent: 'opencode',
      );
      expect(c.recordings.single.suggestedRoute, expected);
      expect(repo.saved.single.suggestedRoute, expected);
    });

    // AC-3
    test('AC-3: a decision without an agent writes none', () async {
      final _Policy policy = _Policy(
        (CaptureFacts f) => _decision('R30', SuggestedRouteKind.file),
      );
      final RecordingsController c = await seeded(
        _row(),
        agents: _threeAgents,
        policy: policy,
      );
      await reEnrich(c);
      expect(c.recordings.single.suggestedRoute!.agent, isNull);
      expect(
        repo.saved.single.suggestedRoute!.toJson().containsKey('agent'),
        isFalse,
      );
    });

    // AC-3
    test('AC-3: end to end, the real R20 stamps the default agent', () async {
      final RecordingsController c = await seeded(_row(), agents: _threeAgents);
      await reEnrich(c);
      final SuggestedRoute route = c.recordings.single.suggestedRoute!;
      expect(route.ruleId, 'R20');
      expect(route.kind, SuggestedRouteKind.agent);
      expect(route.agent, 'codex');
    });
  });

  group('suggestedRouteAction', () {
    SuggestedRoute stamped(String? agent) => SuggestedRoute(
      kind: SuggestedRouteKind.agent,
      reason: 'because',
      ruleId: 'R20',
      agent: agent,
    );

    // AC-6
    test(
      'AC-6: uses suggestion.agent when the capture can still go there',
      () async {
        final RecordingsController c = await seeded(
          _row(suggestion: stamped('opencode')),
          agents: _threeAgents,
        );
        final SuggestedRouteAction a = c.suggestedRouteAction(
          c.recordings.single,
        )!;
        expect(a.agentId, 'opencode');
        expect(a.agentLabel, 'OpenCode');
        expect(a.ruleId, 'R20');
      },
    );

    // AC-6
    test(
      'AC-6: an agent no longer offered falls back to the default',
      () async {
        final RecordingsController c = await seeded(
          _row(suggestion: stamped('antigravity')),
          agents: _threeAgents,
        );
        final SuggestedRouteAction a = c.suggestedRouteAction(
          c.recordings.single,
        )!;
        expect(a.agentId, 'codex');
        expect(a.agentLabel, 'Codex');
      },
    );

    // AC-6
    test(
      'AC-6: no agent on the row uses the default, then the first',
      () async {
        final RecordingsController withDefault = await seeded(
          _row(suggestion: stamped(null)),
          agents: _threeAgents,
        );
        expect(
          withDefault
              .suggestedRouteAction(withDefault.recordings.single)!
              .agentId,
          'codex',
        );
        final RecordingsController noDefault = await seeded(
          _row(suggestion: stamped(null)),
          agents: _noDefault,
        );
        expect(
          noDefault.suggestedRouteAction(noDefault.recordings.single)!.agentId,
          'claudeCode',
        );
      },
    );

    // AC-6
    test('AC-6: a model suggestion has no ruleId on the action', () async {
      final RecordingsController c = await seeded(
        _row(suggestion: const SuggestedRoute(kind: SuggestedRouteKind.agent)),
        agents: _threeAgents,
      );
      final SuggestedRouteAction a = c.suggestedRouteAction(
        c.recordings.single,
      )!;
      expect(a.ruleId, isNull);
      expect(a.agentId, 'codex');
    });
  });
}
