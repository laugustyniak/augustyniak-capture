import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../core/sync/sync_path_policy.dart';
import '../../logs/domain/log_event.dart';
import '../../recordings/domain/capture_segment.dart';
import '../../recordings/domain/recording.dart';
import 'e2ee_cipher.dart';
import 'sync_snapshot.dart';

/// Private object storage for capture media, keyed relative to the signed-in
/// user — the store adds the owner prefix its access policy checks, so this
/// side never names a user.
abstract interface class MediaObjectStore {
  Future<bool> exists(String key);

  /// Never overwrites: an object already under [key] throws
  /// [MediaObjectExistsException].
  Future<void> upload(String key, File source, {required String sha256});

  /// Yields the object's bytes as they arrive and never more than [maxBytes]
  /// in total: an object past the ceiling errors with
  /// [MediaObjectTooLargeException] and is not read further.
  Stream<List<int>> download(String key, {required int maxBytes});
}

/// A store that refuses an object which is not in its own format (an E2EE
/// envelope) and can still hand that object over unopened.
///
/// For the one caller that checks every byte against a hash it already holds:
/// an object written before the account was enrolled is raw, and the
/// `contentHash` check proves it is the capture, so reading it unsealed adds
/// no trust. Nothing here ever writes plaintext.
abstract interface class PlaintextFallbackMediaStore
    implements MediaObjectStore {
  Stream<List<int>> downloadUnsealed(String key, {required int maxBytes});
}

/// A store that can name the key it opens objects with, for the
/// [MediaQuarantine] (#528): the same key always gives the same fingerprint,
/// another key a different one, and the fingerprint reveals nothing about
/// either. Never logged.
abstract interface class KeyedMediaStore implements MediaObjectStore {
  Future<String> keyFingerprint();
}

/// Objects this device could not decrypt, skipped by every later run until
/// one of the three clearing events (#528): another key (its fingerprint no
/// longer matches), a new `contentHash` for the row, or [clear] from Config.
/// Local only, never synced. It only ever skips a download: nothing here
/// deletes or rewrites an object.
abstract interface class MediaQuarantine {
  bool contains(
    String objectKey, {
    required String contentHash,
    required String keyFingerprint,
  });

  /// Replaces any entry for [objectKey].
  void add(
    String objectKey, {
    required String contentHash,
    required String keyFingerprint,
  });

  void remove(String objectKey);

  /// Forgets every entry; answers how many there were.
  int clear();
}

/// Whether an object that does not open as sealed may be read raw for one
/// job. The raw bytes still land only if they hash to the row's
/// `contentHash`.
enum PlaintextRead {
  /// Never: the failure to open stands.
  never,

  /// Only when the stored object is exactly the row's `sizeBytes` (#527). A
  /// sealed object is that size plus [E2eeCipher.envelopeOverheadBytes], so
  /// this tells a never-sealed object from one sealed under another key. It
  /// does not authenticate anything: `size_bytes` travels outside the
  /// envelope like `content_hash`.
  ifSizeMatches,

  /// Always.
  always,
}

/// The [MediaSyncService.mayReadPlaintext] rule over the `recordings`
/// bookkeeping, for a job whose key is `captures/<id>/<file>`: a recording
/// this device holds as plaintext (`sealed = 0`) answers
/// [PlaintextRead.always], a sealed one [PlaintextRead.ifSizeMatches], so an
/// object uploaded raw before enrollment is not refused for good once its
/// row is re-pushed sealed. An unknown id and any other key shape answer
/// [PlaintextRead.never].
PlaintextRead Function(MediaSyncJob job) plaintextReadGate(
  Map<String, SyncRowState> recordingRows,
) {
  return (MediaSyncJob job) {
    final List<String> parts = job.key.split('/');
    final SyncRowState? state = parts.length >= 3
        ? recordingRows[parts[1]]
        : null;
    if (state == null) return PlaintextRead.never;
    return state.sealed ? PlaintextRead.ifSizeMatches : PlaintextRead.always;
  };
}

/// A download crossed the ceiling it was given.
class MediaObjectTooLargeException implements Exception {
  const MediaObjectTooLargeException(this.maxBytes);

  final int maxBytes;

  @override
  String toString() => 'Media object exceeded the $maxBytes byte ceiling.';
}

/// Forwards [source] until the running total would cross [maxBytes], then
/// errors with [MediaObjectTooLargeException] and stops pulling.
Stream<List<int>> boundedObjectBytes(
  Stream<List<int>> source, {
  required int maxBytes,
}) async* {
  int received = 0;
  await for (final List<int> chunk in source) {
    received += chunk.length;
    if (received > maxBytes) throw MediaObjectTooLargeException(maxBytes);
    yield chunk;
  }
}

