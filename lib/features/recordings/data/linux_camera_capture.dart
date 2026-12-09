import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../../core/process/resolved_executable.dart';
import '../domain/camera_capture.dart';

/// A running `ffmpeg`, as far as the camera needs to drive it.
abstract interface class CameraProcess {
  /// Completes with the exit code once the process has ended.
  Future<int> get exitCode;

  /// The last of what the process wrote to stderr.
  String get stderrTail;

  /// Asks ffmpeg to finish the file and exit (`q` on its stdin).
  void requestStop();

  /// Ends the process now.
  void kill();
}

/// Test seam around process creation. Throws [ProcessException] when the
/// binary is absent.
abstract interface class CameraProcessLauncher {
  Future<CameraProcess> start(String executable, List<String> arguments);
}

class SystemCameraProcessLauncher implements CameraProcessLauncher {
  const SystemCameraProcessLauncher();

  @override
  Future<CameraProcess> start(String executable, List<String> arguments) async {
    final Process process = await Process.start(
      await resolveExecutable(executable),
      arguments,
    );
    return _SystemCameraProcess(process);
  }
}

class _SystemCameraProcess implements CameraProcess {
  _SystemCameraProcess(this._process) {
    // Both pipes must be drained or ffmpeg blocks on a full buffer.
    _process.stdout.drain<void>();
    _process.stderr.listen((List<int> chunk) {
      _stderr.addAll(chunk);
      if (_stderr.length > _keepBytes * 2) {
        _stderr.removeRange(0, _stderr.length - _keepBytes);
      }
    });
  }

  static const int _keepBytes = 4096;

  final Process _process;
  final List<int> _stderr = <int>[];

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  String get stderrTail => ffmpegErrorSummary(_stderr);

  @override
  void requestStop() {
    try {
      _process.stdin.write('q');
      _process.stdin.flush().catchError((Object _) {});
    } catch (_) {
      // stdin already closed: the process is ending anyway.
    }
  }

  @override
  void kill() => _process.kill();
}

/// The last non-empty line of ffmpeg's stderr, which is where it puts the
/// reason it failed.
String ffmpegErrorSummary(List<int> stderrBytes) {
  final List<String> lines = const LineSplitter().convert(
    utf8.decode(stderrBytes, allowMalformed: true),
  );
  for (final String line in lines.reversed) {
    final String trimmed = line.trim();
    if (trimmed.isNotEmpty) return trimmed;
  }
  return '';
}

/// `/dev/video*` capture nodes, sorted. A camera usually exposes a second node
/// for metadata; sysfs `index` 0 is the one that streams frames.
List<String> systemVideoDevices() {
  try {
    final List<String> nodes = Directory('/dev')
        .listSync()
        .map((FileSystemEntity e) => e.path)
        .where((String path) => RegExp(r'^/dev/video\d+$').hasMatch(path))
        .toList();
    nodes.sort((String a, String b) => _node(a).compareTo(_node(b)));
    return <String>[
      for (final String node in nodes)
        if (_isCaptureNode(node)) node,
    ];
  } catch (_) {
    return const <String>[];
  }
}

int _node(String path) => int.parse(path.substring('/dev/video'.length));

bool _isCaptureNode(String path) {
  final File index = File(
    '/sys/class/video4linux/${path.substring('/dev/'.length)}/index',
  );
  try {
    return !index.existsSync() || index.readAsStringSync().trim() == '0';
  } catch (_) {
    return true;
  }
}

/// [CameraCapture] on desktop Linux over an `ffmpeg` subprocess reading a v4l2
/// device, so no plugin and no new dependency.
///
/// Like every camera it only *writes* the destination. A failed or cancelled
/// take deletes what ffmpeg left, and what is returned is judged by the
/// controller (present and non-empty) before any row exists. No device
/// reports `isAvailable` false; a missing `ffmpeg` fails at use, never at
/// wiring.
class LinuxCameraCapture implements CameraCapture {
  LinuxCameraCapture({
    required this.promptStop,
    this.launcher = const SystemCameraProcessLauncher(),
    List<String> Function()? listDevices,
    this.executable = 'ffmpeg',
    this.photoTimeout = const Duration(seconds: 15),
    this.stopGrace = const Duration(seconds: 5),
  }) : _listDevices = listDevices ?? systemVideoDevices;

