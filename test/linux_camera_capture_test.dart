import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:augustyniak_capture/features/recordings/data/linux_camera_capture.dart';
import 'package:augustyniak_capture/features/recordings/domain/camera_capture.dart';

class _FakeProcess implements CameraProcess {
  _FakeProcess(this._onStart);

  final void Function(_FakeProcess) _onStart;
  final Completer<int> _exit = Completer<int>();
  final List<String> stdin = <String>[];
  bool killed = false;

  /// What ffmpeg does on `q`: finish and exit 0. False simulates a hang.
  bool exitsOnQuit = true;
  int exitCodeOnQuit = 0;

  @override
  String stderrTail = '';

  @override
  Future<int> get exitCode => _exit.future;

  void finish(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
  }

  @override
  void requestStop() {
    stdin.add('q');
    if (exitsOnQuit) finish(exitCodeOnQuit);
  }

  @override
  void kill() {
    killed = true;
    finish(255);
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
    final _FakeProcess process = _FakeProcess(
      (_FakeProcess pr) => onStart?.call(pr, arguments),
    );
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
      expect(camera.isAvailable, isFalse);
      devices = <String>['/dev/video0'];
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
    test('grabs one frame from the first device into the destination', () async {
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
      expect(args.last, destination.path);
    });

    test('non-zero exit throws and leaves no file', () async {
      launcher.onStart = (_FakeProcess pr, List<String> args) {
        File(args.last).writeAsBytesSync(<int>[9]);
        pr.stderrTail = 'Device or resource busy';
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
      expect(launcher.processes.single.stdin, <String>['q']);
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
        pr.stderrTail = 'No such device';
        scheduleMicrotask(() => pr.finish(1));
      };
      final Completer<void> never = Completer<void>();
      prompt = (Future<void> ended) async {
        await ended;
        return never.future.timeout(
          const Duration(milliseconds: 10),
          onTimeout: () => true,
        );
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

  test('stderr is trimmed to a readable tail', () {
    final String long = List<String>.filled(500, 'x').join();
    expect(
      ffmpegErrorSummary(utf8.encode('$long\nlast line\n')),
      endsWith('last line'),
    );
  });
}