/// The seam's default: wiring never fails, use does.
class DisabledMediaObjectStore implements MediaObjectStore {
  const DisabledMediaObjectStore();

  Never _unavailable() => throw StateError('Media sync is not configured');

  @override
  Future<bool> exists(String key) async => _unavailable();

  @override
  Future<void> upload(
    String key,
    File source, {
    required String sha256,
  }) async => _unavailable();

  @override
  Stream<List<int>> download(String key, {required int maxBytes}) async* {
    _unavailable();
  }
}

class MediaObjectExistsException implements Exception {
  const MediaObjectExistsException();
}

/// The store could not be reached at all — every job after this one would
/// wait out the same failure, so it ends the pass rather than counting.
class MediaStoreUnreachableException implements Exception {
  const MediaStoreUnreachableException();
}

/// The store answered HTTP 429. The one failure a run waits out and retries:
/// the object is fine, the server only asked for a slower pace. [retryAfter]
/// is the server's `Retry-After` when the store could read one.
class MediaRateLimitedException implements Exception {
  const MediaRateLimitedException({this.retryAfter});

  final Duration? retryAfter;

  @override
  String toString() => 'Storage rate limit (HTTP 429)';
}

class MediaSyncResult {
  const MediaSyncResult({
    this.uploaded = 0,
    this.downloaded = 0,
    this.unchanged = 0,
    this.waiting = 0,
    this.unverifiable = 0,
    this.rejected = 0,
    this.failed = 0,
    this.rateLimited = 0,
    this.quarantined = 0,
    this.failureReason,
  });

  final int uploaded;
  final int downloaded;
  final int unchanged;

  /// Sources not ready to transfer, neither a failure: a pulled row whose
  /// media the capturing device has not uploaded yet, or a local source that
  /// does not hash to its row's `contentHash` yet (a take still being
  /// finalised, or one never hashed). The bucket is write-once, so uploading
  /// such a file would pin the wrong bytes for every other device.
  final int waiting;

  /// Pulled segments with no `contentHash` to check a download against, or
  /// whose path lies outside the download root (a row an older build
  /// persisted before paths were reduced to names). Never downloaded.
  final int unverifiable;

  /// Downloads whose bytes did not match the synced `contentHash`. Nothing
  /// is written for them.
  final int rejected;

  /// Transfers that threw. Each is counted and the pass moves on, so one
  /// object the server refuses never holds back every older capture.
  final int failed;

  /// Transfers still answered 429 after every attempt. Counted apart from
  /// [failed]: the object is fine and the next run is likely to move it.
  final int rateLimited;

  /// Downloads skipped because this device already failed to decrypt the
  /// object under the same key and `contentHash` (#528). Not a failure: the
  /// run that first met the object counted it as [failed] or [rejected].
  final int quarantined;
  final String? failureReason;

  bool get success =>
      failureReason == null &&
      rejected == 0 &&
      failed == 0 &&
      rateLimited == 0;
}

/// One segment source: where it lives on this device and what its bytes
/// must hash to.
class MediaSyncJob {
  const MediaSyncJob({
    required this.key,
    required this.localPath,
    required this.contentHash,
    this.sizeBytes = 0,
  });

  final String key;
  final String localPath;
  final String? contentHash;

  /// What the row says the object weighs; 0 when an older build synced it
  /// without. A download is refused once it crosses this.
  final int sizeBytes;

  /// Every segment of every recording whose id and file name are safe to put
  /// in an object key. Paths must already be absolute — see
  /// `RecordingsController`'s re-root step, which runs first.
  static List<MediaSyncJob> forRecordings(Iterable<Recording> recordings) {
    final Map<String, MediaSyncJob> jobs = <String, MediaSyncJob>{};
    for (final Recording r in recordings) {
      if (!_safeId.hasMatch(r.id)) continue;
      for (final CaptureSegment segment in r.segments) {
        final String? name = SyncPathPolicy.localFileName(segment.filePath);
        if (name == null || !p.isAbsolute(segment.filePath)) continue;
        final String key = 'captures/${r.id}/$name';
        jobs[key] = MediaSyncJob(
          key: key,
          localPath: segment.filePath,
          contentHash: segment.contentHash,
          sizeBytes: segment.sizeBytes,
        );
      }
    }
    return jobs.values.toList();
  }

  static final RegExp _safeId = RegExp(r'^[A-Za-z0-9_-]+$');
}

