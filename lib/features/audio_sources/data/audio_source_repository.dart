import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domain/audio_source.dart';

typedef AudioSourcesDirectoryProvider = Future<Directory> Function();
typedef MachineIdentityProvider = Future<String> Function();

class AudioSourceSelectionUnreadableException implements Exception {
  const AudioSourceSelectionUnreadableException(this.reason);

  final String reason;

  @override
  String toString() =>
      'The saved audio source selection cannot be read. $reason';
}

class AudioSourceRepository {
  AudioSourceRepository({
    AudioSourcesDirectoryProvider? directoryProvider,
    MachineIdentityProvider? machineIdentityProvider,
  }) : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory,
       _machineIdentityProvider =
           machineIdentityProvider ?? _defaultMachineIdentity;

  final AudioSourcesDirectoryProvider _directoryProvider;
  final MachineIdentityProvider _machineIdentityProvider;

  Future<AudioSourceSelection> load() async {
    final File file = await _file();
    if (!await file.exists()) return const AudioSourceSelection();

    try {
      final String raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        throw const FormatException('The file is empty.');
      }
      final dynamic decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> || decoded['version'] != 1) {
        throw const FormatException('The file has an unsupported format.');
      }
      final String machineId = await _machineIdentityProvider();
      if (decoded['machineId'] != machineId) {
        return const AudioSourceSelection();
      }
      final dynamic microphoneId = decoded['microphoneId'];
      final dynamic systemAudioId = decoded['systemAudioId'];
      if (microphoneId is! String? || systemAudioId is! String?) {
        throw const FormatException('A selected device identifier is invalid.');
      }
      return AudioSourceSelection(
        microphoneId: microphoneId,
        systemAudioId: systemAudioId,
      );
    } catch (error) {
      if (error is AudioSourceSelectionUnreadableException) rethrow;
      throw AudioSourceSelectionUnreadableException(error.toString());
    }
  }

  Future<void> save(AudioSourceSelection selection) async {
    final File file = await _file();
    await file.parent.create(recursive: true);
    final File temporary = File('${file.path}.tmp');
    final String machineId = await _machineIdentityProvider();
    final String payload = jsonEncode(<String, Object?>{
      'version': 1,
      'machineId': machineId,
      'microphoneId': selection.microphoneId,
      'systemAudioId': selection.systemAudioId,
    });
    await temporary.writeAsString(payload, flush: true);
    await temporary.rename(file.path);
  }

  Future<File> _file() async {
    final Directory directory = await _directoryProvider();
    return File(p.join(directory.path, 'audio-sources.json'));
  }

  static Future<String> _defaultMachineIdentity() async {
    if (Platform.isLinux) {
      for (final String path in <String>[
        '/etc/machine-id',
        '/var/lib/dbus/machine-id',
      ]) {
        final File machineId = File(path);
        if (await machineId.exists()) {
          final String value = (await machineId.readAsString()).trim();
          if (value.isNotEmpty) return value;
        }
      }
      throw StateError('The Linux machine identity is unavailable.');
    }
    return Platform.localHostname;
  }
}
