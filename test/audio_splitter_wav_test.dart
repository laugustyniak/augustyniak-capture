import 'dart:io';
import 'dart:typed_data';

import 'package:augustyniak_capture/features/recordings/data/wav_stream_writer.dart';
import 'package:augustyniak_capture/features/transcription/data/audio_splitter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'video_poster_ffmpeg_test.dart' show ffmpegSkipReason;

void main() {
  group('FfmpegAudioSplitter on a live-take WAV', () {
    late Directory tmp;
    setUp(() async => tmp = await Directory.systemTemp.createTemp('wavsplit'));
    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    // Three seconds of 16 kHz mono silence, cut every second.
    Future<AudioSegments> splitTake({required bool close}) async {
      final File wav = File(p.join(tmp.path, 'take.wav'));
      final WavStreamWriter writer = await WavStreamWriter.open(
        wav,
        sampleRate: 16000,
      );
      await writer.write(Uint8List(3 * 16000 * 2));
      if (close) await writer.close();
      return const FfmpegAudioSplitter().split(wav, const Duration(seconds: 1));
    }

    test('a finished WAV splits into .wav parts', () async {
      final AudioSegments segments = await splitTake(close: true);
      try {
        expect(segments.isSplit, isTrue);
        expect(segments.files, hasLength(3));
        expect(segments.files.map((File f) => p.extension(f.path)), <String>[
          '.wav',
          '.wav',
          '.wav',
        ]);
      } finally {
        await segments.dispose();
      }
    });

    test('a crash-time WAV with open-ended sizes splits too', () async {
      final AudioSegments segments = await splitTake(close: false);
      try {
        expect(segments.files, hasLength(3));
      } finally {
        await segments.dispose();
      }
    });
  }, skip: ffmpegSkipReason());
}
