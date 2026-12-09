import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

import '../data/audio_source_repository.dart';
import '../domain/audio_source.dart';
import '../domain/audio_source_service.dart';

class AudioSourcesController extends ChangeNotifier {
  AudioSourcesController({
    required AudioSourceService service,
    required AudioSourceRepository repository,
    required bool Function() recordingLocked,
  }) : _service = service,
       _repository = repository,
       _recordingLocked = recordingLocked;

  final AudioSourceService _service;
  final AudioSourceRepository _repository;
  final bool Function() _recordingLocked;

  AudioSourceSnapshot? inventory;
  AudioSourceSelection selection = const AudioSourceSelection();
  bool loading = false;
  bool checking = false;
  String? error;
  double microphoneLevel = 0;
  double systemAudioLevel = 0;

  final List<AudioLevelPreview> _previews = <AudioLevelPreview>[];
  final List<StreamSubscription<double>> _levelSubscriptions =
      <StreamSubscription<double>>[];
  final Set<Future<AudioLevelPreview>> _pendingPreviewStarts =
      <Future<AudioLevelPreview>>{};
  Timer? _checkTimer;
  Future<void> _selectionQueue = Future<void>.value();
  Future<void>? _stopInFlight;
  int _checkGeneration = 0;
  bool _disposed = false;
  bool _selectionUnreadable = false;
  bool _handlingPreviewError = false;
  String? _selectionFailure;

  bool get supported => _service.isSupported;

  String? get unavailableReason => _service.unavailableReason;

  Future<void> initialize() async {
    loading = true;
    error = null;
    _notify();
    try {
      selection = await _repository.load();
      _selectionUnreadable = false;
    } catch (failure) {
      _selectionUnreadable = true;
      _setFailure(
        'Could not read the saved audio source selection. Retry before changing audio sources.',
      );
    } finally {
      loading = false;
      _notify();
    }
  }

  Future<void> refresh() async {
    _requireUnlocked('refresh audio sources');
    if (_selectionUnreadable) {
      try {
        selection = await _repository.load();
        _selectionUnreadable = false;
      } catch (_) {
        _fail(
          'Could not read the saved audio source selection. Repair the file and retry.',
        );
      }
    }
    if (!supported) {
      inventory = null;
      error = unavailableReason;
      _notify();
      return;
    }
    loading = true;
    error = null;
    _notify();
    try {
      inventory = await _service.load();
    } catch (failure) {
      _setFailure(
        'Could not refresh audio sources. Check the Linux audio service and retry.',
      );
      throw StateError(error!);
    } finally {
      loading = false;
      _notify();
    }
  }

  Future<void> selectMicrophone(String? id) => _enqueueSelection(
    action: 'change the microphone',
    build: () => AudioSourceSelection(
      microphoneId: id,
      systemAudioId: selection.systemAudioId,
    ),
  );

  Future<void> selectSystemAudio(String? id) => _enqueueSelection(
    action: 'change system audio',
    build: () => AudioSourceSelection(
      microphoneId: selection.microphoneId,
      systemAudioId: id,
    ),
  );

