import 'package:augustyniak_capture/features/connections/domain/daily_triage.dart';
import 'package:augustyniak_capture/features/connections/presentation/daily_triage_controller.dart';
import 'package:augustyniak_capture/features/connections/presentation/daily_triage_dialog.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_priority.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Log implements TriageLog {
  @override
  Future<TriageHistory> load() async => const TriageHistory();

  @override
  Future<void> appendDigest(TriageDigest digest) async {}

  @override
  Future<void> appendDecision(TriageDecision decision) async {}
}

class _Actions implements TriageActions {
  final List<String> calls = <String>[];

  @override
  Future<void> close(String id) async => calls.add('close:$id');

  @override
  Future<void> setPriority(String id, CapturePriority priority) async {}

  @override
  Future<void> merge(List<String> refs, {required bool closeOriginals}) async =>
      calls.add('merge:${refs.join(',')}:$closeOriginals');
}

class _Service implements DailyTriageService {
  @override
  Future<TriageDigest> triage(
    List<Recording> captures, {
    Map<String, String> projectNames = const <String, String>{},
  }) async => TriageDigest(
    at: DateTime(2026, 12, 16),
    proposals: const <TriageProposal>[
      TriageProposal(
        kind: TriageKind.merge,
        reason: 'Same sink.',
        captureIds: <String>['b', 'a'],
      ),
    ],
  );
}

Recording _note(String id, DateTime at) => Recording(
  id: id,
  filePath: '/tmp/$id.txt',
  createdAt: at,
  durationMs: 0,
  status: RecordingStatus.completed,
  type: CaptureType.text,
  title: 'Note $id',
  transcript: 'Text of $id',
);

void main() {
  late List<Recording> captures;
  late _Actions actions;
  late DailyTriageController triage;
  List<String>? selected;

  setUp(() async {
    captures = <Recording>[
      _note('a', DateTime(2026, 12, 1)),
      _note('b', DateTime(2026, 12, 2)),
    ];
    actions = _Actions();
    selected = null;
    triage = DailyTriageController(
      service: _Service(),
      log: _Log(),
      recordings: () => captures,
      actions: actions,
    );
    await triage.load();
    await triage.run();
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => DailyTriageDialog(
                  triage: triage,
                  captures: () => captures,
                  onOpenCapture: (_) {},
                  onSelectCaptures: (List<String> ids) => selected = ids,
                ),
              ),
              child: const Text('Open triage'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open triage'));
    await tester.pumpAndSettle();
  }

  testWidgets('a merge proposal previews the order before merging', (
    WidgetTester tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('MERGE…'));
    await tester.pumpAndSettle();
    expect(find.text('Merge into a new capture'), findsOneWidget);
    // Oldest first, whatever order the model cited them in.
    expect(find.text('1. Note a'), findsOneWidget);
    expect(find.text('2. Note b'), findsOneWidget);
    // Marking the originals done is the default and can be turned off.
    await tester.tap(find.text('Mark originals done'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('MERGE'));
    await tester.pumpAndSettle();
    expect(actions.calls, <String>['merge:b,a:false']);
  });

  testWidgets('cancelling the preview merges nothing', (
    WidgetTester tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('MERGE…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CANCEL'));
    await tester.pumpAndSettle();
    expect(actions.calls, isEmpty);
    expect(triage.proposals, hasLength(1));
  });

  testWidgets('SELECT hands the proposal to the queue selection', (
    WidgetTester tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('SELECT'));
    await tester.pumpAndSettle();
    expect(selected, <String>['b', 'a']);
    expect(actions.calls, isEmpty);
  });
}
