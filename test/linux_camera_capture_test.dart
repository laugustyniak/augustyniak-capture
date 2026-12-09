import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:augustyniak_capture/features/recordings/data/linux_camera_capture.dart';
import 'package:augustyniak_capture/features/recordings/domain/camera_capture.dart';

class _FakeProcess implements CameraProcess {
  final Completer<int> _exit = Completer<int>();
  final List<String> stdin = <String>[];
  final List<bool> kills = <bool>[];

  /// What ffmpeg does on `q`: finish and exit. Only a real `q` write counts.
  bool exitsOnQuit = true;
  int exitCodeOnQuit = 0;

  /// A process stuck in an uninterruptible open: SIGTERM, and optionally
  /// SIGKILL, change nothing.
  bool ignoresSigterm = false;
  bool ignoresSigkill = false;

  String stderr = '';

  bool get killed => kills.isNotEmpty;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  Future<String> readStderrTail() async => stderr;

  void finish(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
  }

  @override
  void writeStdin(String text) {
    stdin.add(text);
    if (text.contains('q') && exitsOnQuit) finish(exitCodeOnQuit);
  }

  @override
  void kill({bool force = false}) {
    kills.add(force);
    if (force ? !ignoresSigkill : !ignoresSigterm) finish(255);
  }
}

class _FakeLauncher implements CameraProcessLauncher {
  final List<List<String>> started = <List<String>>[];
  final List<_FakeProcess> processes = <_FakeProcess>[];
  Object? startFailure;

  /// Runs when a process starts; `args.last` is the output path.
  void Function(_FakeProcess process, List<String> args)? onStart;

  @override
  Future<CameraProcess> start(String executable, List<String> arguments) async {
    if (startFailure != null) throw startFailure!;
    started.add(<String>[executable, ...arguments]);
    final _FakeProcess process = _FakeProcess();
    processes.add(process);
    onStart?.call(process, arguments);
    return process;
  }
}

