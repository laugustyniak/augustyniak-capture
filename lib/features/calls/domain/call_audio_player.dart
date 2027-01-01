/// Platform-free audio playback seam for the Calls module.
abstract interface class CallAudioPlayer {
  Stream<Duration> get onPositionChanged;
  Stream<Duration> get onDurationChanged;
  Stream<void> get onPlayerComplete;

  Future<void> playFile(String filePath, {double speed = 1.0, Duration? startAt});
  Future<void> pause();
  Future<void> resume();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setPlaybackRate(double rate);
  Future<void> dispose();
}