/// Uploads local sources the store lacks and downloads pulled sources this
/// device lacks. A download is streamed to a `.part` beside the target and
/// hashed as it arrives, refused as soon as it crosses the row's `sizeBytes`;
/// it lands only after its bytes are non-empty and hash to the synced
/// `contentHash`, then renamed, so a torn or wrong transfer never becomes a
/// source.
/// It never touches a recording's row or status.
class MediaSyncService {
  const MediaSyncService({
    required this.store,
    this.stillWanted,
    this.log = const NoopLogSink(),
    this.mayReadPlaintext,
    this.delay = _realDelay,
    this.quarantine,
  });

  final MediaObjectStore store;

  /// Waits out a 429 backoff. Injected so tests record the requested spans.
  final Future<void> Function(Duration) delay;

  static Future<void> _realDelay(Duration d) => Future<void>.delayed(d);

  /// Attempts per transfer when the store answers 429, the first included.
  static const int maxAttempts = 4;

  /// Wait before the second attempt; doubles for each one after.
  static const Duration baseBackoff = Duration(seconds: 1);

  /// Ceiling for any single wait, a server `Retry-After` included.
  static const Duration maxBackoff = Duration(seconds: 30);

  /// Whether an object that does not open as sealed may be read raw for
  /// [job]. `content_hash` travels unauthenticated, so a hash match alone
  /// would let a hostile server plant bytes under a row it forged; the caller
  /// answers [PlaintextRead.always] only for a capture whose row this device
  /// never saw sealed, and [PlaintextRead.ifSizeMatches] for a sealed one.
  /// Null means never.
  final PlaintextRead Function(MediaSyncJob job)? mayReadPlaintext;

  /// Best-effort: one line per object that failed or needed the plaintext
  /// fallback, so a repeating failure can be traced to a capture.
  final LogSink log;

  /// The ceiling for a row an older build synced without `size_bytes`.
  static const int fallbackDownloadCeilingBytes = 2 << 30;

  /// Asked right before a verified download is renamed into place. A capture
  /// deleted while its download was in flight must not come back as an
  /// orphan the next launch re-adopts.
  final bool Function(MediaSyncJob job)? stillWanted;

  /// Where an object this device could not decrypt is remembered, so later
  /// runs skip it (#528). Consulted only when [store] is a
  /// [KeyedMediaStore]; null, or a store without a key, means every run
  /// tries again, as before. Best-effort: an error reading it answers "not
  /// quarantined", an error writing it is swallowed.
  final MediaQuarantine? quarantine;

  /// [downloadRoot] is the only directory a download may land in. A row an
  /// older build persisted with a path outside it is uploaded from, never
  /// written to.
  Future<MediaSyncResult> sync(
    List<MediaSyncJob> jobs, {
    required String downloadRoot,
  }) async {
    int uploaded = 0;
    int downloaded = 0;
    int unchanged = 0;
    int waiting = 0;
    int unverifiable = 0;
    int rejected = 0;
    int failed = 0;
    int rateLimited = 0;
    int quarantined = 0;
    Object? lastError;

    MediaSyncResult result([String? failureReason]) => MediaSyncResult(
      uploaded: uploaded,
      downloaded: downloaded,
      unchanged: unchanged,
      waiting: waiting,
      unverifiable: unverifiable,
      rejected: rejected,
      failed: failed,
      rateLimited: rateLimited,
      quarantined: quarantined,
      failureReason: failureReason,
    );

    final String? fingerprint = await _keyFingerprint();
    try {
      for (final MediaSyncJob job in jobs) {
        try {
          switch (await _transferWithBackoff(job, downloadRoot, fingerprint)) {
            case _Outcome.quarantined:
              quarantined++;
            case _Outcome.uploaded:
              uploaded++;
            case _Outcome.downloaded:
              downloaded++;
            case _Outcome.unchanged:
              unchanged++;
            case _Outcome.waiting:
              waiting++;
            case _Outcome.unverifiable:
              unverifiable++;
            case _Outcome.rejected:
              rejected++;
              _note(job, 'Storage: ${job.key} did not match its contentHash');
          }
        } on TimeoutException {
          rethrow;
        } on SocketException {
          rethrow;
        } on MediaStoreUnreachableException {
          rethrow;
        } on MediaRateLimitedException {
          rateLimited++;
          _note(
            job,
            'Storage: ${job.key} still rate limited after $maxAttempts '
            'attempts',
          );
        } catch (error) {
          failed++;
          lastError = error;
          _note(job, 'Storage: ${job.key} failed: $error');
        }
      }
    } on TimeoutException {
      return result('Storage request timed out. Try again.');
    } on SocketException {
      return result('Could not reach Storage. Check your network.');
    } on MediaStoreUnreachableException {
      return result('Could not reach Storage. Check your network.');
    }
    return result(
      <String>[
        if (rejected > 0)
          '$rejected download${rejected == 1 ? '' : 's'} failed verification',
        if (rateLimited > 0)
          '$rateLimited transfer${rateLimited == 1 ? '' : 's'} rate limited '
              '(HTTP 429)',
        if (failed > 0)
          '$failed transfer${failed == 1 ? '' : 's'} failed '
              '(${lastError.runtimeType})',
      ].join(' · ').nullIfEmpty,
    );
  }

