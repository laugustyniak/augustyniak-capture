import 'dart:async';
import 'dart:io';

import 'package:augustyniak_capture/core/database/app_database.dart';
import 'package:augustyniak_capture/features/auth/domain/auth_gateway.dart';
import 'package:augustyniak_capture/features/auth/domain/auth_identity.dart';
import 'package:augustyniak_capture/features/clipboard/data/clipboard_repository.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_context.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_result.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_service.dart';
import 'package:augustyniak_capture/features/projects/data/projects_repository.dart';
import 'package:augustyniak_capture/features/recordings/data/media_picker.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/data/source_content_hasher.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/screenshot_taker.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/sync/domain/sync_table.dart';
import 'package:augustyniak_capture/features/sync/domain/sync_transport.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:sqlite3/sqlite3.dart';

import '../support/harness.dart';
import 'fake_sync_transport.dart';

/// Signed in or out, switchable mid-test.
class FakeAuthGateway implements AuthGateway {
  FakeAuthGateway({required this.signedIn});

  bool signedIn;

  @override
  AuthIdentity? get currentIdentity =>
      signedIn ? const AuthIdentity(id: 'u1', email: 'u1@example.com') : null;

  @override
  Stream<AuthIdentity?> get identityChanges =>
      const Stream<AuthIdentity?>.empty();

  @override
  Future<bool> signInWithGoogle() async => false;

  @override
  Future<void> signOut() async {}
}

/// The fingerprint is unavailable, so `_computeContentHash` never writes and a
/// capture-time push is the only push there can be. Tests that count pushes
/// use this unless the hash landing is the thing under test.
class UnavailableHasher extends SourceContentHasher {
  const UnavailableHasher();

  @override
  Future<String> hash(File source) async =>
      throw const FileSystemException('hash unavailable');
}

/// A fingerprint that counts its calls and can be held open.
class ProbeHasher extends SourceContentHasher {
  ProbeHasher({this.gate});

  /// Null: answers at once. Otherwise every call waits for it.
  final Completer<void>? gate;
  int calls = 0;

  /// Same shape as the fixtures' `'a' * 64`, built rather than written out.
  static final String value = 'a' * 64;

  @override
  Future<String> hash(File source) async {
    calls++;
    await gate?.future;
    return value;
  }
}

/// Writes a real file on `start` and returns it from `stop`.
class GrantingRecorder implements AudioRecorder {
  String? path;

  @override
  Future<bool> hasPermission({bool request = true}) async => true;

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    this.path = path;
    File(path).writeAsStringSync('audio');
  }

  @override
  Future<String?> stop() async => path;

  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

class WritingScreenshotTaker implements ScreenshotTaker {
  @override
  bool get isAvailable => true;

  @override
  Future<void> capture(File destination) async {
    await destination.writeAsBytes(<int>[1, 2, 3], flush: true);
  }
}

class StubTranscription implements TranscriptionService {
  StubTranscription({this.fail = false, this.gate});

  bool fail;
  Completer<void>? gate;
  int calls = 0;

  @override
  Future<String> transcribe(File audioFile) async {
    calls++;
    await gate?.future;
    if (fail) throw StateError('transcription failed');
    return 'transcribed words';
  }
}

class CountingEnrichment implements EnrichmentService {
  CountingEnrichment({this.fail = false});

  bool fail;
  int calls = 0;

  @override
  Future<EnrichmentResult> enrich(
    String text, {
    EnrichmentContext context = EnrichmentContext.none,
  }) async {
    calls++;
    if (fail) throw StateError('enrichment failed');
    return const EnrichmentResult(category: CaptureCategory.capture);
  }
}

/// A `DisabledEnrichmentService` that notices being called.
class CountingDisabledEnrichment extends DisabledEnrichmentService {
  CountingDisabledEnrichment();

  int calls = 0;

  @override
  Future<EnrichmentResult> enrich(
    String text, {
    EnrichmentContext context = EnrichmentContext.none,
  }) {
    calls++;
    return super.enrich(text, context: context);
  }
}

/// Counts pulls of the `recordings` table (one per sync run) and can hold a
/// push open.
class ProbeTransport extends FakeSyncTransport {
  ProbeTransport() {
    beforePull = (SyncTable table) async {
      if (table == SyncTable.recordings) recordingPulls++;
    };
  }

  int recordingPulls = 0;

  /// Non-null: every push waits for it, after announcing itself.
  Completer<void>? pushGate;
  final Completer<void> pushStarted = Completer<void>();

