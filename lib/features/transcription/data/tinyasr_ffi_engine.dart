import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../domain/local_transcription_engine.dart';
import '../domain/tinyasr_model.dart';
import 'audio_decoder.dart';
import 'native_library.dart';

// The three functions `native/augustyniak_tinyasr.h` exposes.
typedef _TranscribeNative =
    Int32 Function(
      Pointer<Utf8> modelPath,
      Pointer<Utf8> vadPath,
      Pointer<Float> pcm,
      Int32 sampleCount,
      Pointer<Utf8> language,
      Int32 threads,
      Pointer<Pointer<Utf8>> outText,
    );
typedef _TranscribeDart =
    int Function(
      Pointer<Utf8> modelPath,
      Pointer<Utf8> vadPath,
      Pointer<Float> pcm,
      int sampleCount,
      Pointer<Utf8> language,
      int threads,
      Pointer<Pointer<Utf8>> outText,
    );
typedef _StringFreeNative = Void Function(Pointer<Utf8> text);
typedef _StringFreeDart = void Function(Pointer<Utf8> text);
typedef _AbiVersionNative = Pointer<Utf8> Function();
typedef _AbiVersionDart = Pointer<Utf8> Function();

/// Runs TinyASR in this process, through the C shim in `native/`.
///
/// The twin of `WhisperFfiEngine`, with the same rules: availability decided
/// once at construction, the blocking call off the main isolate, the library
/// found beside the executable. A Rust panic inside it aborts the whole app —
/// see the shim's header.
///
/// The voice-activity model is not a parameter: it is read from the directory
/// holding `modelPath`, where the model store installs the two together.
class TinyAsrFfiEngine implements LocalTranscriptionEngine {
  TinyAsrFfiEngine({AudioDecoder? decoder, String? libraryPath})
    : _decoder = decoder ?? const UnavailableAudioDecoder(),
      _libraryPath = libraryPath ?? defaultLibraryPath() {
    _probe();
  }

  final AudioDecoder _decoder;
  final String _libraryPath;

  String? _reason;

  static String defaultLibraryPath() =>
      bundledLibraryPath('augustyniak_tinyasr');

  void _probe() {
    if (!Platform.isLinux) {
      _reason =
          'TinyASR is not built for ${Platform.operatingSystem} yet. Use '
          'another profile here.';
      return;
    }
    if (!_decoder.isAvailable) {
      _reason =
          'On-device transcription needs an audio decoder this build does not '
          'have. Install ffmpeg, or use a remote profile here.';
      return;
    }
    try {
      DynamicLibrary.open(_libraryPath)
          .lookupFunction<_AbiVersionNative, _AbiVersionDart>(
            'aug_tinyasr_abi_version',
          )()
          .toDartString();
      _reason = null;
    } catch (exception) {
      _reason =
          'The TinyASR library could not be loaded from $_libraryPath. This '
          'build may not ship it. ($exception)';
    }
  }

  @override
  bool get isAvailable => _reason == null;

  @override
  String? get unavailableReason => _reason;

  @override
  Future<String> transcribe({
    required File audio,
    required String modelPath,
    String? language,
  }) async {
    final String? reason = _reason;
    if (reason != null) throw LocalTranscriptionUnavailableException(reason);

    final String vadPath = p.join(
      p.dirname(modelPath),
      TinyAsrModelCatalog.vad.fileName,
    );
    for (final String path in <String>[modelPath, vadPath]) {
      if (!await File(path).exists()) {
        throw FileSystemException('Model file is missing.', path);
      }
    }

    final DecodedAudio decoded = await _decoder.decodeToPcm(audio);
    try {
      final Uint8List bytes = await decoded.file.readAsBytes();
      final String libraryPath = _libraryPath;
      final String? lang = language?.trim();
      return await Isolate.run(
        () => _transcribeBlocking(
          libraryPath: libraryPath,
          modelPath: modelPath,
          vadPath: vadPath,
          pcmBytes: bytes,
          language: lang,
        ),
      );
    } finally {
      await decoded.dispose();
    }
  }
}

String _transcribeBlocking({
  required String libraryPath,
  required String modelPath,
  required String vadPath,
  required Uint8List pcmBytes,
  required String? language,
}) {
  final DynamicLibrary library = DynamicLibrary.open(libraryPath);
  final _TranscribeDart transcribe = library
      .lookupFunction<_TranscribeNative, _TranscribeDart>(
        'aug_tinyasr_transcribe',
      );
  final _StringFreeDart stringFree = library
      .lookupFunction<_StringFreeNative, _StringFreeDart>(
        'aug_tinyasr_string_free',
      );

  final int sampleCount = pcmBytes.lengthInBytes ~/ 4;
  if (sampleCount == 0) {
    throw const LocalTranscriptionUnavailableException(
      'The decoded audio was empty.',
    );
  }

  return using((Arena arena) {
    final Pointer<Float> pcm = arena<Float>(sampleCount);
    pcm
        .asTypedList(sampleCount)
        .setAll(0, pcmBytes.buffer.asFloat32List(0, sampleCount));
    final Pointer<Pointer<Utf8>> out = arena<Pointer<Utf8>>();

    final int code = transcribe(
      modelPath.toNativeUtf8(allocator: arena),
      vadPath.toNativeUtf8(allocator: arena),
      pcm,
      sampleCount,
      (language ?? '').toNativeUtf8(allocator: arena),
      inferenceThreadCount(),
      out,
    );
    final Pointer<Utf8> answer = out.value;
    final String text = answer == nullptr ? '' : answer.toDartString();
    if (answer != nullptr) stringFree(answer);
    if (code != 0) {
      throw LocalTranscriptionUnavailableException(
        text.isEmpty ? 'On-device transcription failed.' : text,
      );
    }
    return joinTinyAsrWords(text);
  });
}

/// Turns the shim's answer — one array of word objects per piece — into text.
///
/// Words are separated by a space unless the engine marks one `join`: written
/// without a space before it.
String joinTinyAsrWords(String json) {
  final StringBuffer text = StringBuffer();
  for (final Object? piece in jsonDecode(json) as List<Object?>) {
    for (final Object? item in piece! as List<Object?>) {
      final Map<String, Object?> word = item! as Map<String, Object?>;
      if (text.isNotEmpty && word['join'] != true) text.write(' ');
      text.write(word['text']! as String);
    }
  }
  return text.toString().trim();
}
