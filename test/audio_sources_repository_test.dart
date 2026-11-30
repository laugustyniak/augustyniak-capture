import 'dart:io';

import 'package:augustyniak_capture/features/audio_sources/data/audio_source_repository.dart';
import 'package:augustyniak_capture/features/audio_sources/domain/audio_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('audio-sources-test-');
  });

  tearDown(() async {
    await directory.delete(recursive: true);
  });

  test('persists the device-local selection atomically', () async {
    final AudioSourceRepository repository = AudioSourceRepository(
      directoryProvider: () async => directory,
      machineIdentityProvider: () async => 'host-a',
    );

    await repository.save(
      const AudioSourceSelection(
        microphoneId: 'alsa_input.usb',
        systemAudioId: 'alsa_output.pci.monitor',
      ),
    );

    expect(
      await repository.load(),
      const AudioSourceSelection(
        microphoneId: 'alsa_input.usb',
        systemAudioId: 'alsa_output.pci.monitor',
      ),
    );
    expect(
      File('${directory.path}/audio-sources.json.tmp').existsSync(),
      false,
    );
  });

  test('ignores a selection copied from another machine', () async {
    final AudioSourceRepository first = AudioSourceRepository(
      directoryProvider: () async => directory,
      machineIdentityProvider: () async => 'host-a',
    );
    await first.save(
      const AudioSourceSelection(microphoneId: 'host-a-microphone'),
    );

    final AudioSourceRepository copied = AudioSourceRepository(
      directoryProvider: () async => directory,
      machineIdentityProvider: () async => 'host-b',
    );

    expect(await copied.load(), const AudioSourceSelection());
  });

  test(
    'reports unreadable selection instead of silently resetting it',
    () async {
      await File(
        '${directory.path}/audio-sources.json',
      ).writeAsString('{broken');
      final AudioSourceRepository repository = AudioSourceRepository(
        directoryProvider: () async => directory,
        machineIdentityProvider: () async => 'host-a',
      );

      await expectLater(
        repository.load(),
        throwsA(isA<AudioSourceSelectionUnreadableException>()),
      );
    },
  );
}
