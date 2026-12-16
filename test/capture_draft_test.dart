import 'dart:convert';
import 'dart:io';

import 'package:augustyniak_capture/features/enrichment/domain/enrichment_context.dart';
import 'package:augustyniak_capture/features/enrichment/domain/instruction_writer.dart';
import 'package:augustyniak_capture/features/processing/domain/processor.dart';
import 'package:augustyniak_capture/features/processing/domain/processor_registry.dart';
import 'package:augustyniak_capture/features/recordings/data/capture_draft_store.dart';
import 'package:augustyniak_capture/features/recordings/data/media_picker.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_draft.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_segment.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/capture_draft_controller.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';

class _MemoryRepo extends RecordingsRepository {
  _MemoryRepo(this._dir, [List<Recording>? seed])
    : seed = seed ?? <Recording>[];
  final Directory _dir;
  final List<Recording> seed;
  List<Recording> saved = <Recording>[];

  @override
  Future<Directory> recordingsDirectory() async => _dir;
  @override
  Future<List<Recording>> loadAll() async => seed;
  @override
  Future<void> saveAll(List<Recording> recordings) async {
    saved = List<Recording>.of(recordings);
  }
}

class _GrantingRecorder implements AudioRecorder {
  String? path;

  @override
  Future<bool> hasPermission({bool request = true}) async => true;

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    File(path).writeAsStringSync('dictated words', flush: true);
    this.path = path;
  }

  @override
  Future<String?> stop() async => path;

  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

/// Audio and text "transcribe" to their own bytes; an image to a fixed OCR
/// line, so the test can tell which processor produced which text.
class _EchoProcessor implements Processor {
  @override
  Future<String> process(CaptureSegment segment) =>
      File(segment.filePath).readAsString();
}

class _OcrProcessor implements Processor {
  @override
  Future<String> process(CaptureSegment segment) async => 'text on the photo';
}

class _RecordingWriter implements InstructionWriter {
  final List<String> inputs = <String>[];

  @override
  Future<String> writeInstruction(
    String text, {
    EnrichmentContext context = EnrichmentContext.none,
    String glossary = '',
    bool merged = false,
  }) async {
    inputs.add(text);
    return 'Do the thing.';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final String name in <String>[
    'com.llfbandit.record/messages',
    'xyz.luan/audioplayers',
    'xyz.luan/audioplayers.global',
  ]) {
    messenger.setMockMethodCallHandler(
      MethodChannel(name),
      (MethodCall call) async => null,
    );
  }

  late Directory root;
  late Directory recordingsDir;
  late Directory draftDir;
  late Directory pickedDir;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('capture-draft');
    recordingsDir = await Directory(p.join(root.path, 'recordings')).create();
    draftDir = Directory(p.join(root.path, 'capture-draft'));
    pickedDir = await Directory(p.join(root.path, 'picked')).create();
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  FileCaptureDraftStore store() => FileCaptureDraftStore(() async => draftDir);

  Future<CaptureDraftController> loadedDraft() async {
    final CaptureDraftController draft = CaptureDraftController(
      store(),
      textDebounce: Duration.zero,
    );
    await draft.load();
    return draft;
  }

  Future<PickedMedia> picked(String name, String body) async {
    final File file = File(p.join(pickedDir.path, name));
    await file.writeAsString(body, flush: true);
    return PickedMedia(
      file: file,
      mimeType: FilePickerMediaPicker.mimeForPath(file.path),
    );
  }

  RecordingsController build(
    _MemoryRepo repo, {
    AudioRecorder? recorder,
    InstructionWriter? writer,
  }) {
    final RecordingsController controller = RecordingsController(
      repository: repo,
      transcriptionService: const DisabledTranscriptionService(),
      recorder: recorder,
      processorRegistry: ProcessorRegistry(<CaptureType, Processor>{
        CaptureType.text: _EchoProcessor(),
        CaptureType.audioRecording: _EchoProcessor(),
        CaptureType.image: _OcrProcessor(),
      }),
    );
    if (writer != null) controller.instructionWriter = writer;
    return controller;
  }

