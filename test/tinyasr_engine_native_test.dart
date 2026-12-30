import 'dart:io';

import 'package:augustyniak_capture/features/settings/presentation/settings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/audio_decoder.dart';
import 'package:augustyniak_capture/features/transcription/data/tinyasr_ffi_engine.dart';
import 'package:augustyniak_capture/features/transcription/domain/tinyasr_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/harness.dart';

/// The real TinyASR engine, skipped unless its artifacts are present — the
/// shape of `whisper_engine_native_test.dart`.
///
///   AUG_TINYASR_LIB    the built libaugustyniak_tinyasr.so
///   AUG_TINYASR_MODEL  the unpacked .tzf pack
///   AUG_TINYASR_VAD    the unpacked silero_vad.onnx
///   AUG_TINYASR_AUDIO  a real Polish capture to transcribe
void main() {
  final Map<String, String> env = Platform.environment;
  final List<String?> paths = <String?>[
    env['AUG_TINYASR_LIB'],
    env['AUG_TINYASR_MODEL'],
    env['AUG_TINYASR_VAD'],
    env['AUG_TINYASR_AUDIO'],
  ];
  final bool ready = paths.every(
    (String? path) => path != null && File(path).existsSync(),
  );

  test(
    'transcribes a real Polish capture through the settings controller',
    () async {
      // Linked under the store's own names, which is where the engine looks
      // for the voice-activity model.
      final Directory dir = Directory.systemTemp.createTempSync('aug_tasr_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final String modelPath = p.join(
        dir.path,
        TinyAsrModelCatalog.all.single.fileName,
      );
      Link(modelPath).createSync(File(paths[1]!).absolute.path);
      Link(
        p.join(dir.path, TinyAsrModelCatalog.vad.fileName),
      ).createSync(File(paths[2]!).absolute.path);

      final TinyAsrFfiEngine engine = TinyAsrFfiEngine(
        decoder: const FfmpegAudioDecoder(),
        libraryPath: File(paths[0]!).absolute.path,
      );
      expect(
        engine.isAvailable,
        isTrue,
        reason: engine.unavailableReason ?? 'engine reported unavailable',
      );

      // A profile made the way the Models tab makes one, then the service the
      // drain loop would be handed.
      final SettingsController controller = SettingsController(
        repository: FakeSettingsRepository(),
        tinyAsrEngine: engine,
        localModelPath: (String id) async => modelPath,
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      await controller.useLocalModel(TinyAsrModelCatalog.all.single);

      final String text = await controller.transcriptionService.transcribe(
        File(paths[3]!),
      );
      // The audio is private, so the transcript is never printed or compared.
      expect(text, isNotEmpty);
      expect(
        RegExp('[ąćęłńóśźż]').hasMatch(text.toLowerCase()),
        isTrue,
        reason: 'Polish speech comes back with Polish letters',
      );
    },
    skip: ready ? false : 'AUG_TINYASR_* artifacts not provided',
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