  @override
  Future<SyncPushResult> push(
    SyncTable table,
    List<Map<String, Object?>> rows,
  ) async {
    if (pushGate != null) {
      if (!pushStarted.isCompleted) pushStarted.complete();
      await pushGate!.future;
    }
    return super.push(table, rows);
  }
}

void mockRecordingChannels() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final String name in <String>[
    'com.llfbandit.record/messages',
    'xyz.luan/audioplayers',
    'xyz.luan/audioplayers.global',
  ]) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          MethodChannel(name),
          (MethodCall call) async => null,
        );
  }
}

Future<void> openSyncDatabase() async {
  AppDatabase.resetForTesting();
  await AppDatabase.getInstance(overrideDb: sqlite3.openInMemory());
}

RecordingsController buildSyncController({
  required Directory dir,
  required FakeSyncTransport transport,
  bool signedIn = true,
  FakeAuthGateway? auth,
  Duration editSyncDelay = Duration.zero,
  TranscriptionService transcription = const DisabledTranscriptionService(),
  EnrichmentService enrichment = const DisabledEnrichmentService(),
  SourceContentHasher hasher = const UnavailableHasher(),
  AudioRecorder? recorder,
  MediaPicker? picker,
  ScreenshotTaker screenshotTaker = const UnavailableScreenshotTaker(),
}) {
  return RecordingsController(
    repository: RecordingsRepository(directoryProvider: () async => dir),
    transcriptionService: transcription,
    enrichmentService: enrichment,
    contentHasher: hasher,
    recorder: recorder ?? FakeRecorder(),
    player: FakePlayer(),
    mediaPicker: picker,
    screenshotTaker: screenshotTaker,
    syncTransportResolver: (_, _) => transport,
    authGateway: auth ?? FakeAuthGateway(signedIn: signedIn),
    projectsRepository: ProjectsRepository(directoryProvider: () async => dir),
    clipboardRepository: LocalJsonClipboardRepository(
      storageDirectoryProvider: () async => dir,
    ),
    syncDeviceId: () async => 'device-1',
    applySyncedProjects: (_) async {},
    applySyncedProjectDelete: (_) async {},
    editSyncDelay: editSyncDelay,
  );
}

/// A row with a real source file under [dir]. Fingerprint seeded as the
/// fixtures do, so the startup backfill adds no hidden write.
Recording seedRecording(
  Directory dir,
  String id, {
  RecordingStatus status = RecordingStatus.completed,
  String? transcript = 'seeded words',
  CaptureCategory? category,
  String? error,
  DateTime? createdAt,
  CaptureType type = CaptureType.text,
  String extension = 'txt',
  bool writeFile = true,
  String body = 'seeded words',
}) {
  final File file = File('${dir.path}/$id.$extension');
  if (writeFile) file.writeAsStringSync(body);
  return Recording(
    id: id,
    filePath: file.path,
    createdAt: createdAt ?? DateTime.now().subtract(const Duration(hours: 1)),
    durationMs: 0,
    sizeBytes: body.length,
    contentHash: ProbeHasher.value,
    status: status,
    type: type,
    transcript: transcript,
    category: category,
    error: error,
  );
}

Future<void> saveSeed(Directory dir, List<Recording> rows) =>
    RecordingsRepository(directoryProvider: () async => dir).saveAll(rows);

int recordingPushes(FakeSyncTransport transport) =>
    transport.pushes.where((p) => p.$1 == SyncTable.recordings).length;

/// Polls [condition]; fails the test with [reason] when it never holds.
Future<void> waitUntil(
  bool Function() condition, {
  String reason = 'condition never held',
  Duration timeout = const Duration(seconds: 10),
}) async {
  final Stopwatch clock = Stopwatch()..start();
  while (!condition() && clock.elapsed < timeout) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue, reason: reason);
}

/// A negative cannot be polled for, so this waits until [read] has been
/// unchanged for [quiet] and answers what it settled on. Used for "no push",
/// and for "exactly one push" after the first one has landed.
Future<int> settledCount(
  int Function() read, {
  Duration quiet = const Duration(milliseconds: 400),
}) async {
  int last = read();
  final Stopwatch since = Stopwatch()..start();
  while (since.elapsed < quiet) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final int now = read();
    if (now != last) {
      last = now;
      since.reset();
    }
  }
  return last;
}

/// `addTextNote` and friends return before the drain has run; a drain write
/// landing after `tearDown` reset `AppDatabase` seeds the next test (#320).
Future<void> settleProcessing(RecordingsController controller) async {
  await waitUntil(
    () => !controller.isProcessing,
    reason: 'processing never drained',
  );
}
