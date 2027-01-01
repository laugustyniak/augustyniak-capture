import 'package:audioplayers/audioplayers.dart';

import '../domain/call_audio_player.dart';

/// [CallAudioPlayer] backed by its own `audioplayers` [AudioPlayer] instance.
///
/// Deliberately separate from `RecordingsController`'s player so reviewing a
/// call never stops a voice note (and vice versa).
class AudioplayersCallAudioPlayer implements CallAudioPlayer {
  AudioplayersCallAudioPlayer([AudioPlayer? player])
    : _player = player ?? AudioPlayer();

  final AudioPlayer _player;

  @override
  Stream<Duration> get onPositionChanged => _player.onPositionChanged;

  @override
  Stream<Duration> get onDurationChanged => _player.onDurationChanged;

  @override
  Stream<void> get onPlayerComplete => _player.onPlayerComplete;

  @override
  Future<void> playFile(
    String filePath, {
    double speed = 1.0,
    Duration? startAt,
  }) async {
    await _player.play(DeviceFileSource(filePath));
    if (speed != 1.0) {
      await _player.setPlaybackRate(speed);
    }
    if (startAt != null && startAt > Duration.zero) {
      await _player.seek(startAt);
    }
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> resume() => _player.resume();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setPlaybackRate(double rate) => _player.setPlaybackRate(rate);

  @override
  Future<void> dispose() => _player.dispose();
}
