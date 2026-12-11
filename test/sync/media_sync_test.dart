import 'dart:convert';
import 'dart:io';

import 'package:augustyniak_capture/core/sync/cloud_sync_coordinator.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/logs/domain/log_event.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/sync/data/encrypted_media_store.dart';
import 'package:augustyniak_capture/features/sync/domain/e2ee_cipher.dart';
import 'package:augustyniak_capture/features/sync/domain/media_sync.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// In-memory bucket with the server's write-once rule.
class FakeMediaStore implements MediaObjectStore {
  final Map<String, List<int>> objects = <String, List<int>>{};

  @override
  Future<bool> exists(String key) async => objects.containsKey(key);

  @override
  Future<void> upload(String key, File source, {required String sha256}) async {
    if (objects.containsKey(key)) throw const MediaObjectExistsException();
    objects[key] = await source.readAsBytes();
  }

  /// Chunks handed to the consumer so far, to prove a refused read stopped.
  int pulled = 0;

  /// Throws after this many chunks, like a connection dropped mid-body.
  int? failAfterChunks;

  @override
  Stream<List<int>> download(String key, {required int maxBytes}) {
    final List<int> bytes = objects[key]!;
    final List<List<int>> chunks = <List<int>>[
      for (int i = 0; i < bytes.length; i += 4)
        bytes.sublist(i, i + 4 > bytes.length ? bytes.length : i + 4),
    ];
    return boundedObjectBytes(
      Stream<List<int>>.fromIterable(chunks).map((List<int> chunk) {
        if (pulled == failAfterChunks) throw StateError('connection reset');
        pulled++;
        return chunk;
      }),
      maxBytes: maxBytes,
    );
  }
}

String hashOf(List<int> bytes) => sha256.convert(bytes).toString();

