import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';
import 'package:augustyniak_capture/features/processing/data/video_audio_extractor.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/domain/camera_capture.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/camera_capture_page.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:augustyniak_capture/features/processing/data/ocr_service.dart';

class _FakeRepository extends RecordingsRepository {
  _FakeRepository(this.directory);

  final Directory directory;
  int saveCount = 0;

  /// The status of every row at each `saveAll`: what was on disk before
  /// processing ever ran.
  final List<List<RecordingStatus>> statusesAtSave = <List<RecordingStatus>>[];

  @override
  Future<Directory> recordingsDirectory() async => directory;

  @override
  Future<File> createSourceFile(String id, String extension) async =>
      File(p.join(directory.path, '$id.$extension'));

  @override
  Future<List<Recording>> loadAll() async => <Recording>[];

  @override
  Future<void> saveAll(List<Recording> recordings) async {
    saveCount++;
    statusesAtSave.add(<RecordingStatus>[
      for (final Recording r in recordings) r.status,
    ]);
  }
}

class _FakeCamera implements CameraCapture {
  /// `null` writes nothing (the user backed out), `[]` writes an empty file.
  List<int>? bytes = const <int>[1, 2, 3, 4];
  Object? failure;

  /// Writes a partial file and then throws: a take that died mid-write.
  bool partialThenThrow = false;

  /// Holds a take open until released, like a camera page still on screen.
  Completer<void>? gate;
  String? photoPath;
  String? videoPath;

  @override
  bool get isAvailable => true;

  @override
  Future<String?> takePhoto(File destination) async {
    photoPath = destination.path;
    return _write(destination);
  }

  @override
  Future<String?> startVideo(File destination) async {
    videoPath = destination.path;
    return _write(destination);
  }

  Future<String?> _write(File destination) async {
    await Future<void>.delayed(Duration.zero);
    if (gate != null) await gate!.future;
    if (partialThenThrow) {
      await destination.writeAsBytes(<int>[7, 7, 7]);
      throw failure ?? const FileSystemException('disk full');
    }
    if (failure != null) throw failure!;
    final List<int>? data = bytes;
    if (data == null) return null;
    await destination.writeAsBytes(data);
    return destination.path;
  }
}

class _FakePlayer implements AudioPlayer {
  @override
  Stream<void> get onPlayerComplete => const Stream<void>.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

class _Recorder implements AudioRecorder {
  /// Holds `hasPermission` open: the recorder is "starting".
  Completer<void>? permissionGate;

