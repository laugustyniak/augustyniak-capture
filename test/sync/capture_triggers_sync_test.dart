import 'dart:async';
import 'dart:io';

import 'package:augustyniak_capture/features/recordings/data/media_picker.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/segment_ref.dart';
import 'package:augustyniak_capture/features/recordings/data/capture_draft_store.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/presentation/capture_draft_controller.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/sync/domain/sync_table.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/harness.dart';
import 'fake_sync_transport.dart';
import 'sync_test_support.dart';

/// #553 AC1/AC2: a finished capture pushes itself without a hand edit, and a
/// sync problem never costs the capture. Every count here is "exactly", so a
/// passing run also proves the capture path does not push twice.
///
/// `editSyncDelay` is zero except where coalescing is the point, and the
/// fingerprint is unavailable except where its landing is, so the capture's
/// own push is the only one there can be.
void main() {
  mockRecordingChannels();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('capture-triggers-sync-');
    await openSyncDatabase();
    await File('${dir.path}/recordings.json').writeAsString('[]');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  /// Waits for the first recordings push, then for the count to stop moving.
  Future<int> pushesAfterCapture(FakeSyncTransport transport) async {
    await waitUntil(
      () => recordingPushes(transport) >= 1,
      reason: 'the capture never pushed',
    );
    return settledCount(() => recordingPushes(transport));
  }

  group('signed in: one capture, one push', () {
    test('stopRecording', () async {
      final ProbeTransport transport = ProbeTransport();
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        recorder: GrantingRecorder(),
        transcription: StubTranscription(),
      );
      addTearDown(c.dispose);
      await c.initialize();

      await c.startRecording();
      await c.stopRecording();

      expect(await pushesAfterCapture(transport), 1);
      await settleProcessing(c);
    });

    test('addTextNote', () async {
      final ProbeTransport transport = ProbeTransport();
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        transcription: StubTranscription(),
      );
      addTearDown(c.dispose);
      await c.initialize();

      expect(await c.addTextNote('a note'), isTrue);

      expect(await pushesAfterCapture(transport), 1);
      await settleProcessing(c);
    });

    test('one import', () async {
      final ProbeTransport transport = ProbeTransport();
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        transcription: StubTranscription(),
      );
      addTearDown(c.dispose);
      await c.initialize();
      final File source = File('${dir.path}/incoming.txt')
        ..writeAsStringSync('imported body');

      await c.addImportedFile(source, CaptureType.text);

      expect(c.recordings, hasLength(1));
      expect(await pushesAfterCapture(transport), 1);
      await settleProcessing(c);
    });

    test('addUpload', () async {
      final ProbeTransport transport = ProbeTransport();
      final File source = File('${dir.path}/picked.txt')
        ..writeAsStringSync('picked body');
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        transcription: StubTranscription(),
        picker: FakePicker(PickedMedia(file: source, mimeType: 'text/plain')),
      );
      addTearDown(c.dispose);
      await c.initialize();

      await c.addUpload(CaptureType.text);

      expect(c.recordings, hasLength(1));
      expect(await pushesAfterCapture(transport), 1);
      await settleProcessing(c);
    });

    test('captureScreenshot', () async {
      final ProbeTransport transport = ProbeTransport();
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        screenshotTaker: WritingScreenshotTaker(),
      );
      addTearDown(c.dispose);
      await c.initialize();

      expect(await c.captureScreenshot(), isNotNull);

      expect(await pushesAfterCapture(transport), 1);
      await settleProcessing(c);
    });

    test('mergeSegments', () async {
      final ProbeTransport transport = ProbeTransport();
      await saveSeed(dir, <Recording>[
        seedRecording(dir, 'a', body: 'first'),
        seedRecording(dir, 'b', body: 'second'),
      ]);
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        transcription: StubTranscription(),
        hasher: ProbeHasher(),
      );
      addTearDown(c.dispose);
      await c.initialize();
      await settleProcessing(c);
      final int baseline = await settledCount(() => recordingPushes(transport));
      expect(baseline, 0, reason: 'loading the library pushes nothing');

      final String? merged = await c.mergeSegments(<SegmentRef>[
        const SegmentRef('a', 0),
        const SegmentRef('b', 0),
      ]);

      expect(merged, isNotNull);
      await waitUntil(
        () => recordingPushes(transport) >= 1,
        reason: 'the merge never pushed',
      );
      expect(await settledCount(() => recordingPushes(transport)), 1);
      await settleProcessing(c);
    });

    test('saveDraft attaching to a capture is one run, not two', () async {
      // The attach persists and enqueues, then `saveDraft` enqueues again:
      // two schedule calls that the debounce must fold into one run. The
      // window is wide so the fold is the debounce's doing, not a race.
      final ProbeTransport transport = ProbeTransport();
      await saveSeed(dir, <Recording>[seedRecording(dir, 'take-1')]);
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        transcription: StubTranscription(),
        editSyncDelay: const Duration(milliseconds: 400),
      );
      addTearDown(c.dispose);
      final CaptureDraftController draft = CaptureDraftController(
        FileCaptureDraftStore(() async => Directory('${dir.path}/draft')),
        textDebounce: Duration.zero,
      );
      addTearDown(draft.dispose);
      await draft.load();
      await draft.bindAudio('take-1');
      await draft.addText('typed beside the take');
      c.captureDraft = draft;
      await c.initialize();

      expect(await c.saveDraft(), isTrue);

      expect(await pushesAfterCapture(transport), 1);
      await settleProcessing(c);
    });

    test('two quick captures coalesce into one push', () async {
      final ProbeTransport transport = ProbeTransport();
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        transcription: StubTranscription(),
        editSyncDelay: const Duration(milliseconds: 500),
      );
      addTearDown(c.dispose);
      await c.initialize();

      await c.addTextNote('first');
      await c.addTextNote('second');

      expect(await pushesAfterCapture(transport), 1);
      final List<Map<String, Object?>> rows = transport.pushes
          .where(((SyncTable, List<Map<String, Object?>>) push) {
            return push.$1 == SyncTable.recordings;
          })
          .single
          .$2;
      expect(rows, hasLength(2), reason: 'both captures in the one push');
      await settleProcessing(c);
    });
  });

  group('signed out: a capture never starts a sync', () {
    test('addTextNote and stopRecording', () async {
      final ProbeTransport transport = ProbeTransport();
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        signedIn: false,
        recorder: GrantingRecorder(),
        transcription: StubTranscription(),
      );
      addTearDown(c.dispose);
      await c.initialize();

      await c.addTextNote('a note');
      await c.startRecording();
      await c.stopRecording();
      await settleProcessing(c);

      expect(await settledCount(() => transport.pushes.length), 0);
      expect(transport.recordingPulls, 0);
      expect(c.lastCloudSyncReport, isNull);
    });
  });

  group('AC2: a sync problem never costs the capture', () {
    test('a failing transport leaves the capture saved and intact', () async {
      final ProbeTransport transport = ProbeTransport()
        ..failWith = StateError('server down');
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        transcription: StubTranscription(),
      );
      addTearDown(c.dispose);
      await c.initialize();

      expect(await c.addTextNote('keep this body'), isTrue);
      final Recording saved = c.recordings.single;
      final int length = File(saved.filePath).lengthSync();
      await waitUntil(
        () => c.lastCloudSyncReport != null,
        reason: 'the capture never attempted a sync',
      );
      await settleProcessing(c);

      expect(c.lastCloudSyncReport!.success, isFalse);
      final List<Recording> onDisk = await RecordingsRepository(
        directoryProvider: () async => dir,
      ).loadAll();
      expect(onDisk.map((Recording r) => r.id), contains(saved.id));
      expect(File(saved.filePath).lengthSync(), length);
      expect(c.recordings.single.id, saved.id);
    });

    test('the capture call resolves while its push is still pending', () async {
      final ProbeTransport transport = ProbeTransport()
        ..pushGate = Completer<void>();
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        transcription: StubTranscription(),
      );
      addTearDown(c.dispose);
      await c.initialize();

      final bool saved = await c
          .addTextNote('not held up by the push')
          .timeout(const Duration(seconds: 5));

      expect(saved, isTrue);
      await waitUntil(
        () => transport.pushStarted.isCompleted,
        reason: 'the push never started',
      );
      expect(c.recordings, hasLength(1));
      transport.pushGate!.complete();
      await waitUntil(
        () => c.lastCloudSyncReport != null,
        reason: 'the released push never finished',
      );
      await settleProcessing(c);
    });
  });

  group('R2: a fingerprint that lands later earns a second run', () {
    test(
      'first run finishes before the hash; the hash triggers another',
      () async {
        final ProbeTransport transport = ProbeTransport();
        final Completer<void> gate = Completer<void>();
        final ProbeHasher hasher = ProbeHasher(gate: gate);
        final RecordingsController c = buildSyncController(
          dir: dir,
          transport: transport,
          transcription: StubTranscription(),
          hasher: hasher,
        );
        addTearDown(c.dispose);
        await c.initialize();

        await c.addTextNote('hashed late');

        await waitUntil(
          () =>
              recordingPushes(transport) == 1 && c.lastCloudSyncReport != null,
          reason: 'the first run never finished',
        );
        expect(hasher.calls, greaterThan(0));
        expect(
          await settledCount(() => recordingPushes(transport)),
          1,
          reason: 'no second run while the hash is still pending',
        );

        gate.complete();

        await waitUntil(
          () => recordingPushes(transport) == 2,
          reason: 'the landed hash never earned a second push',
        );
        final String lastRows = transport.pushes
            .where(((SyncTable, List<Map<String, Object?>>) push) {
              return push.$1 == SyncTable.recordings;
            })
            .last
            .$2
            .toString();
        expect(lastRows, contains(ProbeHasher.value));
        await settleProcessing(c);
      },
    );

    test('a row pulled with its hash schedules nothing', () async {
      final ProbeTransport transport = ProbeTransport();
      final ProbeHasher hasher = ProbeHasher();
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        hasher: hasher,
      );
      addTearDown(c.dispose);
      await c.initialize();

      await c.applySyncedRecordings(<Recording>[seedRecording(dir, 'pulled')]);
      await settleProcessing(c);

      expect(await settledCount(() => recordingPushes(transport)), 0);
      expect(hasher.calls, 0);
    });
  });

  group('sync apply and retries never push', () {
    test('applySyncedRecordings', () async {
      final ProbeTransport transport = ProbeTransport();
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        transcription: StubTranscription(),
      );
      addTearDown(c.dispose);
      await c.initialize();

      await c.applySyncedRecordings(<Recording>[
        seedRecording(dir, 'pulled-1'),
        seedRecording(dir, 'pulled-2'),
      ]);
      await settleProcessing(c);

      expect(await settledCount(() => transport.pushes.length), 0);
      expect(c.lastCloudSyncReport, isNull);
    });

    test('resumeInterruptedProcessing', () async {
      final ProbeTransport transport = ProbeTransport();
      await saveSeed(dir, <Recording>[
        seedRecording(
          dir,
          'stuck',
          status: RecordingStatus.pendingTranscription,
          transcript: null,
        ),
      ]);
      final StubTranscription transcription = StubTranscription();
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        transcription: transcription,
      );
      addTearDown(c.dispose);
      await c.initialize();

      await c.resumeInterruptedProcessing();
      await c.waitForProcessing();

      expect(await settledCount(() => transport.pushes.length), 0);
      expect(c.lastCloudSyncReport, isNull);
    });

    test('retryTranscription', () async {
      final ProbeTransport transport = ProbeTransport();
      await saveSeed(dir, <Recording>[
        seedRecording(
          dir,
          'failed',
          status: RecordingStatus.failed,
          transcript: null,
          error: 'boom',
        ),
      ]);
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        transcription: StubTranscription(),
      );
      addTearDown(c.dispose);
      await c.initialize();

      await c.retryTranscription('failed');
      await c.waitForProcessing();

      expect(c.recordings.single.status, RecordingStatus.completed);
      expect(await settledCount(() => transport.pushes.length), 0);
      expect(c.lastCloudSyncReport, isNull);
    });

    test('the drain rerun path', () async {
      // A retry of the row that is mid-job parks it in `_rerunAfterCurrent`;
      // the drain runs it again when the first pass ends.
      final ProbeTransport transport = ProbeTransport();
      await saveSeed(dir, <Recording>[
        seedRecording(
          dir,
          'busy',
          status: RecordingStatus.failed,
          transcript: null,
          error: 'boom',
          type: CaptureType.audioRecording,
          extension: 'm4a',
        ),
      ]);
      // Failing, so the segment has no text afterwards and the rerun really
      // transcribes again instead of skipping a finished segment.
      final StubTranscription transcription = StubTranscription(fail: true)
        ..gate = Completer<void>();
      final RecordingsController c = buildSyncController(
        dir: dir,
        transport: transport,
        transcription: transcription,
      );
      addTearDown(c.dispose);
      await c.initialize();

      await c.retryTranscription('busy');
      await waitUntil(
        () => transcription.calls == 1,
        reason: 'the first job never started',
      );
      await c.retryTranscription('busy');
      transcription.gate!.complete();
      await waitUntil(
        () => transcription.calls == 2,
        reason: 'the rerun never happened',
      );
      await c.waitForProcessing();

      expect(await settledCount(() => transport.pushes.length), 0);
      expect(c.lastCloudSyncReport, isNull);
    });
  });
}