void main() {
  late Directory dir;
  late FakeMediaStore store;
  const List<int> audio = <int>[1, 2, 3, 4];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('media_sync_test');
    store = FakeMediaStore();
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  MediaSyncJob job(String name, {String? hash, int sizeBytes = 0}) =>
      MediaSyncJob(
        key: 'captures/r1/$name',
        localPath: p.join(dir.path, name),
        contentHash: hash,
        sizeBytes: sizeBytes,
      );

  test('uploads a local source the store lacks, once', () async {
    await File(p.join(dir.path, 'r1.m4a')).writeAsBytes(audio);
    final MediaSyncService real = MediaSyncService(store: store);

    final MediaSyncResult first = await real.sync(<MediaSyncJob>[
      job('r1.m4a', hash: hashOf(audio)),
    ], downloadRoot: dir.path);
    final MediaSyncResult second = await real.sync(<MediaSyncJob>[
      job('r1.m4a', hash: hashOf(audio)),
    ], downloadRoot: dir.path);

    expect(first.uploaded, 1);
    expect(second.uploaded, 0);
    expect(second.unchanged, 1);
    expect(store.objects['captures/r1/r1.m4a'], audio);
  });

  test('a local source that does not match its row is held back', () async {
    await File(p.join(dir.path, 'r1.m4a')).writeAsBytes(audio);

    final MediaSyncResult unhashed = await MediaSyncService(
      store: store,
    ).sync(<MediaSyncJob>[job('r1.m4a')], downloadRoot: dir.path);
    final MediaSyncResult stale = await MediaSyncService(store: store).sync(
      <MediaSyncJob>[
        job('r1.m4a', hash: hashOf(<int>[1])),
      ],
      downloadRoot: dir.path,
    );

    expect(unhashed.waiting, 1);
    expect(stale.waiting, 1);
    expect(store.objects, isEmpty, reason: 'the bucket is write-once');
  });


  group('a rate-limited transfer', () {
    late List<Duration> delays;
    Future<void> record(Duration d) async => delays.add(d);
    setUp(() => delays = <Duration>[]);

    MediaSyncService service(MediaObjectStore s) =>
        MediaSyncService(store: s, delay: record);

    test('backs off and succeeds within the same run', () async {
      await File(p.join(dir.path, 'r1.m4a')).writeAsBytes(audio);
      final _RateLimitedStore limited = _RateLimitedStore(store, times: 2);

      final MediaSyncResult result = await service(limited).sync(
        <MediaSyncJob>[job('r1.m4a', hash: hashOf(audio))],
        downloadRoot: dir.path,
      );

      expect(result.uploaded, 1);
      expect(result.success, isTrue);
      expect(delays, <Duration>[
        const Duration(seconds: 1),
        const Duration(seconds: 2),
      ]);
    });

    test('honours Retry-After, capped', () async {
      await File(p.join(dir.path, 'r1.m4a')).writeAsBytes(audio);
      final _RateLimitedStore limited = _RateLimitedStore(
        store,
        times: 1,
        retryAfter: const Duration(hours: 1),
      );

      await service(limited).sync(<MediaSyncJob>[
        job('r1.m4a', hash: hashOf(audio)),
      ], downloadRoot: dir.path);

      expect(delays, <Duration>[MediaSyncService.maxBackoff]);
    });

    test('a download that was limited still lands only on a hash match',
        () async {
      store.objects['captures/r1/r1.m4a'] = audio;
      final _RateLimitedStore limited = _RateLimitedStore(store, times: 1);

      final MediaSyncResult result = await service(limited).sync(
        <MediaSyncJob>[job('r1.m4a', hash: hashOf(audio))],
        downloadRoot: dir.path,
      );

      expect(result.downloaded, 1);
      expect(await File(p.join(dir.path, 'r1.m4a')).readAsBytes(), audio);
    });

    test('gives up after a bounded number of attempts and says so', () async {
      await File(p.join(dir.path, 'r1.m4a')).writeAsBytes(audio);
      await File(p.join(dir.path, 'r2.m4a')).writeAsBytes(audio);
      final _RateLimitedStore limited = _RateLimitedStore(store, times: 1000);

      final MediaSyncResult result = await service(limited).sync(
        <MediaSyncJob>[
          job('r1.m4a', hash: hashOf(audio)),
          job('r2.m4a', hash: hashOf(audio)),
        ],
        downloadRoot: dir.path,
      );

      expect(result.rateLimited, 2);
      expect(result.failed, 0);
      expect(result.success, isFalse);
      expect(result.failureReason, contains('2 transfers rate limited'));
      expect(result.failureReason, isNot(contains('StorageException')));
      expect(limited.calls, 2 * MediaSyncService.maxAttempts);
      expect(delays.length, 2 * (MediaSyncService.maxAttempts - 1));
    });

    test('any other error is not retried', () async {
      await File(p.join(dir.path, 'r1.m4a')).writeAsBytes(audio);
      final _FailingFirstStore failing = _FailingFirstStore(store);

      final MediaSyncResult result = await service(failing).sync(
        <MediaSyncJob>[job('r1.m4a', hash: hashOf(audio))],
        downloadRoot: dir.path,
      );

      expect(result.failed, 1);
      expect(result.rateLimited, 0);
      expect(delays, isEmpty);
    });
  });

  test('one failing transfer is counted and the pass goes on', () async {
    store.objects['captures/r1/r2.m4a'] = audio;
    final _FailingFirstStore failing = _FailingFirstStore(store);

    final MediaSyncResult result = await MediaSyncService(store: failing).sync(
      <MediaSyncJob>[
        job('r1.m4a', hash: hashOf(audio)),
        job('r2.m4a', hash: hashOf(audio)),
      ],
      downloadRoot: dir.path,
    );

    expect(result.failed, 1);
    expect(result.downloaded, 1);
    expect(result.success, isFalse);
    expect(result.failureReason, contains('1 transfer failed'));
  });

  test(
    'a failed transfer is logged with its object key and recording id',
    () async {
      final _RecordingLog log = _RecordingLog();
      final _RefusingStore refusing = _RefusingStore();
      refusing.objects['captures/r1/r1.m4a'] = audio;

      await MediaSyncService(store: refusing, log: log).sync(<MediaSyncJob>[
        job('r1.m4a', hash: hashOf(audio)),
      ], downloadRoot: dir.path);

      expect(log.lines, hasLength(1));
      expect(log.lines.single.$1, LogLevel.warn);
      expect(log.lines.single.$2, contains('captures/r1/r1.m4a'));
      expect(log.lines.single.$2, contains('E2eeDecryptionException'));
      expect(log.lines.single.$3, 'r1');
    },
  );

  test('a plaintext-era object lands when it hashes to the row', () async {
    final _SealedOnlyStore sealed = _SealedOnlyStore();
    sealed.objects['captures/r1/r1.m4a'] = audio;
    final _RecordingLog log = _RecordingLog();

    final MediaSyncResult result =
        await MediaSyncService(
          store: sealed,
          log: log,
          mayReadPlaintext: (_) => PlaintextRead.always,
        ).sync(<MediaSyncJob>[
          job('r1.m4a', hash: hashOf(audio)),
        ], downloadRoot: dir.path);

    expect(result.downloaded, 1);
    expect(result.failed, 0);
    expect(await File(p.join(dir.path, 'r1.m4a')).readAsBytes(), audio);
    expect(log.lines.single.$1, LogLevel.warn);
    expect(log.lines.single.$2, contains('not sealed'));
    expect(log.lines.single.$3, 'r1');
  });

  test(
    'an unsealable object that does not hash to the row is rejected',
    () async {
      final _SealedOnlyStore sealed = _SealedOnlyStore();
      sealed.objects['captures/r1/r1.m4a'] = <int>[9, 9, 9, 9];

      final MediaSyncResult result =
          await MediaSyncService(
            store: sealed,
            mayReadPlaintext: (_) => PlaintextRead.always,
          ).sync(<MediaSyncJob>[
            job('r1.m4a', hash: hashOf(audio)),
          ], downloadRoot: dir.path);

      expect(result.rejected, 1);
      expect(result.downloaded, 0);
      expect(File(p.join(dir.path, 'r1.m4a')).existsSync(), isFalse);
    },
  );

  test('a store without a raw read keeps failing, as before', () async {
    final _RefusingStore refusing = _RefusingStore();
    refusing.objects['captures/r1/r1.m4a'] = audio;

    final MediaSyncResult result = await MediaSyncService(store: refusing).sync(
      <MediaSyncJob>[job('r1.m4a', hash: hashOf(audio))],
      downloadRoot: dir.path,
    );

    expect(result.failed, 1);
    expect(File(p.join(dir.path, 'r1.m4a')).existsSync(), isFalse);
  });

  test(
    'an unknown recording is never read raw, even at the row size and hash',
    () async {
      final _SealedOnlyStore sealed = _SealedOnlyStore();
      sealed.objects['captures/r1/r1.m4a'] = audio;
      final _RecordingLog log = _RecordingLog();

      final MediaSyncResult unwired =
          await MediaSyncService(store: sealed, log: log).sync(<MediaSyncJob>[
            job('r1.m4a', hash: hashOf(audio), sizeBytes: audio.length),
          ], downloadRoot: dir.path);
      final MediaSyncResult refused =
          await MediaSyncService(
            store: sealed,
            mayReadPlaintext: (_) => PlaintextRead.never,
          ).sync(<MediaSyncJob>[
            job('r1.m4a', hash: hashOf(audio), sizeBytes: audio.length),
          ], downloadRoot: dir.path);

      expect(unwired.failed, 1);
      expect(refused.failed, 1);
      expect(File(p.join(dir.path, 'r1.m4a')).existsSync(), isFalse);
      expect(log.lines.first.$2, contains('is not read raw'));
    },
  );

  test(
    'with the real encrypted store: raw lands, foreign ciphertext does not',
    () async {
      final E2eeKeyDerivation kdf = E2eeKeyDerivation(iterations: 1000);
      final E2eeCipher mine = E2eeCipher(
        key: await kdf.deriveKey(passphrase: 'mine', salt: kdf.generateSalt()),
      );
      final E2eeCipher theirs = E2eeCipher(
        key: await kdf.deriveKey(
          passphrase: 'theirs',
          salt: kdf.generateSalt(),
        ),
      );
      final FakeMediaStore bucket = FakeMediaStore();
      bucket.objects['captures/r1/raw.m4a'] = audio;
      bucket.objects['captures/r1/foreign.m4a'] = await theirs.sealBytes(
        audio,
        aad: utf8.encode('o\ncaptures/r1/foreign.m4a'),
      );
      final MediaSyncService service = MediaSyncService(
        store: EncryptedMediaStore(inner: bucket, cipher: mine, ownerId: 'o'),
        mayReadPlaintext: (_) => PlaintextRead.always,
      );

      final MediaSyncResult result = await service.sync(<MediaSyncJob>[
        job('raw.m4a', hash: hashOf(audio)),
        job('foreign.m4a', hash: hashOf(audio), sizeBytes: audio.length),
      ], downloadRoot: dir.path);

      expect(result.downloaded, 1);
      expect(result.rejected, 1);
      expect(File(p.join(dir.path, 'raw.m4a')).readAsBytesSync(), audio);
      expect(File(p.join(dir.path, 'foreign.m4a')).existsSync(), isFalse);
    },
  );

  group('a plaintext-era object behind a sealed row (#527)', () {
    MediaSyncService sealedRow(MediaObjectStore s, {LogSink? log}) =>
        MediaSyncService(
          store: s,
          log: log ?? const NoopLogSink(),
          mayReadPlaintext: (_) => PlaintextRead.ifSizeMatches,
        );

    test('lands when it is exactly the row size and hashes to it', () async {
      final _SealedOnlyStore sealed = _SealedOnlyStore();
      sealed.objects['captures/r1/r1.m4a'] = audio;
      final _RecordingLog log = _RecordingLog();

      final MediaSyncResult result = await sealedRow(sealed, log: log).sync(
        <MediaSyncJob>[
          job('r1.m4a', hash: hashOf(audio), sizeBytes: audio.length),
        ],
        downloadRoot: dir.path,
      );

      expect(result.downloaded, 1);
      expect(await File(p.join(dir.path, 'r1.m4a')).readAsBytes(), audio);
      expect(log.lines.single.$1, LogLevel.warn);
      expect(log.lines.single.$2, contains('captures/r1/r1.m4a'));
      expect(log.lines.single.$2, contains('row size'));
      expect(log.lines.single.$3, 'r1');
    });

    test(
      'is rejected when shorter than the row, even on a hash match',
      () async {
        const List<int> short = <int>[1, 2, 3];
        final _SealedOnlyStore sealed = _SealedOnlyStore();
        sealed.objects['captures/r1/r1.m4a'] = short;

        final MediaSyncResult result = await sealedRow(sealed).sync(
          <MediaSyncJob>[job('r1.m4a', hash: hashOf(short), sizeBytes: 4)],
          downloadRoot: dir.path,
        );

        expect(result.rejected, 1);
        expect(result.downloaded, 0);
        expect(File(p.join(dir.path, 'r1.m4a')).existsSync(), isFalse);
        expect(dir.listSync(), isEmpty, reason: 'no .part left behind');
      },
    );

    test('a row without sizeBytes is still never read raw', () async {
      final _SealedOnlyStore sealed = _SealedOnlyStore();
      sealed.objects['captures/r1/r1.m4a'] = audio;
      final _RecordingLog log = _RecordingLog();

      final MediaSyncResult result = await sealedRow(sealed, log: log).sync(
        <MediaSyncJob>[job('r1.m4a', hash: hashOf(audio))],
        downloadRoot: dir.path,
      );

      expect(result.failed, 1);
      expect(File(p.join(dir.path, 'r1.m4a')).existsSync(), isFalse);
      expect(log.lines.first.$2, contains('is not read raw'));
    });

    test('never deletes, rewrites or uploads the object', () async {
      final _SealedOnlyStore sealed = _SealedOnlyStore();
      sealed.objects['captures/r1/ok.m4a'] = List<int>.of(audio);
      sealed.objects['captures/r1/short.m4a'] = <int>[1, 2, 3];

      await sealedRow(sealed).sync(<MediaSyncJob>[
        job('ok.m4a', hash: hashOf(audio), sizeBytes: audio.length),
        job('short.m4a', hash: hashOf(<int>[1, 2, 3]), sizeBytes: 4),
      ], downloadRoot: dir.path);

      expect(
        sealed.objects.keys,
        unorderedEquals(<String>[
          'captures/r1/ok.m4a',
          'captures/r1/short.m4a',
        ]),
      );
      expect(sealed.objects['captures/r1/ok.m4a'], audio);
      expect(sealed.objects['captures/r1/short.m4a'], <int>[1, 2, 3]);
    });

    test(
      'with the real encrypted store: raw lands, foreign ciphertext does not',
      () async {
        final E2eeKeyDerivation kdf = E2eeKeyDerivation(iterations: 1000);
        final E2eeCipher mine = E2eeCipher(
          key: await kdf.deriveKey(
            passphrase: 'mine',
            salt: kdf.generateSalt(),
          ),
        );
        final E2eeCipher theirs = E2eeCipher(
          key: await kdf.deriveKey(
            passphrase: 'theirs',
            salt: kdf.generateSalt(),
          ),
        );
        final FakeMediaStore bucket = FakeMediaStore();
        bucket.objects['captures/r1/raw.m4a'] = audio;
        bucket.objects['captures/r1/foreign.m4a'] = await theirs.sealBytes(
          audio,
          aad: utf8.encode('o\ncaptures/r1/foreign.m4a'),
        );

        final MediaSyncResult result =
            await sealedRow(
              EncryptedMediaStore(inner: bucket, cipher: mine, ownerId: 'o'),
            ).sync(<MediaSyncJob>[
              job('raw.m4a', hash: hashOf(audio), sizeBytes: audio.length),
              job('foreign.m4a', hash: hashOf(audio), sizeBytes: audio.length),
            ], downloadRoot: dir.path);

        expect(result.downloaded, 1);
        expect(result.rejected, 1);
        expect(File(p.join(dir.path, 'raw.m4a')).readAsBytesSync(), audio);
        expect(File(p.join(dir.path, 'foreign.m4a')).existsSync(), isFalse);
      },
    );
  });

  test('a download no longer wanted is not renamed into place', () async {
    store.objects['captures/r1/r1.m4a'] = audio;

    final MediaSyncResult result =
        await MediaSyncService(store: store, stillWanted: (_) => false).sync(
          <MediaSyncJob>[job('r1.m4a', hash: hashOf(audio))],
          downloadRoot: dir.path,
        );

    expect(result.downloaded, 0);
    expect(dir.listSync(), isEmpty, reason: 'no source and no .part');
  });

  test('a delete that lands during the rename removes the new file', () async {
    store.objects['captures/r1/r1.m4a'] = audio;
    int asked = 0;

    final MediaSyncResult result =
        await MediaSyncService(
          store: store,
          stillWanted: (_) => asked++ == 0,
        ).sync(<MediaSyncJob>[
          job('r1.m4a', hash: hashOf(audio)),
        ], downloadRoot: dir.path);

    expect(asked, 2);
    expect(result.downloaded, 0);
    expect(dir.listSync(), isEmpty);
  });

  test('downloads a missing source only when it matches contentHash', () async {
    store.objects['captures/r1/r1.m4a'] = audio;

    final MediaSyncResult result = await MediaSyncService(store: store).sync(
      <MediaSyncJob>[job('r1.m4a', hash: hashOf(audio))],
      downloadRoot: dir.path,
    );

    expect(result.downloaded, 1);
    expect(result.success, isTrue);
    expect(await File(p.join(dir.path, 'r1.m4a')).readAsBytes(), audio);
    expect(dir.listSync(), hasLength(1), reason: 'no .part left behind');
  });

  test('an object larger than the row says is rejected unread', () async {
    final List<int> big = List<int>.generate(64, (int i) => i);
    store.objects['captures/r1/r1.m4a'] = big;

    final MediaSyncResult result = await MediaSyncService(store: store).sync(
      <MediaSyncJob>[job('r1.m4a', hash: hashOf(big), sizeBytes: 8)],
      downloadRoot: dir.path,
    );

    expect(result.rejected, 1);
    expect(result.failed, 0);
    expect(store.pulled, lessThan(16), reason: 'the read stopped early');
    expect(dir.listSync(), isEmpty, reason: 'no source and no .part');
  });

  test('a download is hashed as it streams and lands on a match', () async {
    final List<int> body = List<int>.generate(21, (int i) => i);
    store.objects['captures/r1/r1.m4a'] = body;

    final MediaSyncResult result = await MediaSyncService(store: store).sync(
      <MediaSyncJob>[job('r1.m4a', hash: hashOf(body), sizeBytes: 21)],
      downloadRoot: dir.path,
    );

    expect(result.downloaded, 1);
    expect(await File(p.join(dir.path, 'r1.m4a')).readAsBytes(), body);
    expect(dir.listSync(), hasLength(1), reason: 'no .part left behind');
  });

  test('a row without sizeBytes falls back to the hard ceiling', () async {
    store.objects['captures/r1/r1.m4a'] = audio;

    final MediaSyncResult result = await MediaSyncService(store: store).sync(
      <MediaSyncJob>[job('r1.m4a', hash: hashOf(audio))],
      downloadRoot: dir.path,
    );

    expect(result.downloaded, 1);
    expect(MediaSyncService.fallbackDownloadCeilingBytes, 2 << 30);
  });

  test('a body that dies mid-stream fails and leaves no .part', () async {
    final List<int> body = List<int>.generate(32, (int i) => i);
    store.objects['captures/r1/r1.m4a'] = body;
    store.failAfterChunks = 2;

    final MediaSyncResult result = await MediaSyncService(store: store).sync(
      <MediaSyncJob>[job('r1.m4a', hash: hashOf(body), sizeBytes: 32)],
      downloadRoot: dir.path,
    );

    expect(result.failed, 1);
    expect(result.rejected, 0);
    expect(dir.listSync(), isEmpty);
  });

  test('a hash mismatch writes nothing and fails the run', () async {
    store.objects['captures/r1/r1.m4a'] = audio;

    final MediaSyncResult result = await MediaSyncService(store: store).sync(
      <MediaSyncJob>[
        job('r1.m4a', hash: hashOf(<int>[9])),
      ],
      downloadRoot: dir.path,
    );

    expect(result.rejected, 1);
    expect(result.success, isFalse);
    expect(dir.listSync(), isEmpty);
  });

  test(
    'an empty download is rejected even when the hash is of nothing',
    () async {
      store.objects['captures/r1/r1.m4a'] = <int>[];

      final MediaSyncResult result = await MediaSyncService(store: store).sync(
        <MediaSyncJob>[job('r1.m4a', hash: hashOf(<int>[]))],
        downloadRoot: dir.path,
      );

      expect(result.rejected, 1);
      expect(dir.listSync(), isEmpty);
    },
  );

  test('a path outside the download root is never written', () async {
    final Directory outside = await Directory.systemTemp.createTemp('outside');
    addTearDown(() => outside.delete(recursive: true));
    store.objects['captures/r1/r1.m4a'] = audio;

    final MediaSyncResult result = await MediaSyncService(store: store)
        .sync(<MediaSyncJob>[
          MediaSyncJob(
            key: 'captures/r1/r1.m4a',
            localPath: p.join(outside.path, 'r1.m4a'),
            contentHash: hashOf(audio),
          ),
        ], downloadRoot: dir.path);

    expect(result.unverifiable, 1);
    expect(outside.listSync(), isEmpty);
  });

  test('no contentHash is never downloaded', () async {
    store.objects['captures/r1/r1.m4a'] = audio;

    final MediaSyncResult result = await MediaSyncService(
      store: store,
    ).sync(<MediaSyncJob>[job('r1.m4a')], downloadRoot: dir.path);

    expect(result.unverifiable, 1);
    expect(result.downloaded, 0);
    expect(dir.listSync(), isEmpty);
  });

  test('media not uploaded yet is waiting, not a failure', () async {
    final MediaSyncResult result = await MediaSyncService(store: store).sync(
      <MediaSyncJob>[job('r1.m4a', hash: hashOf(audio))],
      downloadRoot: dir.path,
    );

    expect(result.waiting, 1);
    expect(result.success, isTrue);
  });

  test('a store failure ends the run with a reason', () async {
    final MediaSyncResult result =
        await const MediaSyncService(store: DisabledMediaObjectStore()).sync(
          <MediaSyncJob>[job('r1.m4a', hash: hashOf(audio))],
          downloadRoot: dir.path,
        );

    expect(result.success, isFalse);
    expect(result.failed, 1);
    expect(result.failureReason, contains('StateError'));
  });

  group('an object that cannot be decrypted is quarantined (#528)', () {
    late _KeyedStore keyed;
    late _MemoryQuarantine quarantine;

    setUp(() {
      keyed = _KeyedStore();
      keyed.objects['captures/r1/r1.m4a'] = audio;
      quarantine = _MemoryQuarantine();
    });

    MediaSyncService service({
      MediaObjectStore? store,
      PlaintextRead read = PlaintextRead.never,
    }) => MediaSyncService(
      store: store ?? keyed,
      quarantine: quarantine,
      mayReadPlaintext: (_) => read,
    );

    Future<MediaSyncResult> run({
      MediaObjectStore? store,
      PlaintextRead read = PlaintextRead.never,
      String? hash,
    }) => service(store: store, read: read).sync(<MediaSyncJob>[
      job('r1.m4a', hash: hash ?? hashOf(audio), sizeBytes: audio.length),
    ], downloadRoot: dir.path);

    test('is attempted once, then skipped and counted apart', () async {
      final MediaSyncResult first = await run();
      final MediaSyncResult second = await run();
      final MediaSyncResult third = await run();

      expect(first.failed, 1);
      expect(first.quarantined, 0);
      expect(keyed.downloads, 1);
      expect(second.failed, 0);
      expect(second.quarantined, 1);
      expect(third.quarantined, 1);
      expect(keyed.downloads, 1, reason: 'never downloaded again');
      expect(second.success, isTrue);
      expect(second.failureReason, isNull);
    });

    test('a raw read that does not hash to the row is quarantined', () async {
      keyed.objects['captures/r1/r1.m4a'] = <int>[9, 9, 9, 9];

      final MediaSyncResult first = await run(read: PlaintextRead.always);
      final MediaSyncResult second = await run(read: PlaintextRead.always);

      expect(first.rejected, 1);
      expect(second.quarantined, 1);
      expect(keyed.downloads, 1);
    });

    test('a key change clears it', () async {
      await run();
      keyed.fingerprint = 'k2';
      final MediaSyncResult again = await run();

      expect(again.quarantined, 0);
      expect(again.failed, 1);
      expect(keyed.downloads, 2);
    });

    test('a new contentHash for the row clears it', () async {
      await run();
      final MediaSyncResult again = await run(hash: hashOf(<int>[7]));

      expect(again.quarantined, 0);
      expect(keyed.downloads, 2);
    });

    test('a manual reset clears it', () async {
      await run();
      expect(quarantine.clear(), 1);
      final MediaSyncResult again = await run();

      expect(again.quarantined, 0);
      expect(keyed.downloads, 2);
    });

    test('a raw read that lands is not quarantined', () async {
      final MediaSyncResult result = await run(read: PlaintextRead.always);

      expect(result.downloaded, 1);
      expect(quarantine.entries, isEmpty);
    });

    test(
      'a raw read that lands forgets a stale entry for the object',
      () async {
        quarantine.entries['captures/r1/r1.m4a'] = (hashOf(audio), 'old-key');

        final MediaSyncResult result = await run(read: PlaintextRead.always);

        expect(result.downloaded, 1);
        expect(quarantine.entries, isEmpty);
      },
    );

    test('never holds back an upload', () async {
      quarantine.entries['captures/r1/r1.m4a'] = (hashOf(audio), 'k1');
      keyed.objects.remove('captures/r1/r1.m4a');
      await File(p.join(dir.path, 'r1.m4a')).writeAsBytes(audio);

      final MediaSyncResult uploaded = await run();
      final MediaSyncResult present = await run();

      expect(uploaded.uploaded, 1);
      expect(uploaded.quarantined, 0);
      expect(present.unchanged, 1);
      expect(present.quarantined, 0);
    });

    test('a raw read that dies mid-stream is not quarantined', () async {
      keyed.failAfterChunks = 0;

      final MediaSyncResult result = await run(read: PlaintextRead.always);

      expect(result.failed, 1);
      expect(quarantine.entries, isEmpty);
    });

    test('a download still rate limited is not quarantined', () async {
      final MediaSyncResult result =
          await MediaSyncService(
            store: _RateLimitedKeyedStore(),
            quarantine: quarantine,
            delay: (_) async {},
          ).sync(<MediaSyncJob>[
            job('r1.m4a', hash: hashOf(audio), sizeBytes: audio.length),
          ], downloadRoot: dir.path);

      expect(result.rateLimited, 1);
      expect(quarantine.entries, isEmpty);
    });

    test('a store with no key fingerprint never quarantines', () async {
      final _SealedOnlyStore unkeyed = _SealedOnlyStore();
      unkeyed.objects['captures/r1/r1.m4a'] = audio;

      await run(store: unkeyed);
      final MediaSyncResult second = await run(store: unkeyed);

      expect(second.failed, 1);
      expect(quarantine.entries, isEmpty);
    });

    test('a quarantine that throws never costs a transfer', () async {
      quarantine.throwing = true;

      final MediaSyncResult first = await run();
      final MediaSyncResult second = await run(read: PlaintextRead.always);

      expect(first.failed, 1);
      expect(second.downloaded, 1);
    });

    test('never deletes, rewrites or uploads the object', () async {
      await run();
      await run();

      expect(keyed.objects.keys, <String>['captures/r1/r1.m4a']);
      expect(keyed.objects['captures/r1/r1.m4a'], audio);
      expect(keyed.uploads, 0);
    });

    test('the Storage line names quarantined objects apart from failed', () {
      final CloudSyncReport report = CloudSyncReport(
        completedAt: DateTime.utc(2026, 12, 11),
        media: const MediaSyncResult(downloaded: 2, quarantined: 1),
      );

      expect(report.success, isTrue);
      expect(report.message, contains('1 quarantined'));
      expect(report.message, isNot(contains('failed')));
    });
  });

  group('MediaSyncJob.forRecordings', () {
    Recording rec(String id, String filePath) => Recording(
      id: id,
      filePath: filePath,
      createdAt: DateTime.utc(2026, 9, 23),
      durationMs: 1,
      status: RecordingStatus.completed,
      type: CaptureType.audioRecording,
      contentHash: hashOf(audio),
      sizeBytes: 7,
    );

    test('keys by recording id and file name, carrying the hash', () {
      final List<MediaSyncJob> jobs = MediaSyncJob.forRecordings(<Recording>[
        rec('r1', p.join(dir.path, 'r1.m4a')),
      ]);

      expect(jobs.single.key, 'captures/r1/r1.m4a');
      expect(jobs.single.contentHash, hashOf(audio));
      expect(jobs.single.sizeBytes, 7);
    });

    test('skips bare names and unsafe ids', () {
      final List<MediaSyncJob> jobs = MediaSyncJob.forRecordings(<Recording>[
        rec('r1', 'r1.m4a'),
        rec('../x', p.join(dir.path, 'x.m4a')),
      ]);

      expect(jobs, isEmpty);
    });
  });
}