void main() {
  late Directory dir;
  late _FakeLauncher launcher;
  late List<String> devices;
  late File destination;
  late Future<bool> Function(Future<void> ended) prompt;
  late LinuxCameraCapture camera;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('linux_camera_');
    launcher = _FakeLauncher();
    devices = <String>['/dev/video0', '/dev/video2'];
    prompt = (Future<void> ended) async => true;
    destination = File(p.join(dir.path, 'take.jpg'));
    camera = LinuxCameraCapture(
      launcher: launcher,
      listDevices: () => devices,
      promptStop: (Future<void> ended) => prompt(ended),
    );
  });

  tearDown(() => dir.deleteSync(recursive: true));

  group('availability', () {
    test('false with no video device, true with one', () {
      devices = <String>[];
      camera.refreshDevices();
      expect(camera.isAvailable, isFalse);
      devices = <String>['/dev/video0'];
      camera.refreshDevices();
      expect(camera.isAvailable, isTrue);
    });

    test('no device fails at use and starts no process', () async {
      devices = <String>[];
      await expectLater(
        camera.takePhoto(destination),
        throwsA(isA<CameraUnavailableException>()),
      );
      await expectLater(
        camera.startVideo(destination),
        throwsA(isA<CameraUnavailableException>()),
      );
      expect(launcher.started, isEmpty);
    });

    test('missing ffmpeg fails at use as unavailable', () async {
      launcher.startFailure = const ProcessException('ffmpeg', <String>[]);
      await expectLater(
        camera.takePhoto(destination),
        throwsA(isA<CameraUnavailableException>()),
      );
      await expectLater(
        camera.startVideo(destination),
        throwsA(isA<CameraUnavailableException>()),
      );
    });
  });

  group('photo', () {
    test(
      'grabs one frame from the first device into the destination',
      () async {
        launcher.onStart = (_FakeProcess pr, List<String> args) {
          File(args.last).writeAsBytesSync(<int>[1, 2, 3]);
          pr.finish(0);
        };

        final String? path = await camera.takePhoto(destination);

        expect(path, destination.path);
        final List<String> args = launcher.started.single;
        expect(args.first, 'ffmpeg');
        expect(args.join(' '), contains('-f v4l2 -i /dev/video0'));
        expect(args.join(' '), contains('-frames:v 1'));
        // No shell: the comma is escaped for ffmpeg's filter parser only.
        expect(args, contains(r'select=gte(n\,8)'));
        expect(args.indexOf('-vf'), lessThan(args.indexOf('-frames:v')));
        expect(args.last, destination.path);
      },
    );

    test('non-zero exit throws and leaves no file', () async {
      launcher.onStart = (_FakeProcess pr, List<String> args) {
        File(args.last).writeAsBytesSync(<int>[9]);
        pr.stderr = 'Device or resource busy';
        pr.finish(1);
      };

      await expectLater(
        camera.takePhoto(destination),
        throwsA(
          isA<CameraUnavailableException>().having(
            (CameraUnavailableException e) => e.message,
            'message',
            contains('busy'),
          ),
        ),
      );
      expect(destination.existsSync(), isFalse);
    });

    test('exit 0 with no output is an error, not a capture', () async {
      launcher.onStart = (_FakeProcess pr, List<String> args) => pr.finish(0);
      await expectLater(
        camera.takePhoto(destination),
        throwsA(isA<CameraUnavailableException>()),
      );
    });
  });

  group('video', () {
    File mp4() => File(p.join(dir.path, 'take.mp4'));

    void writesOutput(_FakeProcess pr, List<String> args) =>
        File(args.last).writeAsBytesSync(<int>[1, 2, 3, 4]);

    test('stop sends q, waits for exit 0 and returns the path', () async {
      launcher.onStart = writesOutput;

      final String? path = await camera.startVideo(mp4());

      expect(path, mp4().path);
      expect(launcher.processes.single.stdin.join(), 'q');
      expect(launcher.processes.single.killed, isFalse);
      final String args = launcher.started.single.join(' ');
      expect(args, contains('-f v4l2 -i /dev/video0'));
      expect(args, contains('-f pulse'));
    });

    test('cancel kills ffmpeg, deletes the file and returns null', () async {
      launcher.onStart = writesOutput;
      prompt = (Future<void> ended) async => false;

      final String? path = await camera.startVideo(mp4());

      expect(path, isNull);
      expect(launcher.processes.single.killed, isTrue);
      expect(mp4().existsSync(), isFalse);
    });

    test('ffmpeg dying mid-take throws and deletes the partial', () async {
      launcher.onStart = (_FakeProcess pr, List<String> args) {
        writesOutput(pr, args);
        pr.stderr = 'No such device';
        scheduleMicrotask(() => pr.finish(1));
      };
      prompt = (Future<void> ended) async {
        await ended;
        return true;
      };

      await expectLater(
        camera.startVideo(mp4()),
        throwsA(isA<CameraUnavailableException>()),
      );
      expect(mp4().existsSync(), isFalse);
    });

    test('a non-zero exit after q is a failure, partial deleted', () async {
      launcher.onStart = (_FakeProcess pr, List<String> args) {
        writesOutput(pr, args);
        pr.exitCodeOnQuit = 1;
      };

      await expectLater(
        camera.startVideo(mp4()),
        throwsA(isA<CameraUnavailableException>()),
      );
      expect(mp4().existsSync(), isFalse);
    });

    test('a hung ffmpeg is killed after the grace period', () async {
      launcher.onStart = (_FakeProcess pr, List<String> args) {
        writesOutput(pr, args);
        pr.exitsOnQuit = false;
      };
      final LinuxCameraCapture slow = LinuxCameraCapture(
        launcher: launcher,
        listDevices: () => devices,
        promptStop: (Future<void> ended) async => true,
        stopGrace: const Duration(milliseconds: 20),
      );

      await expectLater(
        slow.startVideo(mp4()),
        throwsA(isA<CameraUnavailableException>()),
      );
      expect(launcher.processes.single.killed, isTrue);
      expect(mp4().existsSync(), isFalse);
    });
  });

  group('a process that will not die', () {
    File mp4() => File(p.join(dir.path, 'hang.mp4'));

    LinuxCameraCapture fast() => LinuxCameraCapture(
      launcher: launcher,
      listDevices: () => devices,
      promptStop: (Future<void> ended) => prompt(ended),
      photoTimeout: const Duration(milliseconds: 20),
      stopGrace: const Duration(milliseconds: 20),
    );

    test('discard escalates to SIGKILL when SIGTERM is ignored', () async {
      launcher.onStart = (_FakeProcess pr, List<String> args) {
        File(args.last).writeAsBytesSync(<int>[1]);
        pr.ignoresSigterm = true;
      };
      prompt = (Future<void> ended) async => false;

      expect(await fast().startVideo(mp4()), isNull);
      expect(launcher.processes.single.kills, <bool>[false, true]);
      expect(mp4().existsSync(), isFalse);
    });

    test('discard still returns when even SIGKILL is ignored', () async {
      launcher.onStart = (_FakeProcess pr, List<String> args) {
        File(args.last).writeAsBytesSync(<int>[1]);
        pr.ignoresSigterm = true;
        pr.ignoresSigkill = true;
      };
      prompt = (Future<void> ended) async => false;

      expect(await fast().startVideo(mp4()), isNull);
      expect(mp4().existsSync(), isFalse);
    });

    test('a hung photo escalates and throws instead of waiting', () async {
      launcher.onStart = (_FakeProcess pr, List<String> args) {
        pr.ignoresSigterm = true;
        pr.ignoresSigkill = true;
      };
      await expectLater(
        fast().takePhoto(destination),
        throwsA(isA<CameraUnavailableException>()),
      );
      expect(launcher.processes.single.kills, <bool>[false, true]);
    });
  });

  group('device probe', () {
    test('isAvailable probes once, refresh probes again', () {
      int probes = 0;
      final LinuxCameraCapture counting = LinuxCameraCapture(
        launcher: launcher,
        listDevices: () {
          probes++;
          return devices;
        },
        promptStop: (Future<void> ended) async => true,
      );
      expect(counting.isAvailable, isTrue);
      expect(counting.isAvailable, isTrue);
      expect(counting.isAvailable, isTrue);
      expect(probes, 1);
      counting.refreshDevices();
      expect(probes, 2);
    });

    test('use re-checks: a device that vanished fails cleanly', () async {
      final LinuxCameraCapture cached = LinuxCameraCapture(
        launcher: launcher,
        listDevices: () => devices,
        promptStop: (Future<void> ended) async => true,
      );
      expect(cached.isAvailable, isTrue);
      devices = <String>[];
      await expectLater(
        cached.takePhoto(destination),
        throwsA(isA<CameraUnavailableException>()),
      );
      expect(cached.isAvailable, isFalse);
      expect(launcher.started, isEmpty);
    });
  });

  test('dispose kills a running ffmpeg without waiting for it', () async {
    final Completer<bool> open = Completer<bool>();
    prompt = (Future<void> ended) => open.future;
    final File out = File(p.join(dir.path, 'live.mp4'));
    launcher.onStart = (_FakeProcess pr, List<String> args) =>
        File(args.last).writeAsBytesSync(<int>[1, 2, 3]);
    final Future<String?> take = camera.startVideo(out);
    await Future<void>.delayed(Duration.zero);

    camera.dispose();

    expect(launcher.processes.single.kills, <bool>[true]);
    // A SIGKILLed mp4 has no moov atom; recoverOrphans must never adopt it.
    expect(out.existsSync(), isFalse);
    open.complete(false);
    expect(await take, isNull);
  });

  testWidgets('ffmpeg already ended before the dialog built still closes it', (
    WidgetTester tester,
  ) async {
    final GlobalKey<NavigatorState> nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: Text('underneath')),
      ),
    );

    // Completed before the first pump: the builder has not run yet.
    final Future<bool> result = showVideoRecordingDialog(
      nav.currentState!,
      Future<void>.value(),
    );
    await tester.pumpAndSettle();

    expect(await result, isTrue);
    expect(find.text('Recording video'), findsNothing);
    expect(find.text('underneath'), findsOneWidget);
  });

  testWidgets('ffmpeg ending as Stop is tapped does not pop the page', (
    WidgetTester tester,
  ) async {
    final GlobalKey<NavigatorState> nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: Text('underneath')),
      ),
    );
    final Completer<void> ended = Completer<void>();
    final Future<bool> result = showVideoRecordingDialog(
      nav.currentState!,
      ended.future,
    );
    await tester.pump();
    expect(find.text('Recording video'), findsOneWidget);

    await tester.tap(find.text('Stop'));
    ended.complete();
    await tester.pumpAndSettle();

    expect(await result, isTrue);
    expect(find.text('underneath'), findsOneWidget);
  });

  test('stderr is trimmed to a readable tail', () {
    final String long = List<String>.filled(500, 'x').join();
    expect(
      ffmpegErrorSummary(utf8.encode('$long\nlast line\n')),
      endsWith('last line'),
    );
  });
}
