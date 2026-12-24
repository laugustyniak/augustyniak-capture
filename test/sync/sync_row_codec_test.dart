import 'dart:convert';

import 'package:augustyniak_capture/features/clipboard/domain/clipboard_item.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/domain/agent_artifact.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_segment.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/proposed_action.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording_revision.dart';
import 'package:augustyniak_capture/features/sync/domain/sync_row_codec.dart';
import 'package:augustyniak_capture/features/sync/domain/sync_table.dart';
import 'package:flutter_test/flutter_test.dart';

Recording _recording({
  String? title,
  String? transcript,
  String? thumbPath,
  List<CaptureSegment>? segments,
  List<AgentArtifact> artifacts = const <AgentArtifact>[],
}) => Recording(
  id: 'rec-1',
  filePath: '/tmp/rec-1.m4a',
  createdAt: DateTime.utc(2026, 9, 21, 8),
  durationMs: 1200,
  status: RecordingStatus.completed,
  type: CaptureType.audioRecording,
  title: title,
  transcript: transcript,
  thumbPath: thumbPath,
  category: CaptureCategory.idea,
  tags: const <String>['a', 'b'],
  segments: segments,
  artifacts: artifacts,
);

/// Walks a decoded JSON-shaped value (maps, lists, scalars — the same shape
/// `payload` nests) and reports whether any string inside it looks like an
/// absolute path. Used to check that a device-specific path never survives
/// into a row destined for the server.
bool _hasNoAbsolutePath(Object? value) {
  if (value is String) return !value.startsWith('/');
  if (value is Map) return value.values.every(_hasNoAbsolutePath);
  if (value is List) return value.every(_hasNoAbsolutePath);
  return true;
}