  group('CaptureDraft JSON', () {
    test('round-trips items, the text field and the audio id', () {
      final CaptureDraft draft = CaptureDraft(
        items: <CaptureDraftItem>[
          CaptureDraftItem(
            id: 'a',
            kind: CaptureDraftItemKind.text,
            createdAt: DateTime.utc(2026, 12, 9),
            text: 'https://example.com/spec',
          ),
          CaptureDraftItem(
            id: 'b',
            kind: CaptureDraftItemKind.file,
            createdAt: DateTime.utc(2026, 12, 9),
            filePath: '/draft/files/b.png',
            fileName: 'whiteboard.png',
            type: CaptureType.image,
            mimeType: 'image/png',
          ),
        ],
        pendingText: 'half a thought',
        audioId: 'take-1',
      );
      final CaptureDraft back = CaptureDraft.fromJson(
        jsonDecode(jsonEncode(draft.toJson())) as Map<String, dynamic>,
      );
      expect(back.items.map((CaptureDraftItem i) => i.id), <String>['a', 'b']);
      expect(back.items.first.isUrl, isTrue);
      expect(back.items.last.type, CaptureType.image);
      expect(back.items.last.fileName, 'whiteboard.png');
      expect(back.pendingText, 'half a thought');
      expect(back.audioId, 'take-1');
    });

    test('drops unusable items one at a time and degrades unknown values', () {
      final CaptureDraft back = CaptureDraft.fromJson(<String, dynamic>{
        'items': <Object?>[
          'not a map',
          <String, dynamic>{'kind': 'text', 'text': 'no id'},
          <String, dynamic>{'id': 'f', 'kind': 'file'},
          <String, dynamic>{'id': 'ok', 'kind': 'hologram', 'text': 'kept'},
        ],
        'pendingText': 7,
      });
      expect(back.items.single.id, 'ok');
      expect(back.items.single.kind, CaptureDraftItemKind.text);
      expect(back.pendingText, '');
      expect(back.audioId, isNull);
    });
  });

  group('draft on disk', () {
    test(
      'survives a restart: items, copied files and the typed text',
      () async {
        final CaptureDraftController first = await loadedDraft();
        await first.addText('remember the budget');
        expect(
          await first.addFiles(<PickedMedia>[await picked('a.png', 'png')]),
          isNull,
        );
        first.setPendingText('not added yet');
        await first.flush();
        final String copied = first.items.last.filePath!;
        expect(
          p.isWithin(draftDir.path, copied),
          isTrue,
          reason: 'the draft owns a copy, never the picked path',
        );
        first.dispose();

        final CaptureDraftController second = await loadedDraft();
        expect(
          second.items.map((CaptureDraftItem i) => i.text ?? i.fileName),
          <String?>['remember the budget', 'a.png'],
        );
        expect(second.items.last.type, CaptureType.image);
        expect(second.draft.pendingText, 'not added yet');
        second.dispose();
      },
    );

    test('an unreadable draft.json is set aside, not deleted', () async {
      await draftDir.create(recursive: true);
      await File(p.join(draftDir.path, 'draft.json')).writeAsString('{oops');

      final CaptureDraftController draft = await loadedDraft();

      expect(draft.items, isEmpty);
      final List<String> names = draftDir
          .listSync()
          .map((FileSystemEntity e) => p.basename(e.path))
          .toList();
      expect(
        names.where((String n) => n.startsWith('draft.json.unreadable-')),
        hasLength(1),
      );
      draft.dispose();
    });

    test('removing a file item deletes its copy', () async {
      final CaptureDraftController draft = await loadedDraft();
      await draft.addFiles(<PickedMedia>[await picked('a.pdf', 'pdf')]);
      final CaptureDraftItem item = draft.items.single;
      expect(
        item.type,
        CaptureType.file,
        reason: 'an extension nothing processes still attaches as a file',
      );

      await draft.removeItem(item.id);

      expect(draft.items, isEmpty);
      expect(File(item.filePath!).existsSync(), isFalse);
      draft.dispose();
    });
  });

  group('SAVE with a draft', () {
    test('an empty draft adds nothing to the take', () async {
      final _MemoryRepo repo = _MemoryRepo(recordingsDir);
      final RecordingsController controller = build(
        repo,
        recorder: _GrantingRecorder(),
      );
      controller.captureDraft = await loadedDraft();
      await controller.initialize();

      await controller.startRecording();
      await controller.stopRecording();
      await controller.waitForProcessing();

      final Recording item = controller.recordings.single;
      expect(item.segments, hasLength(1));
      expect(item.transcript, 'dictated words');
      controller.dispose();
    });

    test('the take and everything added beside it become one capture, and the '
        'rewrite sees all of it', () async {
      final _MemoryRepo repo = _MemoryRepo(recordingsDir);
      final _RecordingWriter writer = _RecordingWriter();
      final RecordingsController controller = build(
        repo,
        recorder: _GrantingRecorder(),
        writer: writer,
      );
      final CaptureDraftController draft = await loadedDraft();
      controller.captureDraft = draft;
      await controller.initialize();

      await controller.startRecording();
      await draft.addText('context: the Q3 budget');
      await draft.addFiles(<PickedMedia>[await picked('board.png', 'px')]);
      draft.setPendingText('https://example.com/spec');
      await controller.stopRecording();
      await controller.waitForProcessing();

      final Recording item = controller.recordings.single;
      expect(item.segments.map((CaptureSegment s) => s.type), <CaptureType>[
        CaptureType.audioRecording,
        CaptureType.text,
        CaptureType.image,
        CaptureType.text,
      ]);
      expect(p.basename(item.segments[2].filePath), '${item.id}-2.png');
      expect(item.status, RecordingStatus.completed);
      expect(
        item.transcript,
        'dictated words\n\ncontext: the Q3 budget\n\ntext on the photo'
        '\n\nhttps://example.com/spec',
      );
      expect(
        writer.inputs,
        hasLength(1),
        reason: 'one drain over the whole capture, not one per item',
      );
      expect(writer.inputs.single, contains('context: the Q3 budget'));
      expect(writer.inputs.single, contains('https://example.com/spec'));
      expect(writer.inputs.single, contains('text on the photo'));
      expect(draft.draft.isEmpty, isTrue, reason: 'the draft was used up');
      expect(draft.draft.audioId, isNull);
      expect(Directory(p.join(draftDir.path, 'files')).listSync(), isEmpty);
      controller.dispose();
    });

    test(
      'an item that cannot be copied stays in the draft; the audio saves',
      () async {
        final _MemoryRepo repo = _MemoryRepo(recordingsDir);
        final RecordingsController controller = build(
          repo,
          recorder: _GrantingRecorder(),
        );
        final CaptureDraftController draft = await loadedDraft();
        controller.captureDraft = draft;
        await controller.initialize();

        await controller.startRecording();
        await draft.addText('kept note');
        await draft.addFiles(<PickedMedia>[await picked('gone.png', 'px')]);
        final CaptureDraftItem broken = draft.items.last;
        await File(broken.filePath!).delete();
        await controller.stopRecording();
        await controller.waitForProcessing();

        final Recording item = controller.recordings.single;
        expect(item.segments, hasLength(2));
        expect(item.transcript, 'dictated words\n\nkept note');
        expect(draft.items.single.id, broken.id);
        expect(controller.error, isNull);
        controller.dispose();
      },
    );
  });

