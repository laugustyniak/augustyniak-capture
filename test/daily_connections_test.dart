import 'dart:convert';
import 'dart:math';

import 'package:augustyniak_capture/features/connections/data/http_daily_connections_service.dart';
import 'package:augustyniak_capture/features/connections/domain/daily_connections.dart';
import 'package:augustyniak_capture/features/costs/domain/usage_parsing.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/settings/domain/provider_profile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Recording capture(String id, DateTime day, String? text, {bool done = false}) =>
    Recording(
      id: id,
      isProcessedByUser: done,
      filePath: '/tmp/$id.txt',
      createdAt: day,
      durationMs: 0,
      status: RecordingStatus.completed,
      type: CaptureType.text,
      transcript: text,
    );

void main() {
  final DateTime day = DateTime(2026, 10, 3);
  final List<Recording> recordings = <Recording>[
    capture('one', DateTime(2026, 10, 3, 8), 'Ulepszyć wyszukiwanie'),
    capture('two', DateTime(2026, 10, 3, 20), 'Indeks wyszukiwania'),
    capture('blank', DateTime(2026, 10, 3, 21), '   '),
    capture('yesterday', DateTime(2026, 10, 2, 23), 'Poprzedni dzień'),
  ];

  test('local day selection includes every text-ready capture only', () {
    expect(capturesOnDay(recordings, day).map((Recording r) => r.id), <String>[
      'one',
      'two',
    ]);
  });

  test('open selection takes every not-done text-ready capture, any day', () {
    final List<Recording> desk = <Recording>[
      ...recordings,
      capture('done', DateTime(2026, 9, 1), 'Already handled', done: true),
      capture('old', DateTime(2025, 1, 1), 'Still open from last year'),
    ];
    expect(
      capturesInScope(
        desk,
        const ConnectionsScope.open(),
      ).map((Recording r) => r.id),
      <String>['one', 'two', 'yesterday', 'old'],
    );
    expect(
      capturesInScope(
        desk,
        ConnectionsScope.day(day),
      ).map((Recording r) => r.id),
      <String>['one', 'two'],
    );
  });

  test(
    'open review sends exactly the open captures and files open usage',
    () async {
      late List<dynamic> sent;
      bool? reportedOpen;
      final HttpDailyConnectionsService service = HttpDailyConnectionsService(
        recordUsage:
            ({
              required day,
              required openCaptures,
              required provider,
              required model,
              required usage,
            }) => reportedOpen = openCaptures,
        activeProfile: () => const ProviderProfile(
          id: 'p',
          name: 'Model',
          endpoint: 'https://example.com/v1/chat/completions',
          kind: ProfileKind.enrichment,
        ),
        client: MockClient((http.Request request) async {
          final Map<String, dynamic> body =
              jsonDecode(utf8.decode(request.bodyBytes))
                  as Map<String, dynamic>;
          sent =
              jsonDecode(
                    ((body['messages'] as List<dynamic>).last
                            as Map<String, dynamic>)['content']
                        as String,
                  )
                  as List<dynamic>;
          return http.Response(
            jsonEncode(<String, dynamic>{
              'usage': <String, int>{
                'prompt_tokens': 1,
                'completion_tokens': 1,
              },
              'choices': <dynamic>[
                <String, dynamic>{
                  'message': <String, dynamic>{
                    'content': jsonEncode(<String, dynamic>{
                      'groups': <dynamic>[],
                    }),
                  },
                },
              ],
            }),
            200,
          );
        }),
      );
      final DailyConnectionsReport report = await service.review(
        const ConnectionsScope.open(),
        <Recording>[
          ...recordings,
          capture('done', DateTime(2026, 9, 1), 'Handled', done: true),
        ],
      );
      expect(sent.map((dynamic c) => c['id']), <String>[
        'one',
        'two',
        'yesterday',
      ]);
      expect(report.scope.isOpen, isTrue);
      expect(reportedOpen, isTrue);
      service.close();
    },
  );

  test('excerpts shrink to the text budget but keep every capture', () {
    expect(HttpDailyConnectionsService.excerptLimit(1), 2000);
    expect(HttpDailyConnectionsService.excerptLimit(60), 2000);
    expect(HttpDailyConnectionsService.excerptLimit(61), 1967);
    expect(HttpDailyConnectionsService.excerptLimit(600), 200);
    expect(HttpDailyConnectionsService.excerptLimit(100), 1200);
    // AC-B1: the open scope never asks for more than 300 captures, so the
    // floor can no longer overflow the budget (this replaces the old
    // excerptLimit(5000) == 200 assertion, which pinned the overflow).
    expect(HttpDailyConnectionsService.excerptLimit(300), 400);
    expect(
      300 * HttpDailyConnectionsService.excerptLimit(300),
      lessThanOrEqualTo(HttpDailyConnectionsService.textBudgetChars),
    );
    final String text = '${'a' * 1500}MIDDLE${'z' * 1500}';
    expect(
      HttpDailyConnectionsService.excerpt(text, 2000),
      '${'a' * 1300}\n[…]\n${'z' * 700}',
    );
    final String small = HttpDailyConnectionsService.excerpt(text, 200);
    expect(small, startsWith('a' * 130));
    expect(small, endsWith('z' * 70));
    expect(small.length, 200 + '\n[…]\n'.length);
  });

  // --- #417: the open scope is a bounded request ---------------------------

  Recording bulky(int i, {String? title, String? summary, String? text}) =>
      Recording(
        id: 'c$i',
        filePath: '/tmp/c$i.txt',
        createdAt: DateTime(2026, 1, 1).add(Duration(minutes: i)),
        durationMs: 0,
        status: RecordingStatus.completed,
        type: CaptureType.text,
        title: title,
        summary: summary,
        transcript: text ?? 'text $i',
      );

  Future<List<Map<String, dynamic>>> sentTo(
    ConnectionsScope scope,
    List<Recording> captures,
  ) async {
    late List<Map<String, dynamic>> sent;
    final HttpDailyConnectionsService service = HttpDailyConnectionsService(
      activeProfile: () => const ProviderProfile(
        id: 'p',
        name: 'Model',
        endpoint: 'https://example.com/v1/chat/completions',
        kind: ProfileKind.enrichment,
      ),
      client: MockClient((http.Request request) async {
        final Map<String, dynamic> body =
            jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>;
        sent =
            (jsonDecode(
                      ((body['messages'] as List<dynamic>).last
                              as Map<String, dynamic>)['content']
                          as String,
                    )
                    as List<dynamic>)
                .cast<Map<String, dynamic>>();
        return http.Response(
          jsonEncode(<String, dynamic>{
            'choices': <dynamic>[
              <String, dynamic>{
                'message': <String, dynamic>{
                  'content': jsonEncode(<String, dynamic>{
                    'groups': <dynamic>[],
                  }),
                },
              },
            ],
          }),
          200,
        );
      }),
    );
    await service.review(scope, captures);
    service.close();
    return sent;
  }

  Set<String> newest(int from, int to) => <String>{
    for (int i = from; i < to; i++) 'c$i',
  };

  test('AC-B1: open selection keeps only the 300 newest open captures', () {
    // Shuffled input proves the cut is by createdAt, not by list position.
    final List<Recording> desk = <Recording>[
      for (int i = 0; i < 1000; i++) bulky(i),
    ]..shuffle(Random(7));
    final List<Recording> picked = capturesInScope(
      desk,
      const ConnectionsScope.open(),
    );
    expect(picked, hasLength(300));
    expect(picked.map((Recording r) => r.id).toSet(), newest(700, 1000));
  });

  test('AC-B1: under the cap the open scope is untouched; day is uncapped', () {
    final List<Recording> desk = <Recording>[
      for (int i = 0; i < 300; i++) bulky(i),
    ];
    expect(
      capturesInScope(desk, const ConnectionsScope.open()).map((r) => r.id),
      hasLength(300),
    );
    final List<Recording> busyDay = <Recording>[
      for (int i = 0; i < 400; i++)
        capture('d$i', DateTime(2026, 10, 3, 8, i % 60), 'text $i'),
    ];
    expect(capturesInScope(busyDay, ConnectionsScope.day(day)), hasLength(400));
  });

  test('AC-B1: service sends exactly the 300 newest of 1000 open', () async {
    final List<Recording> desk = <Recording>[
      for (int i = 0; i < 1000; i++) bulky(i),
    ]..shuffle(Random(3));
    final List<Map<String, dynamic>> sent = await sentTo(
      const ConnectionsScope.open(),
      desk,
    );
    expect(sent, hasLength(300));
    expect(
      sent.map((Map<String, dynamic> c) => c['id'] as String).toSet(),
      newest(700, 1000),
    );
  });

  test('AC-B2: title and summary are cut to 200 chars in the request', () async {
    final List<Map<String, dynamic>> sent = await sentTo(
      const ConnectionsScope.open(),
      <Recording>[
        bulky(1, title: 'T' * 500, summary: 'S' * 500),
        bulky(2, title: 'short', summary: 'brief'),
      ],
    );
    final Map<String, dynamic> long = sent.firstWhere(
      (Map<String, dynamic> c) => c['id'] == 'c1',
    );
    expect((long['title'] as String).length, lessThanOrEqualTo(200));
    expect((long['summary'] as String).length, lessThanOrEqualTo(200));
    expect(long['title'], startsWith('T'));
    final Map<String, dynamic> small = sent.firstWhere(
      (Map<String, dynamic> c) => c['id'] == 'c2',
    );
    expect(small['title'], 'short');
    expect(small['summary'], 'brief');
  });

  test('AC-B3: 1000 heavy open captures stay within the input budget', () async {
    final List<Recording> desk = <Recording>[
      for (int i = 0; i < 1000; i++)
        bulky(i, title: 'T' * 500, summary: 'S' * 500, text: 'x' * 10000),
    ];
    final List<Map<String, dynamic>> sent = await sentTo(
      const ConnectionsScope.open(),
      desk,
    );
    int total = 0;
    for (final Map<String, dynamic> c in sent) {
      total +=
          (c['text'] as String).length +
          (c['title'] as String).length +
          (c['summary'] as String).length;
    }
    // Budget plus fixed overhead per capture: the 5-char "[...]" excerpt
    // marker and a 200 + 200 title/summary allowance, for at most 300.
    expect(total, lessThanOrEqualTo(120000 + 300 * 405));
  });

  test('sends selected sources and rejects fabricated links', () async {
    late Map<String, dynamic> request;
    MeasuredUsage? reportedUsage;
    final HttpDailyConnectionsService service = HttpDailyConnectionsService(
      recordUsage:
          ({
            required day,
            required openCaptures,
            required provider,
            required model,
            required usage,
          }) {
            reportedUsage = usage;
            expect(openCaptures, isFalse);
          },
      activeProfile: () => const ProviderProfile(
        id: 'p',
        name: 'Model',
        endpoint: 'https://example.com/v1/chat/completions',
        kind: ProfileKind.enrichment,
        model: 'test-model',
        bearerToken: 'token',
      ),
      client: MockClient((http.Request sent) async {
        request =
            jsonDecode(utf8.decode(sent.bodyBytes)) as Map<String, dynamic>;
        expect(sent.headers['Authorization'], 'Bearer token');
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<String, dynamic>{
              'usage': <String, int>{
                'prompt_tokens': 120,
                'completion_tokens': 40,
              },
              'choices': <dynamic>[
                <String, dynamic>{
                  'message': <String, dynamic>{
                    'content': jsonEncode(<String, dynamic>{
                      'groups': <dynamic>[
                        <String, dynamic>{
                          'kind': 'complementary',
                          'title': 'Wyszukiwanie',
                          'explanation':
                              'Pierwsza uwaga i indeks uzupełniają się.',
                          'captureIds': <String>['one', 'two', 'one'],
                        },
                        <String, dynamic>{
                          'kind': 'sameTopic',
                          'title': 'Invalid',
                          'explanation': 'Only one real source.',
                          'captureIds': <String>['one', 'invented'],
                        },
                        <String, dynamic>{
                          'kind': 'appImprovement',
                          'title': 'Search',
                          'explanation': 'Improve the app search.',
                          'captureIds': <String>['one'],
                        },
                      ],
                    }),
                  },
                },
              ],
            }),
          ),
          200,
        );
      }),
    );

    final DailyConnectionsReport result = await service.review(
      ConnectionsScope.day(day),
      recordings,
    );
    final List<dynamic> sentCaptures =
        jsonDecode(
              ((request['messages'] as List<dynamic>).last
                      as Map<String, dynamic>)['content']
                  as String,
            )
            as List<dynamic>;
    expect(sentCaptures.map((dynamic c) => c['id']), <String>['one', 'two']);
    expect(
      (sentCaptures.first as Map<String, dynamic>)['text'],
      contains('Ulepszyć'),
    );
    expect(result.groups, hasLength(2));
    expect(result.groups.first.captureIds, <String>['one', 'two']);
    expect(result.groups.last.kind, ConnectionKind.appImprovement);
    expect(reportedUsage?.inputTokens, 120);
    expect(reportedUsage?.outputTokens, 40);
    service.close();
  });

  test('missing profile and malformed output fail clearly', () async {
    final HttpDailyConnectionsService disabled = HttpDailyConnectionsService(
      activeProfile: () => null,
    );
    await expectLater(
      disabled.review(ConnectionsScope.day(day), recordings),
      throwsA(isA<ConnectionsNotConfiguredException>()),
    );
    disabled.close();

    final HttpDailyConnectionsService malformed = HttpDailyConnectionsService(
      activeProfile: () => const ProviderProfile(
        id: 'p',
        name: 'Model',
        endpoint: 'https://example.com/chat',
        kind: ProfileKind.enrichment,
      ),
      client: MockClient((_) async => http.Response('not json', 200)),
    );
    await expectLater(
      malformed.review(ConnectionsScope.day(day), recordings),
      throwsA(isA<ConnectionsResponseException>()),
    );
    malformed.close();

    final HttpDailyConnectionsService inventedOnly =
        HttpDailyConnectionsService(
          activeProfile: () => const ProviderProfile(
            id: 'p',
            name: 'Model',
            endpoint: 'https://example.com/chat',
            kind: ProfileKind.enrichment,
          ),
          client: MockClient(
            (_) async => http.Response(
              jsonEncode(<String, dynamic>{
                'choices': <dynamic>[
                  <String, dynamic>{
                    'message': <String, dynamic>{
                      'content': jsonEncode(<String, dynamic>{
                        'groups': <dynamic>[
                          <String, dynamic>{
                            'kind': 'sameTopic',
                            'title': 'Invented',
                            'explanation': 'Unverifiable group',
                            'captureIds': <String>['one', 'invented'],
                          },
                        ],
                      }),
                    },
                  },
                ],
              }),
              200,
            ),
          ),
        );
    await expectLater(
      inventedOnly.review(ConnectionsScope.day(day), recordings),
      throwsA(isA<ConnectionsResponseException>()),
    );
    inventedOnly.close();
  });

  test(
    'public http is refused before the daily review sends a request',
    () async {
      int requests = 0;
      final HttpDailyConnectionsService service = HttpDailyConnectionsService(
        activeProfile: () => const ProviderProfile(
          id: 'p',
          name: 'Model',
          endpoint: 'http://api.example.com/v1/chat/completions',
          kind: ProfileKind.enrichment,
          bearerToken: 'token',
        ),
        client: MockClient((_) async {
          requests++;
          return http.Response('{}', 200);
        }),
      );

      await expectLater(
        service.review(ConnectionsScope.day(day), recordings),
        throwsA(isA<InsecureConnectionsEndpointException>()),
      );
      expect(requests, 0);
      expect(
        const InsecureConnectionsEndpointException().toString(),
        contains('Use HTTPS'),
      );
      service.close();
    },
  );

  test('an unsupported endpoint scheme is refused before review', () async {
    int requests = 0;
    final HttpDailyConnectionsService service = HttpDailyConnectionsService(
      activeProfile: () => const ProviderProfile(
        id: 'p',
        name: 'Model',
        endpoint: 'ftp://api.example.com/v1/chat/completions',
        kind: ProfileKind.enrichment,
      ),
      client: MockClient((_) async {
        requests++;
        return http.Response('{}', 200);
      }),
    );

    await expectLater(
      service.review(ConnectionsScope.day(day), recordings),
      throwsA(isA<InsecureConnectionsEndpointException>()),
    );
    expect(requests, 0);
    service.close();
  });
}
