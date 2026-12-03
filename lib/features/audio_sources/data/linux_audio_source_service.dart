import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../domain/audio_source.dart';
import '../domain/audio_source_service.dart';

typedef AudioSourceCommandRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);
typedef AudioPreviewProcessStarter =
    Future<AudioPreviewProcess> Function(
      String executable,
      List<String> arguments,
    );

abstract interface class AudioPreviewProcess {
  Stream<List<int>> get stdout;

  Stream<List<int>> get stderr;

  Future<int> get exitCode;

  bool kill([ProcessSignal signal = ProcessSignal.sigterm]);
}

class LinuxAudioSourceService implements AudioSourceService {
  LinuxAudioSourceService({
    bool? isLinux,
    AudioSourceCommandRunner? commandRunner,
    AudioPreviewProcessStarter? previewProcessStarter,
    Duration commandTimeout = const Duration(seconds: 5),
    this.previewTimeout = const Duration(seconds: 30),
  }) : _isLinux = isLinux ?? Platform.isLinux,
       commandTimeout = commandTimeout,
       _commandRunner =
           commandRunner ??
           ((String executable, List<String> arguments) =>
               _runCommand(executable, arguments, commandTimeout)),
       _previewProcessStarter = previewProcessStarter ?? _startPreviewProcess;

  final bool _isLinux;
  final AudioSourceCommandRunner _commandRunner;
  final AudioPreviewProcessStarter _previewProcessStarter;
  final Duration commandTimeout;
  final Duration previewTimeout;

  @override
  bool get isSupported => _isLinux;

  @override
  String? get unavailableReason =>
      _isLinux ? null : 'Audio source selection is available on Linux only.';

  @override
  Future<AudioSourceSnapshot> load() async {
    _requireSupported();
    final List<ProcessResult> results = await Future.wait(
      <Future<ProcessResult>>[
        _commandRunner('pactl', <String>[
          '--format=json',
          'list',
          'sources',
        ]).timeout(commandTimeout),
        _commandRunner('pactl', <String>[
          'get-default-source',
        ]).timeout(commandTimeout),
      ],
    );
    final ProcessResult sourcesResult = results[0];
    final ProcessResult defaultResult = results[1];
    if (sourcesResult.exitCode != 0) {
      throw StateError(
        'Could not list audio sources. Check that PulseAudio is running.',
      );
    }
    if (defaultResult.exitCode != 0) {
      throw StateError('Could not determine the default microphone.');
    }

    final dynamic decoded = jsonDecode(sourcesResult.stdout as String);
    if (decoded is! List<dynamic>) {
      throw const FormatException('pactl returned an invalid source list.');
    }
    final List<AudioSource> microphones = <AudioSource>[];
    final List<AudioSource> outputs = <AudioSource>[];
    for (final dynamic item in decoded) {
      if (item is! Map<String, dynamic>) continue;
      final dynamic rawName = item['name'];
      if (rawName is! String || rawName.trim().isEmpty) continue;
      final String id = _unquote(rawName.trim());
      final dynamic monitorSource = item['monitor_source'];
      final dynamic monitorOfSink = item['monitor_of_sink'];
      final bool isMonitor =
          (monitorSource is String && monitorSource.isNotEmpty) ||
          (monitorOfSink != null && monitorOfSink != '') ||
          id.endsWith('.monitor');
      final dynamic rawLabel = item['description'];
      final String label = rawLabel is String && rawLabel.trim().isNotEmpty
          ? rawLabel.trim()
          : id;
      final AudioSource source = AudioSource(
        id: id,
        label: label,
        isMonitor: isMonitor,
      );
      (isMonitor ? outputs : microphones).add(source);
    }
    final String defaultId = _unquote((defaultResult.stdout as String).trim());
    final bool defaultIsMicrophone = microphones.any(
      (AudioSource source) => source.id == defaultId,
    );
    return AudioSourceSnapshot(
      microphones: List<AudioSource>.unmodifiable(microphones),
      outputs: List<AudioSource>.unmodifiable(outputs),
      defaultMicrophoneId: defaultIsMicrophone ? defaultId : null,
    );
  }

  @override
  Future<AudioLevelPreview> preview(AudioSource source) async {
    _requireSupported();
    final Future<AudioPreviewProcess> pendingProcess =
        _previewProcessStarter('parec', <String>[
          '--device',
          source.id,
          '--format=s16le',
          '--rate=16000',
          '--channels=1',
          '--raw',
        ]);
    late final AudioPreviewProcess process;
    try {
      process = await pendingProcess.timeout(commandTimeout);
    } on TimeoutException {
      // Keep acquisition tracked until the late child has actually exited.
      // Recording preflight must not mistake a timeout for released audio.
      AudioPreviewProcess? lateProcess;
      try {
        lateProcess = await pendingProcess;
      } catch (_) {
        throw StateError('Timed out while starting the audio signal check.');
      }
      await _stopLateProcess(lateProcess);
      throw StateError('Timed out while starting the audio signal check.');
    }
    return _ParecAudioLevelPreview(process, timeout: previewTimeout);
  }

  static Future<void> _stopLateProcess(AudioPreviewProcess process) async {
    final StreamSubscription<List<int>> output = process.stdout.listen((_) {});
    final StreamSubscription<List<int>> errors = process.stderr.listen((_) {});
    try {
      await _terminatePreviewProcess(process);
    } finally {
      await output.cancel();
      await errors.cancel();
    }
  }