/// Throws on the first `exists` call only, like one object the server
/// refuses in the middle of a pass.
class _FailingFirstStore implements MediaObjectStore {
  _FailingFirstStore(this.inner);

  final MediaObjectStore inner;
  bool _thrown = false;

  @override
  Future<bool> exists(String key) async {
    if (!_thrown) {
      _thrown = true;
      throw StateError('refused');
    }
    return inner.exists(key);
  }

  @override
  Future<void> upload(String key, File source, {required String sha256}) =>
      inner.upload(key, source, sha256: sha256);

  @override
  Stream<List<int>> download(String key, {required int maxBytes}) =>
      inner.download(key, maxBytes: maxBytes);
}

/// What `EncryptedMediaStore` is to the sync loop: it refuses an object that
/// is not a sealed envelope, but can hand the raw bytes over on request.
class _SealedOnlyStore extends FakeMediaStore
    implements PlaintextFallbackMediaStore {
  @override
  Stream<List<int>> download(String key, {required int maxBytes}) =>
      Stream<List<int>>.error(
        const E2eeDecryptionException('Authentication failed'),
      );

  @override
  Stream<List<int>> downloadUnsealed(String key, {required int maxBytes}) =>
      super.download(key, maxBytes: maxBytes);
}

/// Refuses every download and offers no raw read.
class _RefusingStore extends FakeMediaStore {
  @override
  Stream<List<int>> download(String key, {required int maxBytes}) =>
      Stream<List<int>>.error(
        const E2eeDecryptionException('Authentication failed'),
      );
}