  /// The key the store opens objects with, or null when there is no
  /// quarantine, the store names no key, or naming it failed: every one of
  /// those means no object is skipped.
  Future<String?> _keyFingerprint() async {
    final MediaObjectStore s = store;
    if (quarantine == null || s is! KeyedMediaStore) return null;
    try {
      return await s.keyFingerprint();
    } catch (_) {
      return null;
    }
  }

  bool _isQuarantined(MediaSyncJob job, String hash, String fingerprint) {
    try {
      return quarantine!.contains(
        job.key,
        contentHash: hash,
        keyFingerprint: fingerprint,
      );
    } catch (_) {
      return false;
    }
  }

  void _remember(MediaSyncJob job, String hash, String fingerprint) {
    try {
      quarantine!.add(job.key, contentHash: hash, keyFingerprint: fingerprint);
      _note(
        job,
        'Storage: ${job.key} could not be decrypted; quarantined until the '
        'key or the file changes, or a reset in Config',
      );
    } catch (_) {}
  }

  void _forget(MediaSyncJob job) {
    try {
      quarantine!.remove(job.key);
    } catch (_) {}
  }

  /// Never throws: a log line must not fail a transfer.
  void _note(MediaSyncJob job, String message) {
    try {
      final List<String> parts = job.key.split('/');
      log.log(
        message,
        level: LogLevel.warn,
        recordingId: parts.length >= 3 ? parts[1] : null,
      );
    } catch (_) {}
  }

  /// The object's bytes, opened by the store; if the store refuses it as not
  /// sealed and can read it raw, the raw bytes instead. A sealed store opens
  /// only after the whole object arrived, so nothing has been yielded when it
  /// refuses, and the caller's hash check judges what the fallback yields.
  Stream<List<int>> _open(
    MediaSyncJob job,
    int ceiling,
    _Attempt attempt,
  ) async* {
    final MediaObjectStore s = store;
    bool yielded = false;
    try {
      // `await for`, not `yield*`: an error forwarded by `yield*` is not
      // catchable here.
      await for (final List<int> chunk in s.download(
        job.key,
        maxBytes: ceiling,
      )) {
        yielded = true;
        yield chunk;
      }
    } on E2eeDecryptionException catch (error) {
      attempt.undecryptable = true;
      if (yielded || s is! PlaintextFallbackMediaStore) rethrow;
      final PlaintextRead read =
          mayReadPlaintext?.call(job) ?? PlaintextRead.never;
      final bool sizeGated = read == PlaintextRead.ifSizeMatches;
      if (read == PlaintextRead.never || (sizeGated && job.sizeBytes <= 0)) {
        _note(
          job,
          'Storage: ${job.key} did not open as sealed (${error.message}) and '
          'its recording is sealed or unknown on this device, so it is not '
          'read raw',
        );
        rethrow;
      }
      if (!sizeGated) {
        _note(
          job,
          'Storage: ${job.key} did not open as sealed (${error.message}); '
          'not sealed, accepted only if it hashes to the contentHash',
        );
        yield* s.downloadUnsealed(job.key, maxBytes: ceiling);
        return;
      }
      _note(
        job,
        'Storage: ${job.key} did not open as sealed (${error.message}) '
        'behind a sealed row; read raw, accepted only at the row size and '
        'if it hashes to the contentHash',
      );
      // [ceiling] is the row size here, so the read cannot run past it; a
      // shorter object is refused below.
      int received = 0;
      await for (final List<int> chunk in s.downloadUnsealed(
        job.key,
        maxBytes: ceiling,
      )) {
        received += chunk.length;
        yield chunk;
      }
      if (received != job.sizeBytes) throw const _RawSizeMismatch();
    }
  }

