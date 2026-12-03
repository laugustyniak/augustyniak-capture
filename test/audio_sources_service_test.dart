import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:augustyniak_capture/features/audio_sources/data/linux_audio_source_service.dart';
import 'package:augustyniak_capture/features/audio_sources/domain/audio_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'separates microphones and output monitors and resolves physical default',
    () async {
      final List<List<String>> calls = <List<String>>[];
      final LinuxAudioSourceService service = LinuxAudioSourceService(
        isLinux: true,
        commandRunner: (String executable, List<String> arguments) async {
          calls.add(<String>[executable, ...arguments]);
          if (arguments.contains('get-default-source')) {
            return ProcessResult(2, 0, '"alsa_input.usb"\n', '');
          }
          return ProcessResult(
            1,
            0,
            jsonEncode(<Map<String, Object?>>[
              <String, Object?>{
                'name': '"alsa_input.usb"',
                'description': 'USB Microphone',
                'monitor_source': '',
              },
              <String, Object?>{
                'name': 'alsa_output.pci.monitor',
                'description': 'Built-in Audio Monitor',
                'monitor_source': 'alsa_output.pci',
              },
            ]),
            '',
          );
        },
      );

      final AudioSourceSnapshot snapshot = await service.load();

      expect(snapshot.microphones.single.id, 'alsa_input.usb');
      expect(snapshot.outputs.single.id, 'alsa_output.pci.monitor');
      expect(snapshot.defaultMicrophoneId, 'alsa_input.usb');
      expect(
        calls,
        contains(equals(<String>['pactl', '--format=json', 'list', 'sources'])),
      );
      expect(calls, contains(equals(<String>['pactl', 'get-default-source'])));
    },
  );

  test('does not call a monitor the default microphone', () async {
    final LinuxAudioSourceService service = LinuxAudioSourceService(
      isLinux: true,
      commandRunner: (String executable, List<String> arguments) async {
        if (arguments.contains('get-default-source')) {
          return ProcessResult(2, 0, 'speaker.monitor\n', '');
        }
        return ProcessResult(
          1,
          0,
          '[{"name":"speaker.monitor","description":"Speaker",'
              '"monitor_source":"speaker"}]',
          '',
        );
      },
    );

    expect((await service.load()).defaultMicrophoneId, isNull);
  });

  test(
    'a timed out native start stays tracked until late cleanup completes',
    () async {
      final Completer<AudioPreviewProcess> pending =
          Completer<AudioPreviewProcess>();
      final _FakePreviewProcess process = _FakePreviewProcess(
        exitOnKill: false,
      );
      final LinuxAudioSourceService service = LinuxAudioSourceService(
        isLinux: true,
        commandTimeout: Duration.zero,
        previewProcessStarter: (_, _) => pending.future,
      );
      bool completed = false;
      Object? failure;
      final Future<void> starting = service
          .preview(const AudioSource(id: 'mic', label: 'Mic', isMonitor: false))
          .then<void>(
            (_) {
              completed = true;
            },
            onError: (Object error) {
              completed = true;
              failure = error;
            },
          );
      await Future<void>.delayed(Duration.zero);
      final bool completedBeforeCleanup = completed;
      pending.complete(process);
      await process.killCalled.future;
      await Future<void>.delayed(Duration.zero);
      final bool completedBeforeExit = completed;
      process.exitCompleter.complete(0);
      await starting;
      expect(completedBeforeCleanup, isFalse);
      expect(completedBeforeExit, isFalse);
      expect(process.killedWith, ProcessSignal.sigterm);
      expect(failure, isA<StateError>());
    },
  );

  test(
    'preview uses parec argv and handles PCM split on an odd byte',
    () async {
      late List<String> startedArguments;
      final _FakePreviewProcess process = _FakePreviewProcess();
      final LinuxAudioSourceService service = LinuxAudioSourceService(
        isLinux: true,
        previewProcessStarter:
            (String executable, List<String> arguments) async {
              expect(executable, 'parec');
              startedArguments = arguments;
              return process;
            },
      );

      final preview = await service.preview(
        const AudioSource(
          id: 'speaker.monitor',
          label: 'Speaker',
          isMonitor: true,
        ),
      );
      final Future<double> firstLevel = preview.levels.first;
      process.stdoutController.add(Uint8List.fromList(<int>[0]));
      process.stdoutController.add(Uint8List.fromList(<int>[64, 0, 192]));

      expect(await firstLevel, closeTo(0.5, 0.01));
      expect(
        startedArguments,
        containsAllInOrder(<String>['--device', 'speaker.monitor']),
      );
      expect(startedArguments, isNot(contains('--raw-name=speaker.monitor')));
      await preview.stop();
      expect(process.killedWith, ProcessSignal.sigterm);
    },
  );
}

class _FakePreviewProcess implements AudioPreviewProcess {
  _FakePreviewProcess({this.exitOnKill = true});

  final bool exitOnKill;
  final Completer<void> killCalled = Completer<void>();
  final StreamController<List<int>> stdoutController =
      StreamController<List<int>>();
  final StreamController<List<int>> stderrController =
      StreamController<List<int>>();
  final Completer<int> exitCompleter = Completer<int>();
  ProcessSignal? killedWith;

  @override
  Stream<List<int>> get stdout => stdoutController.stream;

  @override
  Stream<List<int>> get stderr => stderrController.stream;

  @override
  Future<int> get exitCode => exitCompleter.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killedWith = signal;
    if (!killCalled.isCompleted) killCalled.complete();
    if (exitOnKill && !exitCompleter.isCompleted) exitCompleter.complete(0);
    unawaited(stdoutController.close());
    unawaited(stderrController.close());
    return true;
  }
}
