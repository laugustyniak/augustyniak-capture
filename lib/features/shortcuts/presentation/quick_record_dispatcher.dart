import '../../logs/domain/log_event.dart';
import '../../recordings/presentation/recordings_controller.dart';
import '../domain/quick_record.dart';

/// Turns an Android quick-record trigger into the entry point the FAB calls.
///
/// Holds no capture logic, like `ShortcutsCoordinator`. Commands stay with the
/// native side until [markReady], so a cold start never records before the
/// repository has loaded.
class QuickRecordDispatcher {
  QuickRecordDispatcher({
    required QuickRecordSource source,
    required RecordingsController recordings,
    required Future<void> Function() start,
    LogSink logSink = const NoopLogSink(),
  }) : _source = source,
       _recordings = recordings,
       _startCapture = start,
       _logSink = logSink;

  final QuickRecordSource _source;
  final RecordingsController _recordings;

  /// The FAB's own handler.
  final Future<void> Function() _startCapture;
  final LogSink _logSink;

  bool _ready = false;
  bool _disposed = false;
  String? _quickCaptureId;

  /// Chains commands, so a stop sent during a start waits for it.
  Future<void> _queue = Future<void>.value();

  void start() => _source.listen(() => _pull());

  /// Runs the command a cold start arrived with, and every later one.
  Future<void> markReady() {
    _ready = true;
    return _pull();
  }

  /// True once for the capture a trigger started or stopped, so the shell can
  /// show its stages however the take was ended.
  bool claimQuickCapture(String id) {
    if (id != _quickCaptureId) return false;
    _quickCaptureId = null;
    return true;
  }

  void dispose() => _disposed = true;

  Future<void> _pull() {
    if (!_ready) return Future<void>.value();
    return _queue = _queue.then((_) => _run());
  }

  Future<void> _run() async {
    if (_disposed) return;
    try {
      final QuickRecordCommand? command = await _source.take();
      if (command == null || _disposed) return;
      final bool recording = _recordings.isRecording;
      if (recording && command != QuickRecordCommand.record) {
        _quickCaptureId = _recordings.activeCaptureId;
        await _recordings.stopRecording();
      } else if (!recording && command != QuickRecordCommand.stop) {
        await _startCapture();
        _quickCaptureId = _recordings.activeCaptureId;
      }
    } catch (error) {
      _logSink.log('Quick record failed: $error', level: LogLevel.error);
    }
  }
}
