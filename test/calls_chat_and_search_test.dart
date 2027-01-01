import 'dart:convert';

import 'package:augustyniak_capture/core/database/app_database.dart';
import 'package:augustyniak_capture/features/calls/data/http_call_chat_service.dart';
import 'package:augustyniak_capture/features/calls/data/http_web_search_service.dart';
import 'package:augustyniak_capture/features/calls/data/sqlite_call_chat_repository.dart';
import 'package:augustyniak_capture/features/calls/domain/call_audio_player.dart';
import 'package:augustyniak_capture/features/calls/domain/call_chat.dart';
import 'package:augustyniak_capture/features/calls/domain/call_chat_service.dart';
import 'package:augustyniak_capture/features/calls/domain/call_session.dart';
import 'package:augustyniak_capture/features/calls/domain/calls_repository.dart';
import 'package:augustyniak_capture/features/calls/domain/web_search_service.dart';
import 'package:augustyniak_capture/features/calls/presentation/calls_controller.dart';
import 'package:augustyniak_capture/features/costs/domain/usage_parsing.dart';
import 'package:augustyniak_capture/features/settings/domain/provider_profile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqlite3/sqlite3.dart';

class _NoopCallAudioPlayer implements CallAudioPlayer {
  @override
  Stream<Duration> get onPositionChanged => const Stream<Duration>.empty();
  @override
  Stream<Duration> get onDurationChanged => const Stream<Duration>.empty();
  @override
  Stream<void> get onPlayerComplete => const Stream<void>.empty();
  @override
  Future<void> playFile(
    String filePath, {
    double speed = 1.0,
    Duration? startAt,
  }) async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setPlaybackRate(double rate) async {}
  @override
  Future<void> dispose() async {}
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
  }) async => CallsLibrarySnapshot(sessions: <CallSessionSummary>[detail.summary]);

  @override
  Future<CallSessionDetail?> loadSession(String name) async =>
      name == detail.summary.name ? detail : null;

  @override
  Future<String?> readMarkdownDocument(
    String folderPath,
    String relativePath,
  ) async => null;

  @override
  List<CallChatMessage> loadLegacyAnalyses(String sessionName) =>
      const <CallChatMessage>[];
}

class _FakeChatService implements CallChatService {
  _FakeChatService(this.replies);
  final List<CallChatReply> replies;
  final List<String?> seenApprovedQueries = <String?>[];
  int callCount = 0;

  @override
  Future<CallChatReply> reply({
    required CallSessionDetail session,
    required List<CallChatMessage> history,
    required String userMessage,
    required ProviderProfile profile,
    List<WebSearchResultItem>? approvedWebResults,
    String? approvedWebQuery,
  }) async {
    seenApprovedQueries.add(approvedWebQuery);
    final CallChatReply next = replies[callCount.clamp(0, replies.length - 1)];
    callCount++;
    return next;
  }
}

class _SpyWebSearchService implements WebSearchService {
  final List<String> queries = <String>[];

  @override
  bool get isAvailable => true;

  @override
  String? get unavailableReason => null;

  @override
  Future<List<WebSearchResultItem>> search(String approvedQuery) async {
    queries.add(approvedQuery);
    return <WebSearchResultItem>[
      WebSearchResultItem(
        title: 'Official docs',
        url: 'https://example.com/docs',
        snippet: 'Latest release info for $approvedQuery',
      ),
    ];
  }
}