class _RecordingLog implements LogSink {
  final List<(LogLevel, String, String?)> lines =
      <(LogLevel, String, String?)>[];

  @override
  void log(
    String message, {
    LogLevel level = LogLevel.info,
    String? recordingId,
  }) => lines.add((level, message, recordingId));
}

/// Answers 429 on `exists` for the first [times] calls, then delegates.
class _RateLimitedStore implements MediaObjectStore {
  _RateLimitedStore(this.inner, {required this.times, this.retryAfter});

  final MediaObjectStore inner;
  final int times;
  final Duration? retryAfter;
  int calls = 0;

  @override
  Future<bool> exists(String key) async {
    if (calls++ < times) {
      throw MediaRateLimitedException(retryAfter: retryAfter);
    }
    return inner.exists(key);
  }

  @override
  Future<void> upload(String key, File source, {required String sha256}) =>
      inner.upload(key, source, sha256: sha256);

  @override
  Stream<List<int>> download(String key, {required int maxBytes}) =>
      inner.download(key, maxBytes: maxBytes);
}

/// An encrypted store as the quarantine sees it: every sealed read fails, the
/// raw read hands the bytes over, and the key it opens with has a name.
class _KeyedStore extends FakeMediaStore
    implements PlaintextFallbackMediaStore, KeyedMediaStore {
  String fingerprint = 'k1';
  int downloads = 0;
  int uploads = 0;

  @override
  Future<void> upload(String key, File source, {required String sha256}) {
    uploads++;
    return super.upload(key, source, sha256: sha256);
  }

  @override
  Stream<List<int>> download(String key, {required int maxBytes}) {
    downloads++;
    return Stream<List<int>>.error(
      const E2eeDecryptionException('Authentication failed'),
    );
  }

  @override
  Stream<List<int>> downloadUnsealed(String key, {required int maxBytes}) =>
      super.download(key, maxBytes: maxBytes);

  @override
  Future<String> keyFingerprint() async => fingerprint;
}

/// A keyed store whose object exists but whose every download answers 429.
class _RateLimitedKeyedStore extends _KeyedStore {
  _RateLimitedKeyedStore() {
    objects['captures/r1/r1.m4a'] = <int>[1, 2, 3, 4];
  }

  @override
  Stream<List<int>> download(String key, {required int maxBytes}) {
    downloads++;
    return Stream<List<int>>.error(const MediaRateLimitedException());
  }
}

class _MemoryQuarantine implements MediaQuarantine {
  final Map<String, (String, String)> entries = <String, (String, String)>{};
  bool throwing = false;

  @override
  bool contains(
    String objectKey, {
    required String contentHash,
    required String keyFingerprint,
  }) {
    if (throwing) throw StateError('database is locked');
    return entries[objectKey] == (contentHash, keyFingerprint);
  }

  @override
  void add(
    String objectKey, {
    required String contentHash,
    required String keyFingerprint,
  }) {
    if (throwing) throw StateError('database is locked');
    entries[objectKey] = (contentHash, keyFingerprint);
  }

  @override
  void remove(String objectKey) {
    if (throwing) throw StateError('database is locked');
    entries.remove(objectKey);
  }

  @override
  int clear() {
    final int n = entries.length;
    entries.clear();
    return n;
  }
}
