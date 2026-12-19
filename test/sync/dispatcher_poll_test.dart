import 'dart:io';

import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/sync/domain/sync_row_codec.dart';
import 'package:augustyniak_capture/features/sync/domain/sync_table.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sync_test_support.dart';

/// #553 AC3 (R4): the controller owns the dispatcher poll. A tick is one
/// guarded `syncCloud`, counted here by `recordings` pulls (one per run).
/// Small intervals and polling: the repo does not use fakeAsync, and a
/// negative is "the count settled and stayed there".
void main() {
  mockRecordingChannels();

  const Duration interval = Duration(milliseconds: 30);
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dispatcher-poll-');
    await openSyncDatabase();
    await File('${dir.path}/recordings.json').writeAsString('[]');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<RecordingsController> boot(
    ProbeTransport transport, {
    bool signedIn = true,
    bool initialize = true,
    bool dispose = true,
  }) async {
    final RecordingsController c = buildSyncController(
      dir: dir,
      transport: transport,
      signedIn: signedIn,
    );
    if (dispose) addTearDown(c.dispose);
    if (initialize) await c.initialize();
    return c;
  }

  test('the counter itself: one manual run is one recordings pull', () async {
    final ProbeTransport transport = ProbeTransport();
    final RecordingsController c = await boot(transport);

    await c.syncCloud();

    expect(transport.recordingPulls, 1);
  });

  test('desktop and dispatcher: the poll keeps syncing', () async {
    final ProbeTransport transport = ProbeTransport();
    final RecordingsController c = await boot(transport);

    c.startDispatcherPoll(
      interval: interval,
      isDispatcher: () => true,
      isDesktop: true,
    );

    await waitUntil(
      () => transport.recordingPulls >= 3,
      reason: 'the poll did not tick repeatedly',
    );
    c.stopDispatcherPoll();
  });

  test('desktop but not the dispatcher: never syncs', () async {
    final ProbeTransport transport = ProbeTransport();
    final RecordingsController c = await boot(transport);

    c.startDispatcherPoll(
      interval: interval,
      isDispatcher: () => false,
      isDesktop: true,
    );

    expect(await settledCount(() => transport.recordingPulls), 0);
    c.stopDispatcherPoll();
  });

  test('the switch is read live on every tick', () async {
    final ProbeTransport transport = ProbeTransport();
    final RecordingsController c = await boot(transport);
    bool dispatcher = false;
    c.startDispatcherPoll(
      interval: interval,
      isDispatcher: () => dispatcher,
      isDesktop: true,
    );
    expect(await settledCount(() => transport.recordingPulls), 0);

    dispatcher = true;
    await waitUntil(
      () => transport.recordingPulls >= 2,
      reason: 'turning the switch on never started syncing',
    );

    dispatcher = false;
    final int after = await settledCount(() => transport.recordingPulls);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(
      transport.recordingPulls,
      after,
      reason: 'turning it off stops the syncing without a restart',
    );
    c.stopDispatcherPoll();
  });

  test('a phone never polls, switch or not', () async {
    final ProbeTransport transport = ProbeTransport();
    final RecordingsController c = await boot(transport);

    c.startDispatcherPoll(
      interval: interval,
      isDispatcher: () => true,
      isDesktop: false,
    );

    expect(await settledCount(() => transport.recordingPulls), 0);
  });

  test('signed out: nothing', () async {
    final ProbeTransport transport = ProbeTransport();
    final RecordingsController c = await boot(transport, signedIn: false);

    c.startDispatcherPoll(
      interval: interval,
      isDispatcher: () => true,
      isDesktop: true,
    );

    expect(await settledCount(() => transport.recordingPulls), 0);
    expect(c.lastCloudSyncReport, isNull);
    c.stopDispatcherPoll();
  });

  test('an unreadable index: nothing', () async {
    await File('${dir.path}/recordings.json').writeAsString('not json');
    final ProbeTransport transport = ProbeTransport();
    final RecordingsController c = await boot(transport);
    expect(c.isIndexUnreadable, isTrue);

    c.startDispatcherPoll(
      interval: interval,
      isDispatcher: () => true,
      isDesktop: true,
    );

    expect(await settledCount(() => transport.recordingPulls), 0);
    c.stopDispatcherPoll();
  });

  test('before initialize(): nothing', () async {
    final ProbeTransport transport = ProbeTransport();
    final RecordingsController c = await boot(transport, initialize: false);

    c.startDispatcherPoll(
      interval: interval,
      isDispatcher: () => true,
      isDesktop: true,
    );

    expect(await settledCount(() => transport.recordingPulls), 0);
    c.stopDispatcherPoll();
  });

  test('stopDispatcherPoll ends the ticking', () async {
    final ProbeTransport transport = ProbeTransport();
    final RecordingsController c = await boot(transport);
    c.startDispatcherPoll(
      interval: interval,
      isDispatcher: () => true,
      isDesktop: true,
    );
    await waitUntil(
      () => transport.recordingPulls >= 1,
      reason: 'the poll never ticked',
    );

    c.stopDispatcherPoll();

    final int after = await settledCount(() => transport.recordingPulls);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(transport.recordingPulls, after);
  });

  test('dispose cancels the poll', () async {
    final ProbeTransport transport = ProbeTransport();
    final RecordingsController c = await boot(transport, dispose: false);
    c.startDispatcherPoll(
      interval: interval,
      isDispatcher: () => true,
      isDesktop: true,
    );
    await waitUntil(
      () => transport.recordingPulls >= 1,
      reason: 'the poll never ticked',
    );

    c.dispose();

    final int after = await settledCount(() => transport.recordingPulls);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(transport.recordingPulls, after);
  });

  test('applying a pulled row does not schedule a push of its own', () async {
    // The tick's run pulls another device's row and applies it. Were the
    // apply to schedule an edit sync, a second run would follow and the
    // pull count would reach two.
    final ProbeTransport transport = ProbeTransport();
    final Recording remote = seedRecording(dir, 'remote');
    transport.tables[SyncTable.recordings] = <String, Map<String, Object?>>{
      'remote': <String, Object?>{
        ...SyncRowCodec.recording(remote),
        'version': 1,
        'updated_at': DateTime.now()
            .toUtc()
            .subtract(const Duration(minutes: 5))
            .toIso8601String(),
      },
    };
    final RecordingsController c = await boot(transport);

    c.startDispatcherPoll(
      interval: const Duration(milliseconds: 300),
      isDispatcher: () => true,
      isDesktop: true,
    );
    await waitUntil(
      () => transport.recordingPulls >= 1,
      reason: 'the poll never ticked',
    );
    c.stopDispatcherPoll();

    expect(await settledCount(() => transport.recordingPulls), 1);
    expect(c.recordings.map((Recording r) => r.id), contains('remote'));
    expect(
      transport.pushes.where(
        ((SyncTable, List<Map<String, Object?>>) p) =>
            p.$1 == SyncTable.recordings && p.$2.isNotEmpty,
      ),
      isEmpty,
      reason: 'a pull is not an edit',
    );
  });
}