  /// Only a 429 is retried, and in place: the loop does not move to the next
  /// object while this one backs off, so the whole run slows down with it.
  /// A transfer is restartable as a whole — a download's `.part` is removed on
  /// the way out and the hash check runs on every attempt.
  Future<_Outcome> _transferWithBackoff(
    MediaSyncJob job,
    String downloadRoot,
    String? fingerprint,
  ) async {
    for (int attempt = 1; ; attempt++) {
      try {
        return await _transfer(job, downloadRoot, fingerprint);
      } on MediaRateLimitedException catch (limited) {
        if (attempt >= maxAttempts) rethrow;
        final Duration wanted =
            limited.retryAfter ?? baseBackoff * (1 << (attempt - 1));
        final Duration wait = wanted > maxBackoff ? maxBackoff : wanted;
        _note(
          job,
          'Storage: ${job.key} rate limited, retrying in ${wait.inSeconds}s '
          '(attempt $attempt of $maxAttempts)',
        );
        await delay(wait);
      }
    }
  }

  Future<_Outcome> _transfer(
    MediaSyncJob job,
    String downloadRoot,
    String? fingerprint,
  ) async {
    final File local = File(job.localPath);
    final String? expected = job.contentHash;
    if (await local.exists() && await local.length() > 0) {
      if (await store.exists(job.key)) return _Outcome.unchanged;
      final String hash = await _hash(local);
      if (hash != expected) return _Outcome.waiting;
      try {
        await store.upload(job.key, local, sha256: hash);
        return _Outcome.uploaded;
      } on MediaObjectExistsException {
        return _Outcome.unchanged;
      }
    }

    if (expected == null || !p.isWithin(downloadRoot, local.path)) {
      return _Outcome.unverifiable;
    }
    if (fingerprint != null && _isQuarantined(job, expected, fingerprint)) {
      return _Outcome.quarantined;
    }
    // Only an object the store could not decrypt is remembered, and only on
    // a verdict about its bytes: a network error, a 429 or a dropped stream
    // on the way says nothing about the object, and is tried again next run.
    final _Attempt attempt = _Attempt();
    void rememberIfUndecryptable() {
      if (attempt.undecryptable && fingerprint != null) {
        _remember(job, expected, fingerprint);
      }
    }

    _Outcome rejected() {
      rememberIfUndecryptable();
      return _Outcome.rejected;
    }

    if (!await store.exists(job.key)) return _Outcome.waiting;
    final int ceiling = job.sizeBytes > 0
        ? job.sizeBytes
        : fallbackDownloadCeilingBytes;
    await local.parent.create(recursive: true);
    final File partial = File('${local.path}.${const Uuid().v4()}.part');
    try {
      final _DigestCollector collector = _DigestCollector();
      final ByteConversionSink hashInput = sha256.startChunkedConversion(
        collector,
      );
      final IOSink out = partial.openWrite();
      int received = 0;
      try {
        await for (final List<int> chunk in _open(job, ceiling, attempt)) {
          received += chunk.length;
          hashInput.add(chunk);
          out.add(chunk);
        }
      } on MediaObjectTooLargeException {
        return rejected();
      } on _RawSizeMismatch {
        return rejected();
      } on E2eeDecryptionException {
        rememberIfUndecryptable();
        rethrow;
      } finally {
        // Flushed and closed on the error path too, so the .part can be removed.
        await out.close();
      }
      hashInput.close();
      if (received == 0 || collector.value.toString() != expected) {
        return rejected();
      }
      if (stillWanted?.call(job) == false) return _Outcome.unchanged;
      await partial.rename(local.path);
      // Asked again: a delete that started while the rename was in flight
      // could not see this file yet, and nothing would ever claim it.
      if (stillWanted?.call(job) == false) {
        // The delete may already have removed it.
        if (await local.exists()) await local.delete();
        return _Outcome.unchanged;
      }
      if (attempt.undecryptable && fingerprint != null) _forget(job);
      return _Outcome.downloaded;
    } finally {
      if (await partial.exists()) await partial.delete();
    }
  }

  static Future<String> _hash(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();
}

class _DigestCollector implements Sink<Digest> {
  Digest? _value;

  Digest get value => _value!;

  @override
  void add(Digest data) => _value = data;

  @override
  void close() {}
}

/// A raw read behind a sealed row ended short of the row's `sizeBytes`.
class _RawSizeMismatch implements Exception {
  const _RawSizeMismatch();
}

/// What one transfer learnt about its object on the way.
class _Attempt {
  /// The store could not open the object as sealed.
  bool undecryptable = false;
}

enum _Outcome {
  uploaded,
  downloaded,
  unchanged,
  waiting,
  unverifiable,
  rejected,
  quarantined,
}

extension on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}