void main() {
  const ProviderProfile localProfile = ProviderProfile(
    id: 'local-1',
    name: 'Local Ollama',
    kind: ProfileKind.enrichment,
    endpoint: 'http://127.0.0.1:11434/v1/chat/completions',
    model: 'qwen3:8b',
  );

  const ProviderProfile openAiProfile = ProviderProfile(
    id: 'openai-1',
    name: 'OpenAI',
    kind: ProfileKind.enrichment,
    endpoint: 'https://api.openai.com/v1/chat/completions',
    model: 'gpt-4o-mini',
    bearerToken: 'sk-test-123',
  );

  const CallSessionDetail sampleDetail = CallSessionDetail(
    summary: CallSessionSummary(
      name: '2026-12-30_call',
      title: 'Architecture call',
      sourceKind: CallSessionSourceKind.recordedCall,
      folderPath: '/tmp/call',
    ),
    segments: <CallSegment>[
      CallSegment(
        id: 1,
        startSeconds: 5,
        endSeconds: 10,
        speaker: 'me',
        text: 'SECRET_TRANSCRIPT_TOKEN should never be sent to web search.',
      ),
    ],
  );

  test('parseCallChatReply strips proposal marker and parses query/reason', () {
    final CallChatReply parsed = parseCallChatReply(
      'I should verify that release date.\n'
      '[[WEB_SEARCH_PROPOSAL: {"query": "flutter 3.40 release", "reason": "Check current stable version"}]]',
    );
    expect(parsed.answer, 'I should verify that release date.');
    expect(parsed.proposedWebQuery, 'flutter 3.40 release');
    expect(parsed.proposedWebReason, 'Check current stable version');

    final CallChatReply plain = parseCallChatReply('Just an answer.');
    expect(plain.answer, 'Just an answer.');
    expect(plain.proposedWebQuery, isNull);
  });

  test('SqliteCallChatRepository persists messages and web search state', () async {
    AppDatabase.resetForTesting();
    final Database rawDb = sqlite3.openInMemory();
    final AppDatabase appDb = await AppDatabase.getInstance(overrideDb: rawDb);
    addTearDown(() {
      appDb.close();
      AppDatabase.resetForTesting();
    });

    final SqliteCallChatRepository repo = SqliteCallChatRepository(appDb.rawDb);
    final CallChatMessage msg = CallChatMessage(
      id: 'm1',
      sessionName: 's1',
      role: CallChatRole.assistant,
      content: 'Need external verification.',
      createdAt: DateTime.utc(2027, 1, 1, 10),
      model: 'qwen3:8b',
      webSearch: const WebSearchProposal(
        query: 'dart sqlite fts5',
        reason: 'Confirm FTS5 docs',
      ),
    );
    repo.saveMessage(msg);

    final List<CallChatMessage> loaded = repo.listMessages('s1');
    expect(loaded, hasLength(1));
    expect(loaded.single.webSearch?.status, WebSearchProposalStatus.pending);
    expect(loaded.single.webSearch?.query, 'dart sqlite fts5');

    repo.updateMessage(
      msg.copyWith(
        webSearch: msg.webSearch!.copyWith(
          status: WebSearchProposalStatus.approved,
          results: const <WebSearchResultItem>[
            WebSearchResultItem(
              title: 'SQLite FTS5',
              url: 'https://sqlite.org/fts5.html',
              snippet: 'FTS5 extension docs',
            ),
          ],
        ),
      ),
    );
    final CallChatMessage updated = repo.listMessages('s1').single;
    expect(updated.webSearch?.status, WebSearchProposalStatus.approved);
    expect(updated.webSearch?.results.single.url, 'https://sqlite.org/fts5.html');

    repo.clearSession('s1');
    expect(repo.listMessages('s1'), isEmpty);
  });

  test('web search strictly requires explicit approval and sends only approved query', () async {
    final _SpyWebSearchService spySearch = _SpyWebSearchService();
    final _FakeChatService fakeChat = _FakeChatService(<CallChatReply>[
      const CallChatReply(
        answer: 'Let me check that after you approve.',
        proposedWebQuery: 'original query',
        proposedWebReason: 'Verify external fact',
      ),
      const CallChatReply(answer: 'According to https://example.com/docs it is ready.'),
    ]);

    final CallsController controller = CallsController(
      repository: _FakeCallsRepo(sampleDetail),
      chatService: fakeChat,
      webSearchResolver: ({
        ProviderProfile? selectedProfile,
        required String sessionName,
      }) => spySearch,
      enrichmentProfilesResolver: () => const <ProviderProfile>[localProfile],
      activeEnrichmentProfileResolver: () => localProfile,
      audioPlayer: _NoopCallAudioPlayer(),
    );
    addTearDown(controller.dispose);

    await controller.selectSession(sampleDetail.summary.name);
    await controller.sendMessage('Is the latest release out?');

    // Zero searches before explicit approval.
    expect(spySearch.queries, isEmpty);
    final CallChatMessage proposalMsg = controller.messages.last;
    expect(proposalMsg.webSearch?.status, WebSearchProposalStatus.pending);

    // Dismissing never triggers search either.
    controller.dismissWebSearch(proposalMsg.id);
    expect(spySearch.queries, isEmpty);
    expect(
      controller.messages.last.webSearch?.status,
      WebSearchProposalStatus.dismissed,
    );

    // Manual proposal also does not run search until approved.
    controller.proposeManualWebSearch('manual draft query');
    expect(spySearch.queries, isEmpty);
    final CallChatMessage manualMsg = controller.messages.last;

    // Approve with edited query -> ONLY the edited query string leaves.
    await controller.approveWebSearch(
      manualMsg.id,
      editedQuery: 'approved edited query',
    );
    expect(spySearch.queries, <String>['approved edited query']);
    expect(
      spySearch.queries.single,
      isNot(contains('SECRET_TRANSCRIPT_TOKEN')),
    );
    expect(fakeChat.seenApprovedQueries.last, 'approved edited query');
    expect(
      controller.messages
          .firstWhere((CallChatMessage m) => m.id == manualMsg.id)
          .webSearch
          ?.status,
      WebSearchProposalStatus.approved,
    );
  });

  test('HttpCallChatService posts messages and records usage', () async {
    MeasuredUsage? recordedUsage;
    String? recordedSession;
    String? recordedModel;

    final MockClient client = MockClient((http.Request req) async {
      expect(req.url.toString(), localProfile.endpoint);
      final Map<String, dynamic> body =
          jsonDecode(req.body) as Map<String, dynamic>;
      expect(body['model'], 'qwen3:8b');
      return http.Response(
        jsonEncode(<String, dynamic>{
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'message': <String, dynamic>{
                'content': 'Check [00:05] for details.',
              },
            },
          ],
          'usage': <String, dynamic>{
            'prompt_tokens': 120,
            'completion_tokens': 24,
          },
        }),
        200,
      );
    });

    final HttpCallChatService service = HttpCallChatService(
      client: client,
      onUsage: ({
        required String sessionName,
        required String provider,
        required String model,
        required MeasuredUsage usage,
      }) {
        recordedSession = sessionName;
        recordedModel = model;
        recordedUsage = usage;
      },
    );

    final CallChatReply reply = await service.reply(
      session: sampleDetail,
      history: const <CallChatMessage>[],
      userMessage: 'What was said?',
      profile: localProfile,
    );

    expect(reply.answer, 'Check [00:05] for details.');
    expect(recordedSession, sampleDetail.summary.name);
    expect(recordedModel, 'qwen3:8b');
    expect(recordedUsage?.inputTokens, 120);
    expect(recordedUsage?.outputTokens, 24);
  });

  test('SearxngWebSearchService and OpenAiResponsesWebSearchService parse results', () async {
    final MockClient searxClient = MockClient((http.Request req) async {
      expect(req.url.queryParameters['q'], 'dart fts5');
      expect(req.url.queryParameters['format'], 'json');
      return http.Response(
        jsonEncode(<String, dynamic>{
          'results': <Map<String, dynamic>>[
            <String, dynamic>{
              'title': 'SQLite FTS5',
              'url': 'https://sqlite.org/fts5.html',
              'content': 'Full-text search extension.',
            },
          ],
        }),
        200,
      );
    });
    final SearxngWebSearchService searx = SearxngWebSearchService(
      baseUrl: 'http://127.0.0.1:8888/search',
      client: searxClient,
    );
    final List<WebSearchResultItem> searxResults = await searx.search(
      'dart fts5',
    );
    expect(searxResults.single.title, 'SQLite FTS5');

    final MockClient openAiClient = MockClient((http.Request req) async {
      expect(req.url.toString(), 'https://api.openai.com/v1/responses');
      final Map<String, dynamic> body =
          jsonDecode(req.body) as Map<String, dynamic>;
      expect(body['tools'], <Map<String, String>>[
        <String, String>{'type': 'web_search_preview'},
      ]);
      expect(body['input'], contains('latest flutter'));
      expect(body['input'], isNot(contains('SECRET_TRANSCRIPT_TOKEN')));
      return http.Response(
        jsonEncode(<String, dynamic>{
          'output': <Map<String, dynamic>>[
            <String, dynamic>{
              'content': <Map<String, dynamic>>[
                <String, dynamic>{
                  'text': 'Flutter latest stable info.',
                  'annotations': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'type': 'url_citation',
                      'url': 'https://flutter.dev',
                      'title': 'Flutter',
                      'start_index': 0,
                    },
                  ],
                },
              ],
            },
          ],
        }),
        200,
      );
    });
    final OpenAiResponsesWebSearchService openAi =
        OpenAiResponsesWebSearchService(
          profile: openAiProfile,
          client: openAiClient,
        );
    final List<WebSearchResultItem> openAiResults = await openAi.search(
      'latest flutter',
    );
    expect(openAiResults.single.url, 'https://flutter.dev');
  });
}
