import 'audio_source.dart';

abstract interface class AudioSourceService {
  bool get isSupported;

  String? get unavailableReason;

  Future<AudioSourceSnapshot> load();

  Future<AudioLevelPreview> preview(AudioSource source);
}

abstract interface class AudioLevelPreview {
  Stream<double> get levels;

  Future<void> stop();
}
