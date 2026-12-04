import 'dart:convert';

import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/sync/domain/sync_row_codec.dart';
import 'package:flutter_test/flutter_test.dart';

Recording _recording(Map<String, dynamic> extra) {
  final Recording base = Recording(
    id: 'rec-1',
    filePath: '/tmp/rec-1.m4a',
    createdAt: DateTime.utc(2026, 9, 21, 8),
    durationMs: 1200,
    status: RecordingStatus.completed,
    type: CaptureType.audioRecording,
    category: CaptureCategory.agentTask,
  );
  return Recording.fromJson(<String, dynamic>{...base.toJson(), ...extra});
}

void main() {
  // AC-3
  test('AC-3: suggestedRoute.agent survives the codec', () {
    final Recording r = _recording(<String, dynamic>{
      'suggestedRoute': <String, dynamic>{
        'kind': 'agent',
        'auto': true,
        'ruleId': 'R20',
        'agent': 'codex',
      },
    });
    final Map<String, dynamic> back = SyncRowCodec.recordingFromRow(
      SyncRowCodec.recording(r),
    )!.toJson();
    expect(back['suggestedRoute'], containsPair('agent', 'codex'));
  });

  // AC-5
  test('AC-5: no primaryAgent key in any recording or project payload', () {
    final Recording r = _recording(<String, dynamic>{
      'suggestedRoute': <String, dynamic>{
        'kind': 'agent',
        'auto': true,
        'ruleId': 'R20',
        'agent': 'codex',
      },
    });
    final String recording = jsonEncode(SyncRowCodec.recording(r));
    final String project = jsonEncode(
      SyncRowCodec.project(
        Project(
          id: 'proj-1',
          name: 'Capture',
          repoPath: '/r',
          defaultAgent: AgentKind.codex,
        ),
      ),
    );
    expect(recording, isNot(contains('primaryAgent')));
    expect(project, isNot(contains('primaryAgent')));
  });

  // AC-4
  test('AC-4: a suggestion without agent adds no key to the payload', () {
    final Recording r = _recording(<String, dynamic>{
      'suggestedRoute': <String, dynamic>{
        'kind': 'agent',
        'auto': true,
        'ruleId': 'R20',
      },
    });
    final String payload = jsonEncode(SyncRowCodec.recording(r)['payload']);
    expect(payload, isNot(contains('"agent":')));
  });
}
