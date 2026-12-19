import 'dart:io';

import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/sync/domain/sync_table.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_sync_transport.dart';
import 'sync_test_support.dart';

/// A hand edit pushes itself. Written as baseline-then-delta so it holds both
/// before and after a capture pushes on its own (#553): settle whatever the
/// capture caused, record the count, and assert the edit adds exactly one.
void main() {
  mockRecordingChannels();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp(
      'augustyniak-capture-edit-triggers-sync-',
    );
    await openSyncDatabase();
    await File('${dir.path}/recordings.json').writeAsString('[]');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  RecordingsController build(
    FakeSyncTransport transport, {
    required bool signedIn,
  }) => buildSyncController(
    dir: dir,
    transport: transport,
    signedIn: signedIn,
    editSyncDelay: const Duration(milliseconds: 20),
  );

  /// `addTextNote` returns before the processing drain has run, and whatever
  /// push the capture itself causes lands after that. Both are waited out
  /// before the baseline is read.
  Future<int> baseline(
    RecordingsController controller,
    FakeSyncTransport transport,
  ) async {
    await settleProcessing(controller);
    return settledCount(() => recordingPushes(transport));
  }

  test('a user edit while signed in pushes once after the debounce', () async {
    final FakeSyncTransport transport = FakeSyncTransport();
    final RecordingsController controller = build(transport, signedIn: true);
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.addTextNote('first body');
    final int before = await baseline(controller, transport);
    final String id = controller.recordings.single.id;

    // Two edits inside one debounce window coalesce into a single run.
    await controller.setTitle(id, 'Edited title');
    await controller.setSummary(id, 'Edited summary');

    await waitUntil(
      () => recordingPushes(transport) > before,
      reason: 'the edit never pushed',
    );
    expect(await settledCount(() => recordingPushes(transport)), before + 1);
    final Map<String, Object?> row =
        transport.tables[SyncTable.recordings]!.values.single;
    expect(row.toString(), contains('Edited title'));
    expect(row.toString(), contains('Edited summary'));
  });

  test('a user edit while signed out never starts a sync', () async {
    final FakeSyncTransport transport = FakeSyncTransport();
    final RecordingsController controller = build(transport, signedIn: false);
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.addTextNote('first body');
    await baseline(controller, transport);
    final String id = controller.recordings.single.id;

    await controller.setTitle(id, 'Edited title');

    expect(await settledCount(() => transport.pushes.length), 0);
    expect(controller.lastCloudSyncReport, isNull);
  });
}
