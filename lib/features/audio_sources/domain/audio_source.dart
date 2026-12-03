class AudioSource {
  const AudioSource({
    required this.id,
    required this.label,
    required this.isMonitor,
  });

  final String id;
  final String label;
  final bool isMonitor;

  @override
  bool operator ==(Object other) =>
      other is AudioSource &&
      other.id == id &&
      other.label == label &&
      other.isMonitor == isMonitor;

  @override
  int get hashCode => Object.hash(id, label, isMonitor);
}

class AudioSourceSnapshot {
  const AudioSourceSnapshot({
    required this.microphones,
    required this.outputs,
    this.defaultMicrophoneId,
  });

  final List<AudioSource> microphones;
  final List<AudioSource> outputs;
  final String? defaultMicrophoneId;
}

class AudioSourceSelection {
  const AudioSourceSelection({this.microphoneId, this.systemAudioId});

  final String? microphoneId;
  final String? systemAudioId;

  AudioSourceSelection copyWith({
    String? microphoneId,
    bool clearMicrophone = false,
    String? systemAudioId,
    bool clearSystemAudio = false,
  }) {
    return AudioSourceSelection(
      microphoneId: clearMicrophone ? null : microphoneId ?? this.microphoneId,
      systemAudioId: clearSystemAudio
          ? null
          : systemAudioId ?? this.systemAudioId,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AudioSourceSelection &&
      other.microphoneId == microphoneId &&
      other.systemAudioId == systemAudioId;

  @override
  int get hashCode => Object.hash(microphoneId, systemAudioId);
}
