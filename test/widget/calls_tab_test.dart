import 'dart:async';
import 'dart:io';

import 'package:augustyniak_capture/app/ui_kit.dart';
import 'package:augustyniak_capture/features/calls/domain/call_audio_player.dart';
import 'package:augustyniak_capture/features/calls/domain/call_chat.dart';
import 'package:augustyniak_capture/features/calls/domain/call_chat_service.dart';
import 'package:augustyniak_capture/features/calls/domain/call_session.dart';
import 'package:augustyniak_capture/features/calls/domain/calls_repository.dart';
import 'package:augustyniak_capture/features/calls/domain/web_search_service.dart';
import 'package:augustyniak_capture/features/calls/presentation/calls_controller.dart';
import 'package:augustyniak_capture/features/calls/presentation/calls_tab.dart';
import 'package:augustyniak_capture/features/settings/domain/provider_profile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

class _FakePlayer implements CallAudioPlayer {
  final StreamController<Duration> _pos =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _dur =
      StreamController<Duration>.broadcast();
  final StreamController<void> _done = StreamController<void>.broadcast();
  Duration? seekedTo;
  String? playedFile;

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
    playedFile = filePath;
    seekedTo = startAt;
  }

  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> seek(Duration position) async => seekedTo = position;
  @override
  Future<void> setPlaybackRate(double rate) async {}
  @override
  Future<void> dispose() async {
    await _pos.close();
    await _dur.close();
    await _done.close();
  }
}

class _FakeCallsRepo implements CallsRepository {
  _FakeCallsRepo(this.detail);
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
  ) async => '# Readme\nSample doc.';

  @override
  List<CallChatMessage> loadLegacyAnalyses(String sessionName) =>
      const <CallChatMessage>[];
}

class _ProposalChatService implements CallChatService {
  @override
  Future<CallChatReply> reply({
    required CallSessionDetail session,
    required List<CallChatMessage> history,
    required String userMessage,
    required ProviderProfile profile,
    List<WebSearchResultItem>? approvedWebResults,
    String? approvedWebQuery,
  }) async {
    if (approvedWebQuery != null) {
      return CallChatReply(answer: 'Verified from web: $approvedWebQuery');
    }
    return const CallChatReply(
      answer: 'I need to verify that online.',
      proposedWebQuery: 'product launch date 2027',
      proposedWebReason: 'Verify external announcement',
    );
  }
}

class _SpySearch implements WebSearchService {
  final List<String> calls = <String>[];
  @override
  bool get isAvailable => true;
  @override
  String? get unavailableReason => null;
  @override
  Future<List<WebSearchResultItem>> search(String approvedQuery) async {
    calls.add(approvedQuery);
    return const <WebSearchResultItem>[
      WebSearchResultItem(
        title: 'Launch Notes',
        url: 'https://example.com/launch',
        snippet: 'Confirmed Q1 launch.',
      ),
    ];
  }
}

void main() {
  late Directory tempDir;
  late File audioFile;

  setUp(() {
    Console.activate(ConsolePalette.dark);
    tempDir = Directory.systemTemp.createTempSync('calls_tab_widget_');
    audioFile = File(p.join(tempDir.path, 'audio.mp3'))
      ..writeAsStringSync('mp3');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  CallSessionDetail buildDetail() => CallSessionDetail(
    summary: CallSessionSummary(
      name: '2026-12-31_sync',
      title: 'Product Roadmap Call',
      startedAtRaw: '2026-12-31T10:00:00',
      durationSeconds: 120,
      language: 'pl',
      sourceKind: CallSessionSourceKind.recordedCall,
      folderPath: tempDir.path,
      hasAudio: true,
    ),
    audioTracks: <CallAudioTrack>[
      CallAudioTrack(label: 'Audio', filePath: audioFile.path),
    ],
    segments: const <CallSegment>[
      CallSegment(
        id: 1,
        startSeconds: 15,
        endSeconds: 25,
        speaker: 'Lukasz',
        text: 'Sprawdźmy termin premiery.',
      ),
    ],
    insights: const CallInsights(
      tldr: 'Agreed on Q1 milestones.',
      keyDecisions: <String>['Ship Calls tab first'],
      markdownDocuments: <String>['README.md'],
    ),
  );

  testWidgets('wide master-detail: timestamp seek, insights, approval-gated web search', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final _FakePlayer player = _FakePlayer();
    final _SpySearch search = _SpySearch();
    const ProviderProfile profile = ProviderProfile(
      id: 'p1',
      name: 'Ollama',
      kind: ProfileKind.enrichment,
      endpoint: 'http://127.0.0.1:11434/v1/chat/completions',
      model: 'qwen3:8b',
    );
    final CallsController controller = CallsController(
      repository: _FakeCallsRepo(buildDetail()),
      chatService: _ProposalChatService(),
      webSearchResolver: ({
        ProviderProfile? selectedProfile,
        required String sessionName,
      }) => search,
      enrichmentProfilesResolver: () => const <ProviderProfile>[profile],
      activeEnrichmentProfileResolver: () => profile,
      audioPlayer: player,
    );
    addTearDown(controller.dispose);
    await controller.refresh();

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark, useMaterial3: true),
        home: Scaffold(
          body: AnimatedBuilder(
            animation: controller,
            builder: (BuildContext _, Widget? _) => CallsTab(
              controller: controller,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Product Roadmap Call'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('call-row-2026-12-31_sync')));
    await tester.pump();
    await tester.pump();

    // Click transcript timestamp -> seeks player
    expect(find.text('Sprawdźmy termin premiery.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('call-ts-1')));
    await tester.pump();
    expect(player.seekedTo, const Duration(seconds: 15));

    // Switch to Insights
    await tester.tap(find.text('INSIGHTS'));
    await tester.pump();
    expect(find.text('Agreed on Q1 milestones.'), findsOneWidget);
    expect(find.text('Ship Calls tab first'), findsOneWidget);

    // Switch to Chat and send message triggering pending web search proposal
    await tester.tap(find.text('CHAT'));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey<String>('call-chat-input')),
      'When is the launch?',
    );
    await tester.tap(find.byKey(const ValueKey<String>('call-chat-send')));
    await tester.pump();
    await tester.pump();

    expect(find.text('WEB SEARCH APPROVAL REQUIRED'), findsOneWidget);
    expect(search.calls, isEmpty);

    // Approve & Search -> executes only the query
    await tester.tap(find.byKey(const ValueKey<String>('web-search-approve-btn')));
    await tester.pump();
    await tester.pump();

    expect(search.calls, <String>['product launch date 2027']);
    expect(find.text('WEB SEARCH APPROVED'), findsOneWidget);
    expect(
      find.text('Verified from web: product launch date 2027'),
      findsOneWidget,
    );
  });

  testWidgets('narrow layout opens detail route when tapping session row', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(420, 840);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final CallsController controller = CallsController(
      repository: _FakeCallsRepo(buildDetail()),
      audioPlayer: _FakePlayer(),
    );
    addTearDown(controller.dispose);
    await controller.refresh();

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark, useMaterial3: true),
        home: Scaffold(
          body: AnimatedBuilder(
            animation: controller,
            builder: (BuildContext _, Widget? _) => CallsTab(
              controller: controller,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey<String>('call-row-2026-12-31_sync')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('TRANSCRIPT 1'), findsOneWidget);
    expect(find.text('INSIGHTS'), findsOneWidget);
    expect(find.text('CHAT'), findsOneWidget);
  });
}