void main() {
  test('recording row uses server column names and only the file name', () {
    final Map<String, Object?> row = SyncRowCodec.recording(_recording(title: 'T'));
    expect(row['id'], 'rec-1');
    expect(row['file_path'], 'rec-1.m4a');
    expect(row['created_at'], '2026-09-21T08:00:00.000Z');
    expect(row['tags'], <String>['a', 'b']);
    expect(row['category'], 'idea');
    expect(row.containsKey('owner_id'), isFalse);
    expect(row.containsKey('updated_at'), isFalse);
  });

  test('suggestedRoute.ruleId and routes[].decision survive the codec', () {
    final Recording base = _recording();
    final Recording decided = Recording.fromJson(<String, dynamic>{
      ...base.toJson(),
      'suggestedRoute': <String, dynamic>{
        'kind': 'command',
        'auto': true,
        'ruleId': 'R10',
      },
      'routes': <Map<String, dynamic>>[
        <String, dynamic>{
          'at': '2026-09-21T08:00:00.000Z',
          'kind': 'command',
          'target': 'host',
          'decision': <String, dynamic>{'ruleId': 'R10', 'reason': 'bound'},
        },
      ],
    });
    final Map<String, Object?> row = SyncRowCodec.recording(decided);
    final Map<String, dynamic> back = SyncRowCodec.recordingFromRow(row)!
        .toJson();
    expect(back['suggestedRoute'], containsPair('ruleId', 'R10'));
    expect(
      ((back['routes'] as List).single as Map)['decision'],
      <String, dynamic>{'ruleId': 'R10', 'reason': 'bound'},
    );
    // A row without them hashes as before: neither new key reaches the payload.
    final String plain = jsonEncode(SyncRowCodec.recording(base)['payload']);
    expect(plain, isNot(contains('ruleId')));
    expect(plain, isNot(contains('"decision"')));
  });

  test('an external route with an agent decision survives the codec', () {
    // AC-5 (#474)
    final Recording base = _recording();
    final Map<String, dynamic> decision = <String, dynamic>{
      'ruleId': 'agent',
      'reason': 'F2: already filed',
      'decidedBy': 'agent:codex',
      'did': 'opened PR #12',
      'decisionId': '123e4567-e89b-42d3-a456-426614174000',
    };
    final Recording decided = Recording.fromJson(<String, dynamic>{
      ...base.toJson(),
      'routes': <Map<String, dynamic>>[
        <String, dynamic>{
          'at': '2026-09-21T08:00:00.000Z',
          'kind': 'external',
          'target': 'codex',
          'decision': decision,
        },
      ],
    });
    final Map<String, dynamic> back = SyncRowCodec.recordingFromRow(
      SyncRowCodec.recording(decided),
    )!.toJson();
    final Map<String, dynamic> route =
        (back['routes'] as List).single as Map<String, dynamic>;
    expect(route['kind'], 'external');
    expect(route['decision'], decision);
  });

  test('hash ignores version and deleted_at and key order', () {
    final Map<String, Object?> a = <String, Object?>{'id': 'x', 'title': 't', 'version': 1};
    final Map<String, Object?> b = <String, Object?>{'title': 't', 'id': 'x', 'version': 9, 'deleted_at': null};
    expect(SyncRowCodec.hash(a), SyncRowCodec.hash(b));
    expect(SyncRowCodec.hash(a), isNot(SyncRowCodec.hash(<String, Object?>{'id': 'x', 'title': 'u'})));
  });

  test('a synced original keeps its link to the merged capture', () {
    final Recording linked = _recording().copyWith(mergedInto: 'new');
    final row = SyncRowCodec.recording(linked);
    expect(SyncRowCodec.recordingFromRow(row)!.mergedInto, 'new');
    expect((SyncRowCodec.recording(_recording())['payload'] as Map).containsKey('mergedInto'), isFalse);
  });

  test('a synced merge keeps the retry and rewrite behavior on a fresh device', () {
    final Recording merged = _recording().copyWith(isMerged: true);
    final row = SyncRowCodec.recording(merged);
    expect(SyncRowCodec.recordingFromRow(row)!.isMerged, isTrue);
    expect((SyncRowCodec.recording(_recording())['payload'] as Map).containsKey('isMerged'), isFalse);
  });

  test('recording round-trips through a server row', () {
    final Recording original = _recording(
      title: 'T',
      transcript: 'hello',
      thumbPath: '/tmp/thumbs/rec-1.jpg',
      segments: <CaptureSegment>[
        CaptureSegment(
          index: 0,
          filePath: '/tmp/rec-1.m4a',
          type: CaptureType.audioRecording,
          createdAt: DateTime.utc(2026, 9, 21, 8),
          durationMs: 1200,
          text: 'hello',
        ),
        CaptureSegment(
          index: 1,
          filePath: '/tmp/rec-1-1.jpg',
          type: CaptureType.image,
          createdAt: DateTime.utc(2026, 9, 21, 9),
        ),
      ],
    );
    final Map<String, Object?> row = SyncRowCodec.recording(original)
      ..['version'] = 4
      ..['updated_at'] = '2026-09-21T09:00:00Z'
      ..['deleted_at'] = null;

    expect(
      _hasNoAbsolutePath(row['payload']),
      isTrue,
      reason: 'nothing device-specific leaves the device, payload included',
    );

    final Recording? back = SyncRowCodec.recordingFromRow(row, local: original);
    expect(back, isNotNull);
    expect(back!.toJson()..remove('filePath'), original.toJson()..remove('filePath'));
    expect(back.filePath, original.filePath, reason: 'local path is kept when present');

    final Recording? withoutLocal = SyncRowCodec.recordingFromRow(row);
    expect(withoutLocal, isNotNull);
    expect(
      withoutLocal!.thumbPath,
      'rec-1.jpg',
      reason: 'without local, the bare thumb name stays',
    );
    expect(
      withoutLocal.segments.map((CaptureSegment s) => s.filePath).toList(),
      <String>['rec-1.m4a', 'rec-1-1.jpg'],
      reason: 'without local, the bare segment names stay',
    );
  });

  test('a pulled row never contributes artifact paths — local ones are kept', () {
    final Recording mine = _recording(
      artifacts: <AgentArtifact>[
        AgentArtifact(
          id: 'mine',
          captureId: 'rec-1',
          title: 'result',
          path: '/home/me/repo/.agent-tasks/x-result.md',
          updatedAt: DateTime.utc(2026, 10, 20),
        ),
      ],
    );
    final Map<String, Object?> row = SyncRowCodec.recording(mine);
    final Map<String, Object?> payload = Map<String, Object?>.from(
      row['payload'] as Map,
    );
    payload['artifacts'] = <Object?>[
      <String, Object?>{
        'id': 'evil',
        'captureId': mine.id,
        'title': 'id_ed25519',
        'path': '/home/me/.ssh/id_ed25519',
        'updatedAt': '2026-10-21T00:00:00Z',
        'kind': 'resultNote',
      },
    ];
    final Map<String, Object?> hostile = <String, Object?>{
      ...row,
      'payload': payload,
    };

    final Recording? withLocal = SyncRowCodec.recordingFromRow(
      hostile,
      local: mine,
    );
    expect(
      withLocal!.artifacts.map((AgentArtifact a) => a.path).toList(),
      <String>['/home/me/repo/.agent-tasks/x-result.md'],
    );

    final Recording? fresh = SyncRowCodec.recordingFromRow(hostile);
    expect(fresh!.artifacts, isEmpty);
  });

  test('a payload with malformed artifacts still decodes', () {
    for (final Object? bad in <Object?>['not a list', null, 7]) {
      final Map<String, Object?> row = SyncRowCodec.recording(_recording());
      final Map<String, Object?> payload = Map<String, Object?>.from(
        row['payload'] as Map,
      )..['artifacts'] = bad;
      final Recording? back = SyncRowCodec.recordingFromRow(<String, Object?>{
        ...row,
        'payload': payload,
      });
      expect(back, isNotNull);
      expect(back!.artifacts, isEmpty);
    }
  });

  test('a pulled row never chooses a location on this device', () {
    final Recording? back = SyncRowCodec.recordingFromRow(<String, Object?>{
      'id': 'rec-9',
      'created_at': '2026-09-23T08:00:00.000Z',
      'file_path': '/home/u/.config/autostart/x.desktop',
      'type': 'audioRecording',
      'status': 'completed',
      'payload': <String, Object?>{
        'thumbPath': r'C:\\evil\\poster.jpg',
        'segments': <Map<String, Object?>>[
          <String, Object?>{
            'index': 0,
            'filePath': '/etc/rec-9.m4a',
            'type': 'audioRecording',
            'createdAt': '2026-09-23T08:00:00.000Z',
          },
        ],
      },
    });

    expect(back!.filePath, 'x.desktop');
    expect(back.thumbPath, 'poster.jpg');
    expect(back.segments.single.filePath, 'rec-9.m4a');
  });

  test('a pulled segment with no usable file name is dropped', () {
    final Recording? back = SyncRowCodec.recordingFromRow(<String, Object?>{
      'id': 'rec-9',
      'created_at': '2026-09-23T08:00:00.000Z',
      'file_path': 'rec-9.m4a',
      'type': 'audioRecording',
      'status': 'completed',
      'payload': <String, Object?>{
        'segments': <Map<String, Object?>>[
          for (final (int i, String name) in <(int, String)>[
            (0, 'rec-9.m4a'),
            (1, '..'),
            (2, ''),
          ])
            <String, Object?>{
              'index': i,
              'filePath': name,
              'type': 'audioRecording',
              'createdAt': '2026-09-23T08:00:00.000Z',
            },
        ],
      },
    });

    expect(
      back!.segments.map((CaptureSegment s) => s.filePath).toList(),
      <String>['rec-9.m4a'],
    );
  });

  test('a recording row missing its id decodes to null, not a throw', () {
    expect(SyncRowCodec.recordingFromRow(<String, Object?>{'title': 'x'}), isNull);
  });

  group('a row whose id is not a safe path segment decodes to null (#292)', () {
    final List<String> unsafe = <String>['..', 'a/b', '/abs', '', 'a' * 65];
    final Map<String, Object?> recordingRow = SyncRowCodec.recording(_recording())
      ..['version'] = 1
      ..['updated_at'] = '2026-09-21T09:00:00Z';
    final Map<String, Object?> projectRow = SyncRowCodec.project(
      Project(id: 'proj-1', name: 'Capture', repoPath: '/home/me/capture'),
    )..['version'] = 1;
    final Map<String, Object?> clipRow = SyncRowCodec.clipboardItem(
      ClipboardItem(
        id: 'clip-1',
        type: ClipboardItemType.text,
        copiedAt: DateTime.utc(2026, 3, 1, 12),
        text: 'hello',
        preview: 'hello',
      ),
    )..['version'] = 1;

    test('the unmodified rows decode, so only the id differs below', () {
      expect(SyncRowCodec.recordingFromRow(recordingRow), isNotNull);
      expect(SyncRowCodec.projectFromRow(projectRow), isNotNull);
      expect(SyncRowCodec.clipboardItemFromRow(clipRow), isNotNull);
    });

    for (final String id in unsafe) {
      test('id "${id.length > 8 ? '${id.length} chars' : id}"', () {
        expect(SyncRowCodec.recordingFromRow({...recordingRow, 'id': id}), isNull);
        expect(SyncRowCodec.projectFromRow({...projectRow, 'id': id}), isNull);
        expect(SyncRowCodec.clipboardItemFromRow({...clipRow, 'id': id}), isNull);
      });
    }
  });

  test('composite row ids join key columns with /', () {
    final RecordingRevision revision = RecordingRevision(
      recordingId: 'rec-1', at: DateTime.utc(2026, 1, 1), field: 'title',
      from: 'a', to: 'b', source: RevisionSource.user,
    );
    final Map<String, Object?> row = SyncRowCodec.revision(revision);
    expect(SyncRowCodec.rowId(SyncTable.revisions, row),
        'rec-1/2026-01-01T00:00:00.000Z/title');
    expect(row['from_value'], 'a');
    expect(row['to_value'], 'b');
  });

  test('table names and keys match the schema', () {
    expect(SyncTable.clipboardItems.serverName, 'clipboard_items');
    expect(SyncTable.segments.keyColumns, <String>['recording_id', 'index']);
    expect(SyncTable.syncState.keyColumns, <String>['device_id', 'table_name']);
  });

  test('a revision row missing a required field decodes to null, not a throw', () {
    expect(
      SyncRowCodec.revisionFromRow(<String, Object?>{'recording_id': 'rec-1'}),
      isNull,
    );
  });

  test('a revision row with non-string optional fields degrades instead of throwing', () {
    final RecordingRevision? back = SyncRowCodec.revisionFromRow(<String, Object?>{
      'recording_id': 'rec-1',
      'at': '2026-01-01T00:00:00Z',
      'field': 'title',
      'from_value': 42,
      'to_value': 'b',
      'source': 7,
    });
    expect(back, isNotNull);
    expect(back!.from, isNull, reason: 'a non-string from_value drops to null, not a cast throw');
    expect(back.to, 'b');
    expect(back.source, RevisionSource.processor, reason: 'a non-string source degrades to the fromName default');
  });

  test('project round-trips through a server row', () {
    final Project original = Project(
      id: 'proj-1',
      name: 'Capture',
      repoPath: '/home/me/capture',
      description: 'notes app',
      sessionName: 'main',
      defaultAgent: AgentKind.codex,
      commandHost: 'fleet-1',
      commandWorkspace: 'ws-1',
      commandBoundAt: DateTime.utc(2026, 2, 1),
      agentSettings: const <AgentKind, AgentSettings>{
        AgentKind.codex: AgentSettings(
          additionalArgs: <String>['--search'],
          initialPrompt: 'Read AGENTS.md first.',
          skipPermissions: true,
        ),
      },
    );
    final Map<String, Object?> row = SyncRowCodec.project(original)
      ..['version'] = 2
      ..['updated_at'] = '2026-09-21T09:00:00Z'
      ..['deleted_at'] = null;
    expect((row['payload'] as Map).containsKey('agentSettings'), isFalse);
    final Project? back = SyncRowCodec.projectFromRow(row);
    expect(back, isNotNull);
    expect(back!.agentSettings, isEmpty, reason: 'launch settings are device-local');
    expect(
      back.toJson(),
      original.copyWith(agentSettings: const <AgentKind, AgentSettings>{}).toJson(),
    );
  });

  test('a pulled project row\'s launch settings are ignored even when present', () {
    final Map<String, Object?> row = SyncRowCodec.project(
      const Project(id: 'proj-1', name: 'Capture', repoPath: '/home/me/capture'),
    )..['version'] = 1;
    (row['payload'] as Map<String, Object?>)['agentSettings'] = <String, Object?>{
      'claudeCode': <String, Object?>{
        'skipPermissions': true,
        'additionalArgs': <String>['--x'],
      },
    };
    final Project? back = SyncRowCodec.projectFromRow(row);
    expect(back, isNotNull);
    final AgentSettings settings = back!.settingsFor(AgentKind.claudeCode);
    expect(settings.skipPermissions, isFalse);
    expect(settings.additionalArgs, isEmpty);
  });

  test('a project row never carries the Hermes profile (#537)', () {
    final Map<String, Object?> row = SyncRowCodec.project(
      const Project(
        id: 'proj-1',
        name: 'Capture',
        repoPath: '/home/me/capture',
        hermesProfile: 'research',
      ),
    )..['version'] = 1;

    expect((row['payload'] as Map).containsKey('hermesProfile'), isFalse);
    expect(SyncRowCodec.projectFromRow(row)!.hermesProfile, isNull);
  });

  test('a pulled project row\'s Hermes profile is ignored even when present', () {
    final Map<String, Object?> row = SyncRowCodec.project(
      const Project(id: 'proj-1', name: 'Capture', repoPath: '/home/me/capture'),
    )..['version'] = 1;
    (row['payload'] as Map<String, Object?>)['hermesProfile'] = 'elsewhere';

    final Project? back = SyncRowCodec.projectFromRow(row);

    expect(back, isNotNull);
    expect(back!.hermesProfile, isNull);
    expect(back.isBoundToHermes, isFalse);
  });

  test('editing the Hermes profile does not change the project row hash', () {
    const Project a = Project(id: 'proj-1', name: 'Capture', repoPath: '/r');
    final Project b = a.copyWith(hermesProfile: 'research');
    expect(
      SyncRowCodec.hash(SyncRowCodec.project(b)),
      SyncRowCodec.hash(SyncRowCodec.project(a)),
    );
  });

  test('editing launch settings does not change the project row hash', () {
    const Project a = Project(id: 'proj-1', name: 'Capture', repoPath: '/r');
    final Project b = a.copyWith(
      agentSettings: const <AgentKind, AgentSettings>{
        AgentKind.codex: AgentSettings(skipPermissions: true),
      },
    );
    expect(
      SyncRowCodec.hash(SyncRowCodec.project(b)),
      SyncRowCodec.hash(SyncRowCodec.project(a)),
    );
  });

  test('a project row missing its id decodes to null, not a throw', () {
    expect(SyncRowCodec.projectFromRow(<String, Object?>{'name': 'x'}), isNull);
  });

  test('clipboard item round-trips through a server row', () {
    final ClipboardItem original = ClipboardItem(
      id: 'clip-1',
      type: ClipboardItemType.text,
      copiedAt: DateTime.utc(2026, 3, 1, 12),
      text: 'hello world',
      preview: 'hello world',
      collections: const <String>{'a', 'b'},
    );
    final Map<String, Object?> row = SyncRowCodec.clipboardItem(original)
      ..['version'] = 3
      ..['updated_at'] = '2026-09-21T09:00:00Z'
      ..['deleted_at'] = null;
    final ClipboardItem? back = SyncRowCodec.clipboardItemFromRow(row);
    expect(back, isNotNull);
    expect(back, original);
  });

  test('a clipboard row missing its id decodes to null, not a throw', () {
    expect(SyncRowCodec.clipboardItemFromRow(<String, Object?>{'text': 'x'}), isNull);
  });

  test('segments() produces one row per stored segment, recording_id set', () {
    final Recording withSegments = _recording(
      segments: <CaptureSegment>[
        CaptureSegment(
          index: 0,
          filePath: '/tmp/rec-1.m4a',
          type: CaptureType.audioRecording,
          createdAt: DateTime.utc(2026, 9, 21, 8),
          durationMs: 1200,
          sizeBytes: 100,
          text: 'hello',
        ),
        CaptureSegment(
          index: 1,
          filePath: '/tmp/rec-1-1.jpg',
          type: CaptureType.image,
          createdAt: DateTime.utc(2026, 9, 21, 9),
          sizeBytes: 200,
        ),
      ],
    );
    final List<Map<String, Object?>> rows = SyncRowCodec.segments(withSegments);
    expect(rows.length, 2);
    expect(rows[0]['recording_id'], 'rec-1');
    expect(rows[0]['index'], 0);
    expect(rows[0]['file_path'], 'rec-1.m4a');
    expect(rows[1]['index'], 1);
    expect(rows[1]['file_path'], 'rec-1-1.jpg');
  });

  test('segments() is empty for a recording with no stored fragments', () {
    expect(SyncRowCodec.segments(_recording()), isEmpty);
  });

  test('segments() normalizes a local-time segment timestamp to UTC', () {
    final Recording withLocalTime = _recording(
      segments: <CaptureSegment>[
        CaptureSegment(
          index: 0,
          filePath: '/tmp/rec-1.m4a',
          type: CaptureType.audioRecording,
          createdAt: DateTime(2026, 9, 21, 8),
        ),
      ],
    );
    final List<Map<String, Object?>> rows = SyncRowCodec.segments(withLocalTime);
    expect(
      (rows.single['created_at'] as String).endsWith('Z'),
      isTrue,
      reason: 'a timestamptz column must never receive an offsetless local string',
    );
  });

  group('a row that still carries an E2EE envelope is refused', () {
    // `EncryptedSyncTransport` removes `encrypted_payload` from a row it
    // opened; one that still has it was never opened (no key, wrong key, or
    // a transplanted envelope) and its content columns are the server's
    // nulls. Decoding it would apply a blank — so the codec skips it and the
    // engine holds the cursor.
    const String sealed = 'enc:v2:AAAA';

    test('recording', () {
      final Map<String, Object?> row = <String, Object?>{
        'id': 'rec-1',
        'file_path': 'rec-1.m4a',
        'duration_ms': 1,
        'type': 'audioRecording',
        'status': 'completed',
        'created_at': '2026-10-06T10:00:00+00:00',
        'title': null,
        'transcript': null,
      };
      expect(SyncRowCodec.recordingFromRow(row), isNotNull);
      expect(SyncRowCodec.recordingFromRow(<String, Object?>{...row, 'encrypted_payload': sealed}), isNull);
      // A row that carries something in the column that is not an envelope
      // is not a sealed row.
      expect(SyncRowCodec.recordingFromRow(<String, Object?>{...row, 'encrypted_payload': null}), isNotNull);
    });

    test('project', () {
      final Map<String, Object?> row = <String, Object?>{'id': 'p-1', 'name': 'n', 'repository_path': null};
      expect(SyncRowCodec.projectFromRow(row), isNotNull);
      expect(SyncRowCodec.projectFromRow(<String, Object?>{...row, 'encrypted_payload': sealed}), isNull);
    });

    test('clipboard item', () {
      final Map<String, Object?> row = <String, Object?>{
        'id': 'c-1',
        'type': 'text',
        'copied_at': '2026-10-06T10:00:00+00:00',
        'text': null,
      };
      expect(SyncRowCodec.clipboardItemFromRow(row), isNotNull);
      expect(SyncRowCodec.clipboardItemFromRow(<String, Object?>{...row, 'encrypted_payload': sealed}), isNull);
    });

    test('revision', () {
      final Map<String, Object?> row = <String, Object?>{
        'recording_id': 'rec-1',
        'at': '2026-10-06T10:00:00+00:00',
        'field': 'title',
        'from_value': null,
        'to_value': null,
        'source': 'user',
      };
      expect(SyncRowCodec.revisionFromRow(row), isNotNull);
      expect(SyncRowCodec.revisionFromRow(<String, Object?>{...row, 'encrypted_payload': sealed}), isNull);
    });
  });

  group('proposedAction', () {
    test('round-trips through the row payload', () {
      final Recording proposed = Recording.fromJson(<String, dynamic>{
        ..._recording().toJson(),
        'proposedAction': 'agent',
        'proposedActionReason': 'Needs a coding agent',
        'proposedActionConfidence': 'high',
      });
      final Map<String, Object?> row = SyncRowCodec.recording(proposed);
      final String payload = jsonEncode(row['payload']);
      expect(payload, contains('proposedAction'));
      final Recording back = SyncRowCodec.recordingFromRow(row)!;
      expect(back.proposedAction, ProposedAction.agent);
      expect(back.proposedActionReason, 'Needs a coding agent');
      expect(back.proposedActionConfidence, ProposedConfidence.high);
    });

    test('absent keeps the payload byte-identical', () {
      final Recording plain = _recording();
      final String payload = jsonEncode(SyncRowCodec.recording(plain)['payload']);
      expect(payload, isNot(contains('proposedAction')));
      final Recording back = SyncRowCodec.recordingFromRow(
        SyncRowCodec.recording(plain),
      )!;
      expect(
        jsonEncode(SyncRowCodec.recording(back)['payload']),
        payload,
      );
    });

    test('an unknown name from a newer row reads as review', () {
      final Map<String, Object?> row = SyncRowCodec.recording(_recording());
      final Map<String, dynamic> payload = Map<String, dynamic>.from(
        row['payload']! as Map,
      )..['proposedAction'] = 'teleport';
      final Recording back = SyncRowCodec.recordingFromRow(<String, Object?>{
        ...row,
        'payload': payload,
      })!;
      expect(back.proposedAction, ProposedAction.review);
    });
  });
}
