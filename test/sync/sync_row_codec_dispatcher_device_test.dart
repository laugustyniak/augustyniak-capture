import 'dart:convert';

import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/sync/domain/sync_row_codec.dart';
import 'package:flutter_test/flutter_test.dart';

/// #553 AC4: `dispatcherDevice` belongs to this device alone. No codec output
/// may carry it, or turning it on here would turn it on everywhere.
void main() {
  // AC4
  test('AC4: no dispatcherDevice key in any recording or project payload', () {
    final Recording r = Recording(
      id: 'rec-1',
      filePath: '/tmp/rec-1.m4a',
      createdAt: DateTime.utc(2026, 12, 19, 8),
      durationMs: 1200,
      status: RecordingStatus.completed,
      type: CaptureType.audioRecording,
      category: CaptureCategory.agentTask,
    );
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
    expect(recording, isNot(contains('dispatcherDevice')));
    expect(project, isNot(contains('dispatcherDevice')));
    expect(recording, isNot(contains('dispatcher_device')));
    expect(project, isNot(contains('dispatcher_device')));
  });
}
