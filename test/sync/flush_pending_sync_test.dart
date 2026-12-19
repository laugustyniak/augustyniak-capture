import 'dart:io';

import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sync_test_support.dart';

/// #553 R1: backgrounding the app must not strand a debounced push. The page
/// calls `flushPendingSync()` on paused/hidden; the controller owns the rule.
void main() {
  mockRecordingChannels();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('flush-pending-sync-');
    await openSyncDatabase();
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<RecordingsController> boot(ProbeTransport transport) async {
    await saveSeed(dir, <Recording>[seedRecording(dir, 'row')]);
    // A debounce long enough that only the flush can explain a push.
    final RecordingsController c = buildSyncController(
      dir: dir,
      transport: transport,
      editSyncDelay: const Duration(minutes: 5),
    );
    addTearDown(c.dispose);
    await c.initialize();
    await settleProcessing(c);
    return c;
  }

  test('a pending edit sync runs now', () async {
    final ProbeTransport transport = ProbeTransport();
    final RecordingsController c = await boot(transport);
    await c.setTitle('row', 'edited');
    expect(recordingPushes(transport), 0, reason: 'still debounced');

    await c.flushPendingSync();

    await waitUntil(
      () => recordingPushes(transport) == 1,
      reason: 'the flush never pushed the pending edit',
    );
    expect(await settledCount(() => recordingPushes(transport)), 1);
  });

  test('with nothing pending it starts no run', () async {
    final ProbeTransport transport = ProbeTransport();
    final RecordingsController c = await boot(transport);

    await c.flushPendingSync();

    expect(await settledCount(() => transport.recordingPulls), 0);
    expect(c.lastCloudSyncReport, isNull);
  });
}