  void _requireSupported() {
    if (!_isLinux) throw UnsupportedError(unavailableReason!);
  }

  static String _unquote(String value) {
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      return value.substring(1, value.length - 1);
    }
    return value;
  }

  static Future<ProcessResult> _runCommand(
    String executable,
    List<String> arguments,
    Duration timeout,
  ) async {
    final Process process = await Process.start(
      executable,
      arguments,
      runInShell: false,
    );
    final Future<String> stdout = utf8.decoder.bind(process.stdout).join();
    final StreamSubscription<List<int>> stderrSubscription = process.stderr
        .listen((List<int> _) {});
    late final int exitCode;
    try {
      exitCode = await process.exitCode.timeout(timeout);
    } on TimeoutException {
      process.kill(ProcessSignal.sigterm);
      try {
        await process.exitCode.timeout(const Duration(seconds: 1));
      } on TimeoutException {
        process.kill(ProcessSignal.sigkill);
      }
      await stderrSubscription.cancel();
      throw StateError('Timed out while reading Linux audio sources.');
    }
    await stderrSubscription.cancel();
    return ProcessResult(process.pid, exitCode, await stdout, '');
  }

  static Future<AudioPreviewProcess> _startPreviewProcess(
    String executable,
    List<String> arguments,
  ) async {
    final Process process = await Process.start(
      executable,
      arguments,
      runInShell: false,
    );
    return _SystemAudioPreviewProcess(process);
  }
}

class _SystemAudioPreviewProcess implements AudioPreviewProcess {
  _SystemAudioPreviewProcess(this._process);

  final Process _process;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) =>
      _process.kill(signal);
}

Future<void> _terminatePreviewProcess(AudioPreviewProcess process) async {
  process.kill(ProcessSignal.sigterm);
  try {
    await process.exitCode.timeout(const Duration(seconds: 2));
  } on TimeoutException {
    process.kill(ProcessSignal.sigkill);
    await process.exitCode.timeout(const Duration(seconds: 1));
  }
}

class _ParecAudioLevelPreview implements AudioLevelPreview {
  _ParecAudioLevelPreview(this._process, {required Duration timeout}) {
    _stdoutSubscription = _process.stdout.listen(
      _onPcm,
      onError: _onStreamError,
      onDone: _onStdoutDone,
      cancelOnError: false,
    );
    _stderrSubscription = _process.stderr.listen(_consumeStderr);
    _exitSubscription = _process.exitCode.asStream().listen(_onExit);
    _timer = Timer(timeout, () => unawaited(stop()));
  }

  final AudioPreviewProcess _process;
  final StreamController<double> _levels = StreamController<double>();
  late final StreamSubscription<List<int>> _stdoutSubscription;
  late final StreamSubscription<List<int>> _stderrSubscription;
  late final StreamSubscription<int> _exitSubscription;
  late final Timer _timer;
  int? _oddByte;
  int _stderrBytes = 0;
  bool _stopping = false;
  Future<void>? _stopFuture;

  @override
  Stream<double> get levels => _levels.stream;

  void _onPcm(List<int> chunk) {
    if (_stopping || chunk.isEmpty) return;
    final List<int> bytes = _oddByte == null
        ? chunk
        : <int>[_oddByte!, ...chunk];
    final int evenLength = bytes.length - (bytes.length % 2);
    _oddByte = evenLength == bytes.length ? null : bytes.last;
    if (evenLength == 0) return;
    double squares = 0;
    for (int index = 0; index < evenLength; index += 2) {
      int sample = bytes[index] | (bytes[index + 1] << 8);
      if (sample >= 0x8000) sample -= 0x10000;
      final double normalized = sample / 32768.0;
      squares += normalized * normalized;
    }
    final double rms = math.sqrt(squares / (evenLength ~/ 2));
    if (!_levels.isClosed) _levels.add(rms.clamp(0.0, 1.0));
  }

  void _consumeStderr(List<int> chunk) {
    if (_stderrBytes >= 8192) return;
    _stderrBytes += math.min(chunk.length, 8192 - _stderrBytes);
  }

  void _onStreamError(Object error, StackTrace stackTrace) {
    if (!_stopping && !_levels.isClosed) {
      _levels.addError(
        StateError('Audio signal check failed while reading the source.'),
        stackTrace,
      );
    }
  }

  void _onStdoutDone() {
    if (!_stopping && !_levels.isClosed) {
      _levels.addError(StateError('Audio signal check stopped unexpectedly.'));
    }
  }

  void _onExit(int exitCode) {
    if (!_stopping && !_levels.isClosed) {
      _levels.addError(StateError('Audio signal check stopped unexpectedly.'));
    }
  }

  @override
  Future<void> stop() => _stopFuture ??= _stop();

  Future<void> _stop() async {
    _stopping = true;
    _timer.cancel();
    try {
      await _terminatePreviewProcess(_process);
    } finally {
      await _stdoutSubscription.cancel();
      await _stderrSubscription.cancel();
      await _exitSubscription.cancel();
      if (!_levels.isClosed) unawaited(_levels.close());
    }
  }
}
