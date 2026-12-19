import 'dart:io';

import 'package:augustyniak_capture/features/enrichment/domain/enrichment_service.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sync_test_support.dart';

/// #553 R11: the dispatcher host resumes unfinished work its phone could not
/// finish. `resumeUnfinishedOnDispatcher()` is the unit; the poll tick calls
/// it after its own `syncCloud()`, and only past the dispatcher+desktop gates.
void main() {
  mockRecordingChannels();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dispatcher-resume-');
    await openSyncDatabase();
    await File('${dir.path}/recordings.json').writeAsString('[]');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  /// A failed audio row whose media is on this device.
  Recording failedAudio(
    String id, {
    String error = 'transcription failed',
    DateTime? createdAt,
    bool writeFile = true,
  }) => seedRecording(
    dir,
    id,
    status: RecordingStatus.failed,
    transcript: null,
    error: error,
    createdAt: createdAt,
    type: CaptureType.audioRecording,
    extension: 'm4a',
    writeFile: writeFile,
  );

  Future<RecordingsController> boot(
    List<Recording> seed, {
    StubTranscription? transcription,
    EnrichmentService? enrichment,
    bool signedIn = true,
  }) async {
    await saveSeed(dir, seed);
    final RecordingsController c = buildSyncController(
      dir: dir,
      transport: ProbeTransport(),
      signedIn: signedIn,
      transcription: transcription ?? StubTranscription(),
      enrichment: enrichment ?? const DisabledEnrichmentService(),
    );
    addTearDown(c.dispose);
    await c.initialize();
    await c.waitForProcessing();
    return c;
  }

  Future<void> resumeAndDrain(RecordingsController c) async {
    await c.resumeUnfinishedOnDispatcher();
    await c.waitForProcessing();
  }

  Map<String, List<int>> sourceBytes() => <String, List<int>>{
    for (final FileSystemEntity e in dir.listSync())
      if (e is File && !e.path.endsWith('.json') && !e.path.contains('.db'))
        e.path: e.readAsBytesSync(),
  };

  group('failed rows', () {
    test(
      'local media is retried once; a second pass does not repeat it',
      () async {
        final StubTranscription transcription = StubTranscription(fail: true);
        final RecordingsController c = await boot(<Recording>[
          failedAudio('f1'),
        ], transcription: transcription);
        final Map<String, List<int>> before = sourceBytes();

        await resumeAndDrain(c);
        expect(await settledCount(() => transcription.calls), 1);

        await resumeAndDrain(c);
        expect(
          await settledCount(() => transcription.calls),
          1,
          reason: 'attempted this session, so not again',
        );
        expect(sourceBytes(), before, reason: 'a source is never touched');
      },
    );

    test('a successful retry completes the row', () async {
      final StubTranscription transcription = StubTranscription();
      final RecordingsController c = await boot(<Recording>[
        failedAudio('f1'),
      ], transcription: transcription);

      await resumeAndDrain(c);

      expect(transcription.calls, 1);
      expect(c.recordings.single.status, RecordingStatus.completed);
    });

    test('cancelled by the user is left alone', () async {
      final StubTranscription transcription = StubTranscription();
      final RecordingsController c = await boot(<Recording>[
        failedAudio('f1', error: 'Cancelled by user'),
      ], transcription: transcription);

      await resumeAndDrain(c);

      expect(await settledCount(() => transcription.calls), 0);
      expect(c.recordings.single.status, RecordingStatus.failed);
    });

    test('older than 24 hours is left alone', () async {
      final StubTranscription transcription = StubTranscription();
      final RecordingsController c = await boot(<Recording>[
        failedAudio(
          'f1',
          createdAt: DateTime.now().subtract(const Duration(hours: 25)),
        ),
      ], transcription: transcription);

      await resumeAndDrain(c);

      expect(await settledCount(() => transcription.calls), 0);
    });

    test(
      'missing media is not attempted, and not marked: it is retried after the media lands',
      () async {
        final StubTranscription transcription = StubTranscription();
        final Recording row = failedAudio('f1', writeFile: false);
        final RecordingsController c = await boot(<Recording>[
          row,
        ], transcription: transcription);

        await resumeAndDrain(c);
        expect(await settledCount(() => transcription.calls), 0);

        File(row.filePath).writeAsStringSync('seeded words');
        await resumeAndDrain(c);

        expect(await settledCount(() => transcription.calls), 1);
      },
    );
  });

  group('rows enrichment never reached', () {
    Recording unenriched(
      String id, {
      CaptureCategory? category,
      DateTime? at,
    }) => seedRecording(dir, id, category: category, createdAt: at);

    test('completed with no category is enriched once', () async {
      final CountingEnrichment enrichment = CountingEnrichment(fail: true);
      final RecordingsController c = await boot(<Recording>[
        unenriched('e1'),
      ], enrichment: enrichment);
      final Map<String, List<int>> before = sourceBytes();

      await resumeAndDrain(c);
      await waitUntil(
        () => enrichment.calls >= 1,
        reason: 'the host never enriched the capture',
      );
      expect(await settledCount(() => enrichment.calls), 1);

      await resumeAndDrain(c);
      expect(
        await settledCount(() => enrichment.calls),
        1,
        reason: 'attempted this session, so not again',
      );
      expect(sourceBytes(), before);
    });

    test('a category already set means it ran: no call', () async {
      final CountingEnrichment enrichment = CountingEnrichment();
      final RecordingsController c = await boot(<Recording>[
        unenriched('e1', category: CaptureCategory.capture),
      ], enrichment: enrichment);

      await resumeAndDrain(c);

      expect(await settledCount(() => enrichment.calls), 0);
    });

    test('older than 24 hours is left alone', () async {
      final CountingEnrichment enrichment = CountingEnrichment();
      final RecordingsController c = await boot(<Recording>[
        unenriched(
          'e1',
          at: DateTime.now().subtract(const Duration(hours: 25)),
        ),
      ], enrichment: enrichment);

      await resumeAndDrain(c);

      expect(await settledCount(() => enrichment.calls), 0);
    });

    test('enrichment not configured: the model is never called', () async {
      final CountingDisabledEnrichment enrichment =
          CountingDisabledEnrichment();
      final RecordingsController c = await boot(<Recording>[
        unenriched('e1'),
      ], enrichment: enrichment);

      await resumeAndDrain(c);

      expect(await settledCount(() => enrichment.calls), 0);
    });
  });

  group('the poll tick gates it', () {
    Future<(RecordingsController, StubTranscription)> bootFailed() async {
      final StubTranscription transcription = StubTranscription(fail: true);
      final RecordingsController c = await boot(<Recording>[
        failedAudio('f1'),
      ], transcription: transcription);
      return (c, transcription);
    }

    test('dispatcher on desktop: the tick resumes after its sync', () async {
      final (RecordingsController c, StubTranscription t) = await bootFailed();

      c.startDispatcherPoll(
        interval: const Duration(milliseconds: 30),
        isDispatcher: () => true,
        isDesktop: true,
      );

      await waitUntil(
        () => t.calls >= 1,
        reason: 'the tick never resumed the failed row',
      );
      expect(await settledCount(() => t.calls), 1);
      c.stopDispatcherPoll();
    });

    test('not the dispatcher: nothing is resumed', () async {
      final (RecordingsController c, StubTranscription t) = await bootFailed();

      c.startDispatcherPoll(
        interval: const Duration(milliseconds: 30),
        isDispatcher: () => false,
        isDesktop: true,
      );

      expect(await settledCount(() => t.calls), 0);
      c.stopDispatcherPoll();
    });

    test('a phone: nothing is resumed', () async {
      final (RecordingsController c, StubTranscription t) = await bootFailed();

      c.startDispatcherPoll(
        interval: const Duration(milliseconds: 30),
        isDispatcher: () => true,
        isDesktop: false,
      );

      expect(await settledCount(() => t.calls), 0);
    });
  });

  test('a capture never resumes anything: only the tick does', () async {
    final StubTranscription transcription = StubTranscription(fail: true);
    final RecordingsController c = await boot(<Recording>[
      failedAudio('f1'),
    ], transcription: transcription);

    await c.addTextNote('a new capture');
    await c.waitForProcessing();

    expect(await settledCount(() => transcription.calls), 0);
  });
}