  /// Shown while a video records. Completes `true` to keep the take, `false` to
  /// discard it. [ended] completes if ffmpeg exits on its own, so the prompt
  /// can close itself.
  final Future<bool> Function(Future<void> ended) promptStop;

  final CameraProcessLauncher launcher;
  final List<String> Function() _listDevices;
  final String executable;
  final Duration photoTimeout;
  final Duration stopGrace;

  static const CameraUnavailableException _noDevice =
      CameraUnavailableException('No camera found (no /dev/video* device).');

  @override
  bool get isAvailable => _listDevices().isNotEmpty;

  String _device() {
    final List<String> devices = _listDevices();
    if (devices.isEmpty) throw _noDevice;
    return devices.first;
  }

  Future<CameraProcess> _start(List<String> args) async {
    try {
      return await launcher.start(executable, args);
    } on ProcessException {
      throw const CameraUnavailableException(
        'ffmpeg is not installed, so the camera cannot be used.',
      );
    }
  }

  @override
  Future<String?> takePhoto(File destination) async {
    final String device = _device();
    final CameraProcess process = await _start(<String>[
      '-y',
      '-f',
      'v4l2',
      '-i',
      device,
      '-frames:v',
      '1',
      '-q:v',
      '2',
      destination.path,
    ]);
    int? code;
    try {
      code = await process.exitCode.timeout(photoTimeout);
    } on TimeoutException {
      process.kill();
    }
    if (code != 0 || !await _hasContent(destination)) {
      await _delete(destination);
      throw CameraUnavailableException(
        _failure('Photo capture failed', process),
      );
    }
    return destination.path;
  }

  @override
  Future<String?> startVideo(File destination) async {
    final String device = _device();
    final CameraProcess process = await _start(<String>[
      '-y',
      '-f',
      'v4l2',
      '-i',
      device,
      '-f',
      'pulse',
      '-i',
      'default',
      '-c:v',
      'libx264',
      '-preset',
      'ultrafast',
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'aac',
      destination.path,
    ]);

    final Future<void> ended = process.exitCode.then<void>((_) {});
    final bool keep = await promptStop(ended);
    final bool diedOnItsOwn = await _isDone(process);

    if (!keep && !diedOnItsOwn) {
      process.kill();
      await process.exitCode;
      await _delete(destination);
      return null;
    }
    if (!diedOnItsOwn) process.requestStop();

    int? code;
    try {
      code = await process.exitCode.timeout(stopGrace);
    } on TimeoutException {
      process.kill();
    }
    if (!keep && code == 0) {
      await _delete(destination);
      return null;
    }
    if (code != 0 || !await _hasContent(destination)) {
      await _delete(destination);
      throw CameraUnavailableException(
        _failure('Video recording failed', process),
      );
    }
    return destination.path;
  }

  static Future<bool> _isDone(CameraProcess process) async {
    bool done = false;
    // Already-completed futures run their callback before a zero-length timer.
    unawaited(process.exitCode.then((_) => done = true));
    await Future<void>.delayed(Duration.zero);
    return done;
  }

  static String _failure(String what, CameraProcess process) {
    final String reason = process.stderrTail;
    return reason.isEmpty ? '$what.' : '$what: $reason';
  }

  static Future<bool> _hasContent(File file) async =>
      await file.exists() && await file.length() > 0;

  static Future<void> _delete(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Best-effort: the controller deletes a failed take as well.
    }
  }
}

/// The recording prompt for [LinuxCameraCapture]: a modal on the app's
/// navigator with Stop and Discard, dismissed by itself if ffmpeg ends first.
Future<bool> showVideoRecordingDialog(
  NavigatorState navigator,
  Future<void> ended,
) async {
  bool open = true;
  unawaited(
    ended.then((_) {
      if (open && navigator.mounted) navigator.pop<bool>(true);
    }),
  );
  final bool? keep = await showDialog<bool>(
    context: navigator.context,
    barrierDismissible: false,
    builder: (BuildContext context) => AlertDialog(
      title: const Text('Recording video'),
      content: const Text('The camera and microphone are recording.'),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Discard'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Stop'),
        ),
      ],
    ),
  );
  open = false;
  return keep ?? false;
}
