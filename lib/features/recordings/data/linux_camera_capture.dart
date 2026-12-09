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

  /// The last line ffmpeg wrote to stderr, read once the stream has closed (or
  /// a short timeout has passed) so a late write is not missed.
  Future<String> readStderrTail();

  /// Writes to ffmpeg's stdin; `q` makes it finish the file and exit.
  void writeStdin(String text);

  /// Ends the process: SIGTERM, or SIGKILL when [force].
  void kill({bool force = false});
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
    _stderrDone = _process.stderr
        .listen((List<int> chunk) {
          _stderr.addAll(chunk);
          if (_stderr.length > _keepBytes * 2) {
            _stderr.removeRange(0, _stderr.length - _keepBytes);
          }
        })
        .asFuture<void>()
        .catchError((Object _) {});
  }

  static const int _keepBytes = 4096;

  final Process _process;
  final List<int> _stderr = <int>[];
  late final Future<void> _stderrDone;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  Future<String> readStderrTail() async {
    await _stderrDone.timeout(const Duration(seconds: 1), onTimeout: () {});
    return ffmpegErrorSummary(_stderr);
  }

  @override
  void writeStdin(String text) {
    try {
      _process.stdin.write(text);
      _process.stdin.flush().catchError((Object _) {});
    } catch (_) {
      // stdin already closed: the process is ending anyway.
    }
  }

  @override
  void kill({bool force = false}) =>
      _process.kill(force ? ProcessSignal.sigkill : ProcessSignal.sigterm);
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
    this.photoTimeout = const Duration(seconds: 20),
    this.stopGrace = const Duration(seconds: 5),
  }) : _listDevices = listDevices ?? systemVideoDevices;

  final Set<CameraProcess> _running = <CameraProcess>{};
  final Set<File> _inFlight = <File>{};
  List<String>? _devices;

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

  /// Probed once and then cached: the UI asks on every rebuild, and the probe
  /// reads `/dev` and sysfs synchronously. [refreshDevices] (app resume) and
  /// every capture attempt re-probe.
  @override
  bool get isAvailable => (_devices ??= _listDevices()).isNotEmpty;

  void refreshDevices() => _devices = _listDevices();

  String _device() {
    refreshDevices();
    if (_devices!.isEmpty) throw _noDevice;
    return _devices!.first;
  }

  /// Kills a running ffmpeg so quitting the app leaves no orphan holding the
  /// camera. Best-effort and synchronous; the take's own future then settles.
  void dispose() {
    for (final CameraProcess process in _running.toList()) {
      process.kill(force: true);
    }
    // A SIGKILLed mp4 has no moov atom; left behind, recoverOrphans would
    // adopt it as a capture on the next launch.
    for (final File file in _inFlight.toList()) {
      try {
        if (file.existsSync()) file.deleteSync();
      } catch (_) {
        // Best-effort, like every other cleanup here.
      }
    }
  }

  /// SIGTERM, then SIGKILL, each bounded by [stopGrace]. Gives up rather than
  /// wait forever on a process stuck in an uninterruptible device open, so the
  /// controller's busy flags are always released.
  Future<void> _terminate(CameraProcess process) async {
    process.kill();
    try {
      await process.exitCode.timeout(stopGrace);
      return;
    } on TimeoutException {
      // fall through
    }
    process.kill(force: true);
    try {
      await process.exitCode.timeout(stopGrace);
    } on TimeoutException {
      // Give up: the take is discarded either way.
    }
  }

  Future<CameraProcess> _start(List<String> args) async {
    try {
      final CameraProcess process = await launcher.start(executable, args);
      _running.add(process);
      unawaited(process.exitCode.then((_) => _running.remove(process)));
      return process;
    } on ProcessException {
      throw const CameraUnavailableException(
        'ffmpeg is not installed, so the camera cannot be used.',
      );
    }
  }

  @override
  Future<String?> takePhoto(File destination) =>
      _tracked(destination, () => _takePhoto(destination));

  @override
  Future<String?> startVideo(File destination) =>
      _tracked(destination, () => _startVideo(destination));

  Future<String?> _tracked(
    File destination,
    Future<String?> Function() take,
  ) async {
    _inFlight.add(destination);
    try {
      return await take();
    } finally {
      _inFlight.remove(destination);
    }
  }

  Future<String?> _takePhoto(File destination) async {
    final String device = _device();
    final CameraProcess process = await _start(<String>[
      '-y',
      '-f',
      'v4l2',
      '-i',
      device,
      // Skip warm-up frames: auto-exposure has not settled on the first ones.
      // The comma is escaped for ffmpeg's filter parser; there is no shell.
      '-vf',
      r'select=gte(n\,8)',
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
      await _terminate(process);
    }
    if (code != 0 || !await _hasContent(destination)) {
      await _delete(destination);
      throw CameraUnavailableException(
        await _failure('Photo capture failed', process),
      );
    }
    return destination.path;
  }

  Future<String?> _startVideo(File destination) async {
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

    if (!keep) {
      if (!diedOnItsOwn) await _terminate(process);
      await _delete(destination);
      return null;
    }
    if (!diedOnItsOwn) process.writeStdin('q');

    int? code;
    try {
      code = await process.exitCode.timeout(stopGrace);
    } on TimeoutException {
      await _terminate(process);
    }
    if (code != 0 || !await _hasContent(destination)) {
      await _delete(destination);
      throw CameraUnavailableException(
        await _failure('Video recording failed', process),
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

  static Future<String> _failure(String what, CameraProcess process) async {
    final String reason = await process.readStderrTail();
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
  // Set by the buttons and by the dialog closing: whichever comes second must
  // not pop again, or it would pop the page underneath.
  bool settled = false;
  // ffmpeg can exit in milliseconds (no device, no pulse), before the dialog
  // has built; the builder then closes it itself so the error surfaces.
  bool endedAlready = false;
  BuildContext? dialogContext;
  unawaited(
    ended.then((_) {
      endedAlready = true;
      final BuildContext? context = dialogContext;
      if (settled || context == null || !context.mounted) return;
      settled = true;
      Navigator.of(context).pop(true);
    }),
  );
  void finish(BuildContext context, bool keep) {
    if (settled) return;
    settled = true;
    Navigator.of(context).pop(keep);
  }

  final bool? keep = await showDialog<bool>(
    context: navigator.context,
    barrierDismissible: false,
    builder: (BuildContext context) {
      dialogContext = context;
      if (endedAlready) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) finish(context, true);
        });
      }
      return AlertDialog(
        title: const Text('Recording video'),
        content: const Text('The camera and microphone are recording.'),
        actions: <Widget>[
          TextButton(
            onPressed: () => finish(context, false),
            child: const Text('Discard'),
          ),
          FilledButton(
            onPressed: () => finish(context, true),
            child: const Text('Stop'),
          ),
        ],
      );
    },
  );
  settled = true;
  return keep ?? false;
}
