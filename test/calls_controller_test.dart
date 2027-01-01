import 'dart:async';
import 'dart:io';

import 'package:augustyniak_capture/features/calls/domain/call_audio_player.dart';
import 'package:augustyniak_capture/features/calls/domain/call_chat.dart';
import 'package:augustyniak_capture/features/calls/domain/call_session.dart';
import 'package:augustyniak_capture/features/calls/domain/calls_repository.dart';
import 'package:augustyniak_capture/features/calls/presentation/calls_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeCallAudioPlayer implements CallAudioPlayer {
  final StreamController<Duration> _pos =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _dur =
      StreamController<Duration>.broadcast();
  final StreamController<void> _done = StreamController<void>.broadcast();

  String? lastPlayedFile;
  Duration? lastStartAt;
  Duration? lastSeek;
  double lastSpeed = 1.0;
  bool paused = false;
  bool stopped = false;

  void emitPosition(Duration d) => _pos.add(d);

  @override
  Stream<Duration> get onPositionChanged => _pos.stream;

  @override
  Stream<Duration> get onDurationChanged => _dur.stream;

  @override
  Stream<void> get onPlayerComplete => _done.stream;

  @override
  Future<void> playFile(
    String filePath, {
    double speed = 1.0,
    Duration? startAt,
  }) async {
    lastPlayedFile = filePath;
    lastSpeed = speed;
    lastStartAt = startAt;
    paused = false;
    stopped = false;
  }

  @override
  Future<void> pause() async => paused = true;

  @override
  Future<void> resume() async => paused = false;

  @override
  Future<void> stop() async => stopped = true;

  @override
  Future<void> seek(Duration position) async => lastSeek = position;

  @override
  Future<void> setPlaybackRate(double rate) async => lastSpeed = rate;

  @override
  Future<void> dispose() async {
    await _pos.close();
    await _dur.close();
    await _done.close();
  }
}

class _SingleSessionRepo implements CallsRepository {
  _SingleSessionRepo(this.detail);
  final CallSessionDetail detail;

  @override
  Future<CallsLibrarySnapshot> listSessions({
    String query = '',
    DateTime? fromDate,
    DateTime? toDate,
    CallSessionSourceKind? kindFilter,
  }) async =>
      CallsLibrarySnapshot(sessions: <CallSessionSummary>[detail.summary]);

  @override
  Future<CallSessionDetail?> loadSession(String name) async => detail;

  @override
  Future<String?> readMarkdownDocument(
    String folderPath,
    String relativePath,
  ) async => null;

  @override
  List<CallChatMessage> loadLegacyAnalyses(String sessionName) =>
      const <CallChatMessage>[];
}

void main() {
  late Directory tempDir;
  late File trackA;
  late File trackB;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('calls_ctrl_test_');
    trackA = File(p.join(tempDir.path, 'them.wav'))..writeAsStringSync('a');
    trackB = File(p.join(tempDir.path, 'me.wav'))..writeAsStringSync('b');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('tracks active segment, seeks timestamps, cycles speed, switches tracks', () async {
    final _FakeCallAudioPlayer player = _FakeCallAudioPlayer();
    final CallSessionDetail detail = CallSessionDetail(
      summary: const CallSessionSummary(
        name: 'live-1',
        sourceKind: CallSessionSourceKind.liveSession,
        durationSeconds: 30,
        folderPath: '/tmp/live-1',
        hasAudio: true,
      ),
      audioTracks: <CallAudioTrack>[
        CallAudioTrack(label: 'Them (output)', filePath: trackA.path),
        CallAudioTrack(label: 'Me (mic)', filePath: trackB.path),
      ],
      segments: const <CallSegment>[
        CallSegment(id: 1, startSeconds: 0, endSeconds: 5, speaker: 'them', text: 'Hi'),
        CallSegment(id: 2, startSeconds: 6, endSeconds: 12, speaker: 'me', text: 'Hello'),
      ],
    );

    final CallsController ctrl = CallsController(
      repository: _SingleSessionRepo(detail),
      audioPlayer: player,
    );
    addTearDown(ctrl.dispose);

    await ctrl.selectSession('live-1');
    await ctrl.playFromSeconds(6.5);
    expect(ctrl.isPlaying, isTrue);
    expect(player.lastPlayedFile, trackA.path);
    expect(player.lastStartAt, const Duration(milliseconds: 6500));
    expect(ctrl.activeSegmentIndex, 1);

    player.emitPosition(const Duration(seconds: 2));
    await Future<void>.delayed(Duration.zero);
    expect(ctrl.activeSegmentIndex, 0);

    await ctrl.cycleSpeed();
    expect(ctrl.playbackSpeed, 1.25);
    expect(player.lastSpeed, 1.25);

    await ctrl.selectTrack(1);
    expect(ctrl.activeTrackIndex, 1);
    expect(player.lastPlayedFile, trackB.path);

    ctrl.setFollowPlayback(false);
    expect(ctrl.followPlayback, isFalse);
  });
}
