import 'dart:async';

import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/shortcuts/data/channel_quick_record_source.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/quick_record.dart';
import 'package:augustyniak_capture/features/shortcuts/presentation/quick_record_dispatcher.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Stands in for the native side: one held command, cleared by [take].
class _Source implements QuickRecordSource {
  QuickRecordCommand? pending;
  void Function()? ping;

  @override
  Future<QuickRecordCommand?> take() async {
    final QuickRecordCommand? command = pending;
    pending = null;
    return command;
  }

  @override
  void listen(void Function() onAvailable) => ping = onAvailable;

  void send(QuickRecordCommand command) {
    pending = command;
    ping?.call();
  }
}

/// Counts the FAB's entry points without opening a microphone.
class _Controller extends RecordingsController {
  _Controller()
    : super(
        repository: RecordingsRepository(),
        transcriptionService: const DisabledTranscriptionService(),
      );

  int starts = 0;
  int stops = 0;
  bool recording = false;

  @override
  bool get isRecording => recording;

  @override
  String? get activeCaptureId => recording ? 'take-$starts' : null;

  @override
  Future<void> startRecording({String? appendTo}) async {
    starts++;
    recording = true;
  }

  @override
  Future<void> stopRecording() async {
    stops++;
    recording = false;
  }
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final String name in <String>[
    'com.llfbandit.record/messages',
    'xyz.luan/audioplayers',
    'xyz.luan/audioplayers.global',
  ]) {
    messenger.setMockMethodCallHandler(
      MethodChannel(name),
      (MethodCall call) async => null,
    );
  }

  late _Source source;
  late _Controller controller;
  late QuickRecordDispatcher dispatcher;

  setUp(() {
    source = _Source();
    controller = _Controller();
    dispatcher = QuickRecordDispatcher(
      source: source,
      recordings: controller,
      start: controller.startRecording,
    )..start();
  });

  test('a cold-start command waits for the load, then runs once', () async {
    source.send(QuickRecordCommand.record);
    await _settle();
    expect(controller.starts, 0);

    await dispatcher.markReady();
    expect(controller.starts, 1);

    await dispatcher.markReady();
    expect(controller.starts, 1);
  });

  test('record never stops a running take', () async {
    await dispatcher.markReady();
    source.send(QuickRecordCommand.record);
    await _settle();
    source.send(QuickRecordCommand.record);
    await _settle();

    expect(controller.starts, 1);
    expect(controller.stops, 0);
  });

  test('toggle starts, then stops through the same controller', () async {
    await dispatcher.markReady();
    source.send(QuickRecordCommand.toggle);
    await _settle();
    source.send(QuickRecordCommand.toggle);
    await _settle();

    expect(controller.starts, 1);
    expect(controller.stops, 1);
  });

  test('a stale stop never starts a recording', () async {
    source.send(QuickRecordCommand.stop);
    await dispatcher.markReady();

    expect(controller.starts, 0);
    expect(controller.stops, 0);
  });

  test('the quick take is claimed once, by its own id', () async {
    await dispatcher.markReady();
    source.send(QuickRecordCommand.record);
    await _settle();

    expect(dispatcher.claimQuickCapture('someone-else'), isFalse);
    expect(dispatcher.claimQuickCapture('take-1'), isTrue);
    expect(dispatcher.claimQuickCapture('take-1'), isFalse);
  });

  test('a FAB take stopped from a trigger is claimed too', () async {
    await dispatcher.markReady();
    await controller.startRecording();
    source.send(QuickRecordCommand.stop);
    await _settle();

    expect(controller.stops, 1);
    expect(dispatcher.claimQuickCapture('take-1'), isTrue);
  });

  test('a command sent while a start is pending waits for it', () async {
    final Completer<void> gate = Completer<void>();
    final _Source slow = _Source();
    int starts = 0;
    final QuickRecordDispatcher gated = QuickRecordDispatcher(
      source: slow,
      recordings: controller,
      start: () async {
        starts++;
        await gate.future;
        controller.recording = true;
      },
    )..start();
    await gated.markReady();

    slow.send(QuickRecordCommand.toggle);
    await _settle();
    slow.send(QuickRecordCommand.toggle);
    await _settle();
    expect(starts, 1);
    expect(controller.stops, 0);

    gate.complete();
    await _settle();
    expect(starts, 1);
    expect(controller.stops, 1);
  });

  test('the channel source reports a command arriving at a running app', () async {
    int pings = 0;
    const ChannelQuickRecordSource().listen(() => pings++);
    await messenger.handlePlatformMessage(
      'ai.augustyniak.capture/quick_record',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('available'),
      ),
      (_) {},
    );
    expect(pings, 1);
  });

  test('the channel source maps the native command names', () async {
    const MethodChannel channel = MethodChannel(
      'ai.augustyniak.capture/quick_record',
    );
    String? reply = 'record';
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      expect(call.method, 'take');
      return reply;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const ChannelQuickRecordSource channelSource = ChannelQuickRecordSource();

    expect(await channelSource.take(), QuickRecordCommand.record);
    reply = 'toggle';
    expect(await channelSource.take(), QuickRecordCommand.toggle);
    reply = 'stop';
    expect(await channelSource.take(), QuickRecordCommand.stop);
    reply = null;
    expect(await channelSource.take(), isNull);
  });
}