  @override
  Future<bool> hasPermission({bool request = true}) async {
    if (permissionGate != null) await permissionGate!.future;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

class _Ocr implements OcrService {
  @override
  Future<String> extractText(File image) async => 'text on the photo';
}

class _Transcription implements TranscriptionService {
  final List<String> transcribed = <String>[];

  @override
  Future<String> transcribe(File audioFile) async {
    transcribed.add(audioFile.path);
    return 'spoken words';
  }
}

/// Hands back a stand-in audio track so no ffmpeg or codec is involved.
class _Extractor implements VideoAudioExtractor {
  _Extractor(this.audio);
  final File audio;
  final List<String> videos = <String>[];

  @override
  Future<File> extractAudio(File video) async {
    videos.add(video.path);
    return audio;
  }
}

void main() {
  late Directory appDir;
  late _FakeRepository repository;
  late _FakeCamera camera;
  late _Transcription transcription;
  late _Extractor extractor;
  late RecordingsController controller;
  late _Recorder recorder;

  setUp(() async {
    appDir = Directory.systemTemp.createTempSync('augustyniak_capture_cam_');
    // Its own directory: the video processor deletes the track's parent.
    final File audio = File(
      p.join(Directory.systemTemp.createTempSync('cam_track_').path, 'a.m4a'),
    )..writeAsBytesSync(<int>[9, 9]);
    repository = _FakeRepository(appDir);
    camera = _FakeCamera();
    transcription = _Transcription();
    extractor = _Extractor(audio);
    recorder = _Recorder();
    controller = RecordingsController(
      repository: repository,
      transcriptionService: transcription,
      ocrService: _Ocr(),
      videoAudioExtractor: extractor,
      cameraCapture: camera,
      recorder: recorder,
      player: _FakePlayer(),
    );
    await controller.initialize();
  });

  tearDown(() {
    controller.dispose();
    appDir.deleteSync(recursive: true);
  });

  test('the default controller has no camera', () async {
    final RecordingsController bare = RecordingsController(
      repository: repository,
      transcriptionService: const DisabledTranscriptionService(),
      recorder: _Recorder(),
      player: _FakePlayer(),
    );
    addTearDown(bare.dispose);
    await bare.initialize();

    expect(bare.canCaptureCamera, isFalse);
    expect(await bare.capturePhoto(), isNull);
    expect(bare.recordings, isEmpty);
    expect(bare.error, isNotNull);
  });

  test(
    'a take that settles after the controller is disposed is quiet',
    () async {
      final RecordingsController doomed = RecordingsController(
        repository: repository,
        transcriptionService: transcription,
        ocrService: _Ocr(),
        videoAudioExtractor: extractor,
        cameraCapture: camera,
        recorder: _Recorder(),
        player: _FakePlayer(),
      );
      await doomed.initialize();
      camera.gate = Completer<void>();
      camera.failure = const CameraUnavailableException('killed');

      final Future<String?> take = doomed.captureVideo();
      await Future<void>.delayed(Duration.zero);
      doomed.dispose();
      camera.gate!.complete();

      // A notifyListeners on the disposed controller would throw here.
      expect(await take, isNull);
    },
  );

  test('a photo is persisted as saved image before OCR runs', () async {
    final String? id = await controller.capturePhoto();

    expect(id, isNotNull);
    final Recording item = controller.recordings.single;
    expect(item.type, CaptureType.image);
    expect(item.filePath, p.join(appDir.path, '$id.jpg'));
    expect(camera.photoPath, item.filePath);
    expect(item.sizeBytes, 4);
    expect(repository.statusesAtSave.first, <RecordingStatus>[
      RecordingStatus.saved,
    ]);

    await controller.waitForProcessing();
    final Recording done = controller.recordings.single;
    expect(done.status, RecordingStatus.completed);
    expect(done.transcript, contains('text on the photo'));
  });

  test(
    'a video is persisted as saved video before it is transcribed',
    () async {
      final String? id = await controller.captureVideo();

      expect(id, isNotNull);
      final Recording item = controller.recordings.single;
      expect(item.type, CaptureType.video);
      expect(item.filePath, p.join(appDir.path, '$id.mp4'));
      expect(camera.videoPath, item.filePath);
      expect(repository.statusesAtSave.first, <RecordingStatus>[
        RecordingStatus.saved,
      ]);

      await controller.waitForProcessing();
      expect(controller.recordings.single.status, RecordingStatus.completed);
    },
  );

  test('a video goes through the video processor, not OCR', () async {
    await controller.captureVideo(fromVoice: true);
    await controller.waitForProcessing();

    // Only the video processor asks the extractor for an audio track.
    expect(extractor.videos, <String>[controller.recordings.single.filePath]);
    expect(controller.recordings.single.transcript, contains('spoken words'));
  });

  for (final (String name, Future<String?> Function(RecordingsController) run)
      in <(String, Future<String?> Function(RecordingsController))>[
        ('photo', (RecordingsController c) => c.capturePhoto()),
        ('video', (RecordingsController c) => c.captureVideo()),
      ]) {
    test('a cancelled $name persists nothing', () async {
      camera.bytes = null;

      expect(await run(controller), isNull);

      expect(controller.recordings, isEmpty);
      expect(repository.saveCount, 0);
      expect(controller.error, isNull);
      expect(
        appDir.listSync().whereType<File>().map((f) => p.extension(f.path)),
        isNot(anyOf(contains('.jpg'), contains('.mp4'))),
      );
    });

    test('an empty $name file persists nothing and is deleted', () async {
      camera.bytes = <int>[];

      expect(await run(controller), isNull);

      expect(controller.recordings, isEmpty);
      expect(repository.saveCount, 0);
      expect(controller.error, isNull);
      expect(appDir.listSync(), isEmpty);
    });

    test(
      'a denied permission on $name persists nothing and reports it',
      () async {
        camera.failure = const CameraPermissionDeniedException();

        expect(await run(controller), isNull);

        expect(controller.recordings, isEmpty);
        expect(repository.saveCount, 0);
        expect(controller.error, 'Camera permission denied.');
        expect(controller.isBusy, isFalse);
      },
    );
  }

  test('a take that dies mid-write leaves no file and no row', () async {
    camera.partialThenThrow = true;

    expect(await controller.captureVideo(), isNull);

    expect(controller.recordings, isEmpty);
    expect(repository.saveCount, 0);
    expect(controller.error, isNotNull);
    // A truncated mp4 left behind would be adopted by recoverOrphans.
    expect(appDir.listSync(), isEmpty);
  });

  test(
    'a camera permission failure after a partial write deletes the file',
    () async {
      camera.partialThenThrow = true;
      camera.failure = const CameraPermissionDeniedException();

      expect(await controller.capturePhoto(), isNull);
      expect(controller.error, 'Camera permission denied.');
      expect(appDir.listSync(), isEmpty);
    },
  );

  test('a photo is refused while an audio recording is starting', () async {
    recorder.permissionGate = Completer<void>();
    final Future<void> starting = controller.startRecording();
    await Future<void>.delayed(Duration.zero);

    expect(await controller.capturePhoto(), isNull);

    expect(controller.error, 'Stop the current recording first.');
    expect(camera.photoPath, isNull);
    expect(controller.recordings, isEmpty);
    recorder.permissionGate!.complete();
    await starting;
  });

  test('a video is refused while an audio recording is active', () async {
    await controller.startRecording();
    expect(controller.isRecording, isTrue);

    expect(await controller.captureVideo(), isNull);

    expect(controller.error, 'Stop the current recording first.');
    expect(camera.videoPath, isNull);
    expect(controller.recordings, isEmpty);
  });

  test('an audio recording is refused while the camera is open', () async {
    camera.gate = Completer<void>();
    final Future<String?> taking = controller.capturePhoto();
    await Future<void>.delayed(Duration.zero);

    await controller.startRecording();

    expect(controller.isRecording, isFalse);
    expect(controller.error, 'Close the camera first.');
    camera.gate!.complete();
    expect(await taking, isNotNull);
    // The refusal was about a camera that is closed now; it must not linger.
    expect(controller.error, isNull);
  });

  group('isCameraPermissionDenied', () {
    for (final (String code, bool denied) in <(String, bool)>[
      ('CameraAccessDenied', true),
      ('CameraAccessDeniedWithoutPrompt', true),
      ('CameraAccessRestricted', true),
      ('AudioAccessDenied', true),
      ('AudioAccessDeniedWithoutPrompt', true),
      ('cameraNotFound', false),
      ('CameraAccessory', false),
      ('captureTimeout', false),
    ]) {
      test('$code -> $denied', () {
        expect(isCameraPermissionDenied(code), denied);
      });
    }
  });

  group('savesTakeOnExit', () {
    test('video that is recording saves; everything else is a cancel', () {
      expect(savesTakeOnExit(video: true, recording: true), isTrue);
      expect(savesTakeOnExit(video: true, recording: false), isFalse);
      expect(savesTakeOnExit(video: false, recording: true), isFalse);
      expect(savesTakeOnExit(video: false, recording: false), isFalse);
    });
  });
}