  group('saveDraft (no recording running)', () {
    test('joins the recording the draft was gathered beside', () async {
      final File audio = File(p.join(recordingsDir.path, 'take-1.m4a'));
      await audio.writeAsString('recovered words');
      final Recording recovered = Recording(
        id: 'take-1',
        filePath: audio.path,
        createdAt: DateTime.utc(2026, 12, 9),
        durationMs: 0,
        sizeBytes: 15,
        status: RecordingStatus.completed,
        type: CaptureType.audioRecording,
        transcript: 'recovered words',
        contentHash: 'a' * 64,
      );
      final _MemoryRepo repo = _MemoryRepo(recordingsDir, <Recording>[
        recovered,
      ]);
      final RecordingsController controller = build(repo);
      final CaptureDraftController draft = await loadedDraft();
      await draft.bindAudio('take-1');
      await draft.addText('the part typed before the crash');
      controller.captureDraft = draft;
      await controller.initialize();

      expect(await controller.saveDraft(), isTrue);
      await controller.waitForProcessing();

      final Recording item = controller.recordings.single;
      expect(item.id, 'take-1');
      expect(item.segments, hasLength(2));
      expect(
        item.transcript,
        'recovered words\n\nthe part typed before the crash',
      );
      expect(draft.draft.isEmpty, isTrue);
      controller.dispose();
    });

    test(
      'after a crash the draft joins the audio recoverOrphans re-adopts, even '
      'while that audio is still being processed',
      () async {
        const String takeId = '3f0c2a52-9d7e-4c1b-8a55-0f2b8e6d1c44';
        await File(
          p.join(recordingsDir.path, '$takeId.m4a'),
        ).writeAsString('recovered words');
        final _MemoryRepo repo = _MemoryRepo(recordingsDir);
        final RecordingsController controller = build(repo);
        final CaptureDraftController draft = await loadedDraft();
        await draft.bindAudio(takeId);
        await draft.addText('typed before the crash');
        controller.captureDraft = draft;
        await controller.initialize();

        await controller.recoverOrphans();
        // Not waiting for the drain: the banner's SAVE can land mid-job.
        expect(await controller.saveDraft(), isTrue);
        await controller.waitForProcessing();

        final Recording item = controller.recordings.single;
        expect(item.id, takeId);
        expect(item.segments, hasLength(2));
        expect(item.segments.every((CaptureSegment s) => !s.isPending), isTrue);
        expect(item.transcript, contains('recovered words'));
        expect(item.transcript, contains('typed before the crash'));
        expect(draft.draft.isEmpty, isTrue);
        controller.dispose();
      },
    );

    test('without that recording the draft becomes a new capture', () async {
      final _MemoryRepo repo = _MemoryRepo(recordingsDir);
      final RecordingsController controller = build(repo);
      final CaptureDraftController draft = await loadedDraft();
      await draft.bindAudio('discarded-take');
      await draft.addFiles(<PickedMedia>[await picked('board.png', 'px')]);
      await draft.addText('what the photo is about');
      controller.captureDraft = draft;
      await controller.initialize();

      expect(await controller.saveDraft(), isTrue);
      await controller.waitForProcessing();

      final Recording item = controller.recordings.single;
      expect(item.type, CaptureType.image);
      expect(p.basename(item.filePath), '${item.id}.png');
      expect(item.segments, hasLength(2));
      expect(item.transcript, 'text on the photo\n\nwhat the photo is about');
      expect(repo.saved, hasLength(1));
      expect(draft.draft.isEmpty, isTrue);
      controller.dispose();
    });
  });
}
