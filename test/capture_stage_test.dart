import 'dart:io';

import 'package:augustyniak_capture/features/enrichment/domain/enrichment_context.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_service.dart';
import 'package:augustyniak_capture/features/enrichment/domain/instruction_writer.dart';
import 'package:augustyniak_capture/features/processing/domain/processor.dart';
import 'package:augustyniak_capture/features/processing/domain/processor_registry.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_segment.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/clipboard_sink.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const String _raw = 'raw words';
const String _instruction = 'Do the thing.';

class _FakeRepo extends RecordingsRepository {
  _FakeRepo(this._dir);
  final Directory _dir;
  List<Recording> saved = <Recording>[];

  @override
  Future<Directory> recordingsDirectory() async => _dir;

  @override
  Future<List<Recording>> loadAll() async => saved;

  @override
  Future<void> saveAll(List<Recording> recordings) async {
    saved = List<Recording>.from(recordings);
  }
}

class _EchoProcessor implements Processor {
  const _EchoProcessor();

  @override
  Future<String> process(CaptureSegment segment) async =>
      File(segment.filePath).readAsString();
}

class _Clipboard implements ClipboardSink {
  final List<String> copies = <String>[];

  @override
  Future<void> copy(String text) async => copies.add(text);
}

class _Writer implements InstructionWriter {
  _Writer({this.fails = false});
  final bool fails;

  @override
  Future<String> writeInstruction(
    String text, {
    EnrichmentContext context = EnrichmentContext.none,
    String glossary = '',
    bool merged = false,
  }) async {
    if (fails) throw StateError('model down');
    return _instruction;
  }
}

/// Takes the raw transcript, refuses the rewrite that follows.
class _SecondCopyFails implements ClipboardSink {
  int calls = 0;

  @override
  Future<void> copy(String text) async {
    if (++calls == 2) throw StateError('no clipboard');
  }
}

class _BrokenClipboard implements ClipboardSink {
  @override
  Future<void> copy(String text) async => throw StateError('no clipboard');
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

  /// Every distinct stage label the card would have shown, in order.
  Future<List<String>> labels({
    required InstructionWriter writer,
    ClipboardSink? clipboard,
    bool auto = true,
  }) async {
    final Directory dir = await Directory.systemTemp.createTemp('stage');
    addTearDown(() => dir.delete(recursive: true));
    await File('${dir.path}/a.m4a').writeAsString(_raw);
    final RecordingsController c =
        RecordingsController(
            repository: _FakeRepo(dir)
              ..saved = <Recording>[
                Recording(
                  id: 'a',
                  filePath: '${dir.path}/a.m4a',
                  createdAt: DateTime(2026, 12, 30),
                  durationMs: 1000,
                  status: RecordingStatus.failed,
                ),
              ],
            transcriptionService: const DisabledTranscriptionService(),
            enrichmentService: const DisabledEnrichmentService(),
            clipboardSink: clipboard ?? _Clipboard(),
            processorRegistry: ProcessorRegistry(<CaptureType, Processor>{
              CaptureType.audioRecording: const _EchoProcessor(),
            }),
          )
          ..instructionWriter = writer
          ..autoInstruction = auto;
    addTearDown(c.dispose);
    await c.initialize();
    final List<String> seen = <String>[];
    c.addListener(() {
      final String label = c.stageOf(c.recordings.single).label;
      if (seen.isEmpty || seen.last != label) seen.add(label);
    });
    await c.retryTranscription('a');
    await c.waitForProcessing();
    return seen;
  }

  test('with a writer: transcribing, rewriting, then Copied', () async {
    expect(await labels(writer: _Writer()), <String>[
      'Saved',
      'Transcribing…',
      'Rewriting into an instruction…',
      'Copied',
    ]);
  });

  test('with no writer configured there is no rewriting stage', () async {
    expect(await labels(writer: const DisabledInstructionWriter()), <String>[
      'Saved',
      'Transcribing…',
      'Transcribed',
      'Copied',
    ]);
  });

  test('with auto rewrite off there is no rewriting stage', () async {
    expect(await labels(writer: _Writer(), auto: false), <String>[
      'Saved',
      'Transcribing…',
      'Transcribed',
      'Copied',
    ]);
  });

  test('a failed rewrite still ends on Copied for the raw text', () async {
    expect((await labels(writer: _Writer(fails: true))).last, 'Copied');
  });

  test('a rewrite that did not reach the clipboard is not Copied', () async {
    final List<String> seen = await labels(
      writer: _Writer(),
      clipboard: _SecondCopyFails(),
    );
    expect(seen.last, 'Transcribed');
  });

  test('a refusing clipboard is never reported as Copied', () async {
    final List<String> seen = await labels(
      writer: const DisabledInstructionWriter(),
      clipboard: _BrokenClipboard(),
    );
    expect(seen, isNot(contains('Copied')));
    expect(seen.last, 'Transcribed');
  });
}