  Future<void> _enqueueSelection({
    required String action,
    required AudioSourceSelection Function() build,
  }) {
    _requireUnlocked(action);
    _requireReadableSelection();
    final Future<void> predecessor = _selectionQueue;
    final Future<void> operation = () async {
      await predecessor;
      await stopCheck();
      error = null;
      _selectionFailure = null;
      _notify();
      final AudioSourceSelection next = build();
      try {
        await _repository.save(next);
        selection = next;
        _notify();
      } catch (failure) {
        _selectionFailure =
            'Could not save the audio source selection. Try again.';
        _setFailure(_selectionFailure!);
        throw StateError(error!);
      }
    }();
    _selectionQueue = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> _awaitSelectionSave() async {
    await _selectionQueue;
    if (_selectionFailure != null) _fail(_selectionFailure!);
  }

  Future<void> startCheck() async {
    _requireUnlocked('check audio signals');
    _requireReadableSelection();
    await _awaitSelectionSave();
    _requireUnlocked('check audio signals');
    _requireReadableSelection();
    if (!supported) {
      _fail(unavailableReason ?? 'Audio signal checks are unavailable.');
    }
    await stopCheck();
    _requireUnlocked('check audio signals');
    final int generation = ++_checkGeneration;
    checking = true;
    microphoneLevel = 0;
    systemAudioLevel = 0;
    error = null;
    _notify();

    try {
      final AudioSourceSnapshot fresh = await _service.load();
      if (generation != _checkGeneration || !checking) return;
      _requireUnlocked('check audio signals');
      inventory = fresh;

      final AudioSource? microphone = selection.microphoneId == null
          ? _findById(fresh.microphones, fresh.defaultMicrophoneId)
          : _findById(fresh.microphones, selection.microphoneId);
      if (selection.microphoneId != null && microphone == null) {
        _fail(
          'The selected microphone is no longer available. Refresh and choose another microphone.',
        );
      }
      final AudioSource? output = selection.systemAudioId == null
          ? null
          : _findById(fresh.outputs, selection.systemAudioId);
      if (selection.systemAudioId != null && output == null) {
        _fail(
          'The selected system audio source is no longer available. Refresh and choose another output.',
        );
      }
      if (microphone == null && output == null) {
        _fail('No selected audio source is available to check.');
      }

      if (microphone != null) {
        await _startPreview(
          microphone,
          generation,
          (double level) => microphoneLevel = level,
        );
      }
      if (output != null) {
        await _startPreview(
          output,
          generation,
          (double level) => systemAudioLevel = level,
        );
      }
      if (generation != _checkGeneration || !checking) return;
      _requireUnlocked('check audio signals');
      _checkTimer = Timer(
        const Duration(seconds: 29),
        () => unawaited(stopCheck()),
      );
      _notify();
    } catch (failure) {
      if (generation == _checkGeneration && checking) {
        final String message = failure is StateError
            ? failure.message.toString()
            : 'Could not start the audio signal check. Verify the selected sources and retry.';
        await stopCheck();
        _setFailure(message);
        throw StateError(message);
      }
    }
  }

  Future<void> _startPreview(
    AudioSource source,
    int generation,
    void Function(double level) updateLevel,
  ) async {
    if (generation != _checkGeneration || !checking || _disposed) return;
    _requireUnlocked('check audio signals');
    final Future<AudioLevelPreview> pending = _service.preview(source);
    _pendingPreviewStarts.add(pending);
    late final AudioLevelPreview preview;
    try {
      preview = await pending;
    } finally {
      _pendingPreviewStarts.remove(pending);
    }
    if (generation != _checkGeneration ||
        !checking ||
        _disposed ||
        _recordingLocked()) {
      await preview.stop();
      return;
    }
    _previews.add(preview);
    late final StreamSubscription<double> subscription;
    subscription = preview.levels.listen(
      (double level) {
        if (generation != _checkGeneration || !checking || _disposed) return;
        updateLevel(level.clamp(0.0, 1.0));
        _notify();
      },
      onError: (Object failure, StackTrace stackTrace) {
        if (generation == _checkGeneration && checking && !_disposed) {
          unawaited(_handlePreviewError());
        }
      },
      onDone: () {
        if (generation == _checkGeneration && checking && !_disposed) {
          unawaited(_handlePreviewError());
        }
      },
    );
    _levelSubscriptions.add(subscription);
  }

  Future<void> _handlePreviewError() async {
    if (_handlingPreviewError) return;
    _handlingPreviewError = true;
    await stopCheck();
    _setFailure(
      'The audio signal check stopped unexpectedly. Verify the selected source and retry.',
    );
    _handlingPreviewError = false;
  }

  Future<void> stopCheck() {
    final Future<void>? active = _stopInFlight;
    if (active != null) return active;
    late final Future<void> stopping;
    stopping = _stopCheckResources().whenComplete(() {
      if (identical(_stopInFlight, stopping)) _stopInFlight = null;
    });
    _stopInFlight = stopping;
    return stopping;
  }

  Future<void> _stopCheckResources() async {
    _checkGeneration += 1;
    _checkTimer?.cancel();
    _checkTimer = null;
    checking = false;
    microphoneLevel = 0;
    systemAudioLevel = 0;
    final List<StreamSubscription<double>> subscriptions =
        List<StreamSubscription<double>>.of(_levelSubscriptions);
    final List<AudioLevelPreview> previews = List<AudioLevelPreview>.of(
      _previews,
    );
    final List<Future<AudioLevelPreview>> pendingStarts =
        List<Future<AudioLevelPreview>>.of(_pendingPreviewStarts);
    _levelSubscriptions.clear();
    await Future.wait(<Future<void>>[
      for (final StreamSubscription<double> subscription in subscriptions)
        subscription.cancel(),
      for (final AudioLevelPreview preview in previews) preview.stop(),
    ]);
    if (pendingStarts.isNotEmpty) {
      await Future.wait<void>(
        pendingStarts.map(
          (Future<AudioLevelPreview> pending) => pending.then<void>(
            (AudioLevelPreview preview) => preview.stop(),
            // A failed start opened no preview; its start path reports it.
            onError: (Object _, StackTrace _) {},
          ),
        ),
      ).timeout(const Duration(seconds: 10));
    }
    _previews.clear();
    _notify();
  }

  Future<InputDevice?> prepareForRecording() async {
    // Where there is nothing to select, the selection file must not be able to
    // refuse a capture: the platform default is the only input there is.
    if (!supported) return null;
    await _awaitSelectionSave();
    await stopCheck();
    _requireReadableSelection();
    if (selection.microphoneId == null) return null;

    AudioSourceSnapshot fresh;
    try {
      fresh = await _service.load();
      inventory = fresh;
    } catch (failure) {
      _fail(
        'Could not verify the selected microphone. Check the Linux audio service and retry.',
      );
    }
    final AudioSource? selected = _findById(
      fresh.microphones,
      selection.microphoneId,
    );
    if (selected == null) {
      _fail(
        'The selected microphone is no longer available. Refresh and choose another microphone.',
      );
    }
    error = null;
    _notify();
    return InputDevice(id: selected.id, label: selected.label);
  }

  AudioSource? _findById(List<AudioSource> sources, String? id) {
    if (id == null) return null;
    for (final AudioSource source in sources) {
      if (source.id == id) return source;
    }
    return null;
  }

  void _requireUnlocked(String action) {
    if (_recordingLocked()) {
      _fail('Stop the current recording before trying to $action.');
    }
  }

  void _requireReadableSelection() {
    if (_selectionUnreadable) {
      _fail(
        'The saved audio source selection is unreadable. Retry loading it before recording.',
      );
    }
  }

  Never _fail(String message) {
    _setFailure(message);
    throw StateError(message);
  }

  void _setFailure(String message) {
    error = message;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _checkGeneration += 1;
    _checkTimer?.cancel();
    for (final StreamSubscription<double> subscription in _levelSubscriptions) {
      unawaited(subscription.cancel());
    }
    for (final AudioLevelPreview preview in _previews) {
      unawaited(preview.stop());
    }
    _levelSubscriptions.clear();
    _previews.clear();
    super.dispose();
  }
}
