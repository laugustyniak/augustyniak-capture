import 'package:flutter_test/flutter_test.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/proposed_action.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/domain/route_record.dart';

void main() {
  test('recording JSON round-trip preserves AI and user processing state', () {
    final DateTime processedAt = DateTime.utc(2026, 7, 21, 8, 30);
    final Recording original = Recording(
      id: 'abc',
      filePath: '/tmp/abc.m4a',
      createdAt: DateTime.utc(2026, 7, 20),
      durationMs: 1500,
      status: RecordingStatus.completed,
      transcript: 'Test',
      title: 'Spotkanie z klientem',
      isProcessedByUser: true,
      processedAt: processedAt,
    );

    final Recording restored = Recording.fromJson(original.toJson());

    expect(restored.id, original.id);
    expect(restored.status, RecordingStatus.completed);
    expect(restored.transcript, 'Test');
    expect(restored.title, 'Spotkanie z klientem');
    expect(restored.isProcessedByUser, isTrue);
    expect(restored.processedAt, processedAt);
  });

  test('mergedInto round-trips and stays out of legacy JSON', () {
    final Recording plain = Recording(
      id: 'abc',
      filePath: '/tmp/abc.m4a',
      createdAt: DateTime.utc(2026, 7, 20),
      durationMs: 1,
      status: RecordingStatus.completed,
    );
    expect(plain.mergedInto, isNull);
    expect(plain.toJson().containsKey('mergedInto'), isFalse);
    expect(Recording.fromJson(plain.toJson()).mergedInto, isNull);

    final Recording linked = plain.copyWith(mergedInto: 'new');
    expect(linked.toJson()['mergedInto'], 'new');
    expect(Recording.fromJson(linked.toJson()).mergedInto, 'new');
    expect(linked.copyWith(title: 't').mergedInto, 'new');
    expect(
      Recording.fromJson(<String, dynamic>{...plain.toJson(), 'mergedInto': 5})
          .mergedInto,
      isNull,
    );
  });

  test('sizeBytes round-trips, and legacy rows default it to zero', () {
    final Recording original = Recording(
      id: 'sized',
      filePath: '/tmp/sized.m4a',
      createdAt: DateTime.utc(2026, 7, 20),
      durationMs: 1500,
      sizeBytes: 7_123_456,
      status: RecordingStatus.completed,
    );

    expect(Recording.fromJson(original.toJson()).sizeBytes, 7_123_456);
    // Survives a status transition — the size is measured once, at capture.
    expect(
      original.copyWith(status: RecordingStatus.failed).sizeBytes,
      7_123_456,
    );

    final Recording legacy = Recording.fromJson(<String, dynamic>{
      'id': 'legacy',
      'filePath': '/tmp/legacy.m4a',
      'createdAt': DateTime.utc(2026, 7, 20).toIso8601String(),
      'durationMs': 900,
      'status': RecordingStatus.saved.name,
    });
    expect(legacy.sizeBytes, 0);
  });

  test('contentHash round-trips, and legacy rows leave it uncomputed', () {
    const String hash =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    final Recording original = Recording(
      id: 'hashed',
      filePath: '/tmp/hashed.m4a',
      createdAt: DateTime.utc(2026, 8, 6),
      durationMs: 1200,
      status: RecordingStatus.completed,
      contentHash: hash,
    );

    expect(Recording.fromJson(original.toJson()).contentHash, hash);
    expect(original.copyWith(title: 'edited').contentHash, hash);

    final Map<String, dynamic> legacyJson = original.toJson()
      ..remove('contentHash');
    expect(Recording.fromJson(legacyJson).contentHash, isNull);

    final Map<String, dynamic> malformedJson = original.toJson()
      ..['contentHash'] = 'not-a-sha256';
    expect(Recording.fromJson(malformedJson).contentHash, isNull);
  });

  test('copyWith edits transcript and title, and clears the title', () {
    final Recording original = Recording(
      id: 'x',
      filePath: '/tmp/x.m4a',
      createdAt: DateTime.utc(2026, 7, 20),
      durationMs: 100,
      status: RecordingStatus.completed,
      transcript: 'old',
      title: 'old title',
    );

    final Recording edited = original.copyWith(
      transcript: 'new',
      title: 'new title',
    );
    expect(edited.transcript, 'new');
    expect(edited.title, 'new title');

    final Recording untitled = edited.copyWith(clearTitle: true);
    expect(untitled.title, isNull);
    expect(untitled.transcript, 'new'); // unaffected
  });

  test('legacy JSON defaults to not reviewed', () {
    final Recording restored = Recording.fromJson(<String, dynamic>{
      'id': 'legacy',
      'filePath': '/tmp/legacy.m4a',
      'createdAt': DateTime.utc(2026, 7, 20).toIso8601String(),
      'durationMs': 900,
      'status': RecordingStatus.saved.name,
      'transcript': null,
      'error': null,
    });

    expect(restored.isProcessedByUser, isFalse);
    expect(restored.processedAt, isNull);
    expect(restored.title, isNull); // no title key on legacy rows
  });

  test('category, summary and tags round-trip through JSON', () {
    final Recording item = Recording(
      id: 'id-1',
      filePath: '/tmp/id-1.m4a',
      createdAt: DateTime.utc(2026, 7, 30, 10),
      durationMs: 4200,
      status: RecordingStatus.completed,
      category: CaptureCategory.meetingNote,
      summary: 'Ustalenia ze spotkania.',
      tags: const <String>['klient', 'oferta'],
      projectId: 'augustyniak-capture',
    );

    final Recording restored = Recording.fromJson(item.toJson());

    expect(restored.category, CaptureCategory.meetingNote);
    expect(restored.summary, 'Ustalenia ze spotkania.');
    expect(restored.tags, <String>['klient', 'oferta']);
    expect(restored.projectId, 'augustyniak-capture');
  });

  test('routes round-trip through JSON', () {
    final Recording item = Recording(
      id: 'routed',
      filePath: '/tmp/routed.m4a',
      createdAt: DateTime.utc(2026, 8, 4, 17, 9),
      durationMs: 5000,
      status: RecordingStatus.completed,
      routes: <RouteRecord>[
        RouteRecord(
          at: DateTime.utc(2026, 8, 4, 17, 20),
          kind: RouteKind.file,
          target: 'inbox.md · Acme',
        ),
      ],
    );

    final Recording restored = Recording.fromJson(item.toJson());

    expect(restored.routes, hasLength(1));
    expect(restored.routes.single.kind, RouteKind.file);
    expect(restored.routes.single.target, 'inbox.md · Acme');
    expect(restored.routes.single.at, DateTime.utc(2026, 8, 4, 17, 20));
  });

  test('legacy JSON has no routes', () {
    final Recording restored = Recording.fromJson(<String, dynamic>{
      'id': 'legacy',
      'filePath': '/tmp/legacy.m4a',
      'createdAt': '2026-01-01T00:00:00.000',
      'durationMs': 1000,
      'status': 'completed',
    });

    expect(restored.routes, isEmpty);
  });

  test('an unreadable route row is dropped without taking the others', () {
    // The rule every other field on this type follows: a hand-edited
    // recordings.json, or a row written by a build that knew a destination this
    // one does not, must cost that row and nothing more. Throwing here would
    // take the whole index down — the failure mode the durability rules exist
    // to prevent.
    final Recording restored = Recording.fromJson(<String, dynamic>{
      'id': 'mixed',
      'filePath': '/tmp/mixed.m4a',
      'createdAt': '2026-01-01T00:00:00.000',
      'durationMs': 1000,
      'status': 'completed',
      'routes': <Object?>[
        <String, dynamic>{
          'kind': 'telepathy',
          'at': '2026-01-01T00:00:00.000',
          'target': 'x',
        },
        <String, dynamic>{'kind': 'file', 'at': 'not-a-date', 'target': 'x'},
        <String, dynamic>{
          'kind': 'file',
          'at': '2026-01-02T00:00:00.000',
          'target': 'inbox.md',
        },
        'nonsense',
      ],
    });

    expect(restored.routes, hasLength(1));
    expect(restored.routes.single.target, 'inbox.md');
  });

  test('legacy JSON has no category, summary or tags', () {
    final Recording restored = Recording.fromJson(<String, dynamic>{
      'id': 'legacy',
      'filePath': '/tmp/legacy.m4a',
      'createdAt': '2026-01-01T00:00:00.000',
      'durationMs': 1000,
      'status': 'completed',
    });

    // Null, not `capture`: "never enriched" and "the model could not classify
    // it" are different states and the card renders them differently.
    expect(restored.category, isNull);
    expect(restored.summary, isNull);
    expect(restored.tags, isEmpty);
  });

  test('tags written with the retired provenance shape still load', () {
    // Rows in this shape are already on disk from the builds that stored an
    // owner per tag. Dropping the reader would not look like a regression — it
    // would silently empty every tagged capture on the next load.
    final Recording restored = Recording.fromJson(<String, dynamic>{
      'id': 'provenance-era',
      'filePath': '/tmp/provenance.m4a',
      'createdAt': '2026-01-01T00:00:00.000',
      'durationMs': 1000,
      'status': 'completed',
      'tags': <dynamic>[
        <String, dynamic>{'value': 'klient', 'source': 'ai'},
        <String, dynamic>{'value': 'oferta', 'source': 'human'},
        // A mixed file is possible: the two formats overlapped in time.
        'legal',
        // Duplicate across the shapes collapses to one tag.
        <String, dynamic>{'value': 'LEGAL', 'source': 'ai'},
      ],
    });

    // The retired `{value, source}` shape still loads — those rows are on disk
    // — but the owner is dropped, and a duplicate across the two shapes
    // collapses to one tag.
    expect(restored.tags, <String>['klient', 'oferta', 'legal']);
    // What goes back out is the plain list again.
    expect(restored.toJson()['tags'], everyElement(isA<String>()));
  });

  test('a category name from a newer build degrades to capture', () {
    final Recording restored = Recording.fromJson(<String, dynamic>{
      'id': 'future',
      'filePath': '/tmp/future.m4a',
      'createdAt': '2026-01-01T00:00:00.000',
      'durationMs': 1000,
      'status': 'completed',
      'category': 'journal',
    });

    expect(restored.category, CaptureCategory.capture);
  });

  test('a non-string category or summary does not take the load down', () {
    final Recording restored = Recording.fromJson(<String, dynamic>{
      'id': 'corrupt',
      'filePath': '/tmp/corrupt.m4a',
      'createdAt': '2026-01-01T00:00:00.000',
      'durationMs': 1000,
      'status': 'completed',
      'category': 7,
      'summary': <String>['nope'],
    });

    expect(restored.category, isNull);
    expect(restored.summary, isNull);
  });

  test('tags survive a non-list or mixed-type JSON value', () {
    final Recording broken = Recording.fromJson(<String, dynamic>{
      'id': 'broken',
      'filePath': '/tmp/broken.m4a',
      'createdAt': '2026-01-01T00:00:00.000',
      'durationMs': 1000,
      'status': 'completed',
      'tags': <dynamic>['ok', 7, null],
    });
    final Recording wrongType = Recording.fromJson(<String, dynamic>{
      'id': 'wrong',
      'filePath': '/tmp/wrong.m4a',
      'createdAt': '2026-01-01T00:00:00.000',
      'durationMs': 1000,
      'status': 'completed',
      'tags': 'klient',
    });

    expect(broken.tags, <String>['ok']);
    expect(wrongType.tags, isEmpty);
  });

  test('thumbPath round-trips, and legacy rows have none', () {
    final Recording item = Recording(
      id: 'vid',
      filePath: '/tmp/vid.mp4',
      createdAt: DateTime.utc(2026, 7, 30, 10),
      durationMs: 12000,
      status: RecordingStatus.completed,
      thumbPath: '/tmp/vid.thumb.jpg',
    );

    expect(Recording.fromJson(item.toJson()).thumbPath, '/tmp/vid.thumb.jpg');

    final Recording legacy = Recording.fromJson(<String, dynamic>{
      'id': 'legacy',
      'filePath': '/tmp/legacy.mp4',
      'createdAt': '2026-01-01T00:00:00.000',
      'durationMs': 1000,
      'status': 'completed',
    });
    expect(legacy.thumbPath, isNull);
  });

  test('a non-string thumbPath degrades to null instead of throwing', () {
    final Recording restored = Recording.fromJson(<String, dynamic>{
      'id': 'corrupt-thumb',
      'filePath': '/tmp/corrupt.mp4',
      'createdAt': '2026-01-01T00:00:00.000',
      'durationMs': 1000,
      'status': 'completed',
      'thumbPath': 42,
    });

    expect(restored.thumbPath, isNull);
  });

  test('copyWith clears thumbPath explicitly', () {
    final Recording item = Recording(
      id: 'vid-2',
      filePath: '/tmp/vid-2.mp4',
      createdAt: DateTime.utc(2026, 7, 30, 10),
      durationMs: 12000,
      status: RecordingStatus.completed,
      thumbPath: '/tmp/vid-2.thumb.jpg',
    );

    // Survives an unrelated transition — the poster is derived once and kept.
    expect(
      item.copyWith(status: RecordingStatus.failed).thumbPath,
      '/tmp/vid-2.thumb.jpg',
    );
    expect(item.copyWith(clearThumbPath: true).thumbPath, isNull);
  });

  test('copyWith clears category and summary explicitly', () {
    final Recording item = Recording(
      id: 'id-2',
      filePath: '/tmp/id-2.m4a',
      createdAt: DateTime.utc(2026, 7, 30, 10),
      durationMs: 0,
      status: RecordingStatus.completed,
      category: CaptureCategory.task,
      summary: 'coś',
      tags: const <String>['a'],
    );

    final Recording cleared = item.copyWith(
      clearCategory: true,
      clearSummary: true,
    );

    expect(cleared.category, isNull);
    expect(cleared.summary, isNull);
    // Tags are not cleared by those flags — they have their own replacement.
    expect(cleared.tags, <String>['a']);
  });

  group('proposedAction', () {
    Recording base({
      ProposedAction? action,
      String? reason,
      ProposedConfidence? confidence,
    }) => Recording(
      id: 'pa',
      filePath: '/tmp/pa.m4a',
      createdAt: DateTime.utc(2026, 12, 1),
      durationMs: 1,
      status: RecordingStatus.completed,
      proposedAction: action,
      proposedActionReason: reason,
      proposedActionConfidence: confidence,
    );

    Recording fromExtra(Map<String, dynamic> extra) =>
        Recording.fromJson(<String, dynamic>{...base().toJson(), ...extra});

    test('round-trips action, reason and confidence', () {
      final Recording original = base(
        action: ProposedAction.vaultNote,
        reason: 'Durable reference material',
        confidence: ProposedConfidence.high,
      );
      final Map<String, dynamic> json = original.toJson();
      expect(json['proposedAction'], 'vaultNote');
      expect(json['proposedActionReason'], 'Durable reference material');
      expect(json['proposedActionConfidence'], 'high');
      final Recording restored = Recording.fromJson(json);
      expect(restored.proposedAction, ProposedAction.vaultNote);
      expect(restored.proposedActionReason, 'Durable reference material');
      expect(restored.proposedActionConfidence, ProposedConfidence.high);
    });

    test('legacy JSON reads as never proposed', () {
      final Recording restored = Recording.fromJson(base().toJson());
      expect(restored.proposedAction, isNull);
      expect(restored.proposedActionReason, isNull);
      expect(restored.proposedActionConfidence, isNull);
    });

    test('an unknown name from a newer build reads as review', () {
      expect(
        fromExtra(<String, dynamic>{'proposedAction': 'teleport'})
            .proposedAction,
        ProposedAction.review,
      );
    });

    test('a non-string action reads as never proposed, reason dropped', () {
      for (final Object? bad in <Object?>[5, true, null, <String>['file']]) {
        final Recording r = fromExtra(<String, dynamic>{
          'proposedAction': bad,
          'proposedActionReason': 'orphan',
          'proposedActionConfidence': 'high',
        });
        expect(r.proposedAction, isNull, reason: '$bad');
        expect(r.proposedActionReason, isNull, reason: '$bad');
        expect(r.proposedActionConfidence, isNull, reason: '$bad');
      }
    });

    test('a long reason is clamped to 200 characters with the ellipsis', () {
      final Recording r = fromExtra(<String, dynamic>{
        'proposedAction': 'file',
        'proposedActionReason': 'x' * 500,
      });
      expect(r.proposedActionReason, isNotNull);
      expect(r.proposedActionReason!.length, lessThanOrEqualTo(200));
      expect(r.proposedActionReason, endsWith('\u2026'));
    });

    test('a blank reason is dropped', () {
      final Recording r = fromExtra(<String, dynamic>{
        'proposedAction': 'file',
        'proposedActionReason': '   ',
      });
      expect(r.proposedAction, ProposedAction.file);
      expect(r.proposedActionReason, isNull);
    });

    test('a reason or confidence without an action is dropped', () {
      final Recording r = fromExtra(<String, dynamic>{
        'proposedActionReason': 'orphan',
        'proposedActionConfidence': 'high',
      });
      expect(r.proposedAction, isNull);
      expect(r.proposedActionReason, isNull);
      expect(r.proposedActionConfidence, isNull);
    });

    test('an unknown confidence reads as null, the action stays', () {
      final Recording r = fromExtra(<String, dynamic>{
        'proposedAction': 'agent',
        'proposedActionConfidence': 'certain',
      });
      expect(r.proposedAction, ProposedAction.agent);
      expect(r.proposedActionConfidence, isNull);
    });

    test('copyWith: a non-null action replaces reason and confidence', () {
      final Recording before = base(
        action: ProposedAction.file,
        reason: 'old',
        confidence: ProposedConfidence.high,
      );
      final Recording replaced = before.copyWith(
        proposedAction: ProposedAction.later,
      );
      expect(replaced.proposedAction, ProposedAction.later);
      expect(replaced.proposedActionReason, isNull);
      expect(replaced.proposedActionConfidence, isNull);
      final Recording full = before.copyWith(
        proposedAction: ProposedAction.agent,
        proposedActionReason: 'new',
        proposedActionConfidence: ProposedConfidence.low,
      );
      expect(full.proposedAction, ProposedAction.agent);
      expect(full.proposedActionReason, 'new');
      expect(full.proposedActionConfidence, ProposedConfidence.low);
    });

    test('copyWith without an action keeps all three', () {
      final Recording before = base(
        action: ProposedAction.file,
        reason: 'why',
        confidence: ProposedConfidence.medium,
      );
      final Recording after = before.copyWith(title: 't');
      expect(after.proposedAction, ProposedAction.file);
      expect(after.proposedActionReason, 'why');
      expect(after.proposedActionConfidence, ProposedConfidence.medium);
    });

    test('copyWith clearProposedAction wipes all three', () {
      final Recording cleared = base(
        action: ProposedAction.file,
        reason: 'why',
        confidence: ProposedConfidence.medium,
      ).copyWith(clearProposedAction: true);
      expect(cleared.proposedAction, isNull);
      expect(cleared.proposedActionReason, isNull);
      expect(cleared.proposedActionConfidence, isNull);
    });

    test('a resulting null action drops reason and confidence', () {
      final Recording r = base().copyWith(
        proposedActionReason: 'orphan',
        proposedActionConfidence: ProposedConfidence.high,
      );
      expect(r.proposedAction, isNull);
      expect(r.proposedActionReason, isNull);
      expect(r.proposedActionConfidence, isNull);
      final Map<String, dynamic> json = r.toJson();
      expect(json.containsKey('proposedActionReason'), isFalse);
      expect(json.containsKey('proposedActionConfidence'), isFalse);
    });

    test('absent keys keep toJson byte-identical', () {
      final Map<String, dynamic> json = base().toJson();
      expect(json.containsKey('proposedAction'), isFalse);
      expect(json.containsKey('proposedActionReason'), isFalse);
      expect(json.containsKey('proposedActionConfidence'), isFalse);
      expect(Recording.fromJson(json).toJson(), json);
    });

    test('fromJson(toJson()) is idempotent at the 200 bound', () {
      for (final int length in <int>[199, 200, 201, 500]) {
        final Recording once = fromExtra(<String, dynamic>{
          'proposedAction': 'file',
          'proposedActionReason': 'y' * length,
        });
        final Recording twice = Recording.fromJson(once.toJson());
        expect(
          twice.proposedActionReason,
          once.proposedActionReason,
          reason: '$length',
        );
        expect(twice.toJson(), once.toJson(), reason: '$length');
      }
      expect(
        fromExtra(<String, dynamic>{
          'proposedAction': 'file',
          'proposedActionReason': 'y' * 200,
        }).proposedActionReason,
        'y' * 200,
      );
    });
  });
}
