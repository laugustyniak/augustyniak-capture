import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domain/tinyasr_model.dart';
import '../domain/whisper_model.dart';

/// How far a download has got.
class ModelDownloadProgress {
  const ModelDownloadProgress({required this.received, required this.total});

  final int received;

  /// What the server promised, or null when it promised nothing — a chunked
  /// response has no length, and reporting a fabricated denominator would draw
  /// a progress bar that lies rather than one that is honestly indeterminate.
  final int? total;

  double? get fraction {
    final int? bound = total;
    if (bound == null || bound <= 0) return null;
    return (received / bound).clamp(0, 1).toDouble();
  }
}

/// An installed model, and whether its bytes were checked against a pin.
class InstalledModel {
  const InstalledModel({
    required this.id,
    required this.path,
    required this.bytes,
    required this.verified,
  });

  final String id;
  final String path;
  final int bytes;

  /// True only when this store hashed the bytes against the catalog pin and
  /// left its marker beside the file. False for a model with no pin, for an
  /// install from before the catalog was pinned, and for a file dropped into
  /// the directory by hand. Surfaced rather than assumed: "checked and
  /// correct" and "nothing to check against" are different claims, and only
  /// the first is worth making.
  final bool verified;
}

/// Downloads, verifies, lists and deletes on-device models.
///
/// **Models live in Application Support, never in the documents directory.**
/// `recoverOrphans()` scans the recordings directory and re-adopts anything
/// there that is not an index or a poster — a half-gigabyte model beside the
/// sources would be walked back into the queue as a capture on the next launch.
class WhisperModelStore {
  WhisperModelStore({
    Future<Directory> Function()? directoryProvider,
    http.Client? client,
  }) : _directoryProvider = directoryProvider ?? _defaultDirectory,
       _client = client ?? http.Client();

  /// The same seam `RecordingsRepository` and `ProjectsRepository` carry, and
  /// for the same reason: it is the one `path_provider` touchpoint, so
  /// overriding it lets the whole download-verify-rename pipeline run against a
  /// temp directory with no platform binding.
  final Future<Directory> Function() _directoryProvider;
  final http.Client _client;

  static const String directoryName = 'speech-models';

  /// The suffix a download carries until it has been checked.
  ///
  /// A partial file must never be reachable by [pathFor]: a truncated model
  /// does not fail loudly, it produces worse text — which is the quietest
  /// failure this feature could have.
  static const String partialSuffix = '.part';

  /// Written beside a model once its bytes matched the pin, holding the hash
  /// that matched. `installed()` reads it instead of hashing half a gigabyte
  /// on every scan. A file this store never checked has no marker and reports
  /// unverified until it is deleted and fetched again; a marker naming a hash
  /// other than the catalog's current pin counts as absent, so changing a pin
  /// un-verifies whatever the old one accepted.
  static const String verifiedSuffix = '.sha256';

  /// The second temporary of a gzipped model: unpacked, not yet renamed.
  static const String unpackedSuffix = '.unpacked.part';

  static Future<Directory> _defaultDirectory() async {
    final Directory support = await getApplicationSupportDirectory();
    return Directory(p.join(support.path, directoryName));
  }

  Future<Directory> _directory() async {
    final Directory directory = await _directoryProvider();
    if (!await directory.exists()) await directory.create(recursive: true);
    return directory;
  }

  /// Where [id] would live. Says nothing about whether it is there.
  Future<String> plannedPath(String id) async {
    final WhisperModel? model = LocalModelCatalog.byId(id);
    return _pathNamed(model?.fileName ?? 'ggml-$id.bin');
  }

  Future<String> _pathNamed(String fileName) async =>
      p.join((await _directory()).path, fileName);

  /// The path of an installed model, or null.
  ///
  /// **Answered from disk every time, never from a remembered list.** A user
  /// who deletes the file by hand — or a phone that evicts it — must stop being
  /// offered a model that is not there, and a cache would keep offering it
  /// until the app was restarted.
  Future<String?> pathFor(String id) async {
    final String path = await plannedPath(id);
    if (!await File(path).exists()) return null;
    // Half a model is not one: without its companion it cannot run.
    final WhisperModel? companion = LocalModelCatalog.byId(id)?.companion;
    if (companion != null &&
        !await File(await _pathNamed(companion.fileName)).exists()) {
      return null;
    }
    return path;
  }

  Future<List<InstalledModel>> installed() async {
    final List<InstalledModel> found = <InstalledModel>[];
    for (final WhisperModel model in LocalModelCatalog.all) {
      final String? path = await pathFor(model.id);
      if (path == null) continue;
      found.add(
        InstalledModel(
          id: model.id,
          path: path,
          bytes: await File(path).length(),
          verified: await _isWholeVerified(model, path),
        ),
      );
    }
    return found;
  }

  /// Removes [id], and any partial download left behind for it.
  ///
  /// Returns false when there was nothing to remove, so a caller can tell "it
  /// is gone now" from "it was never there" — the same distinction the restore
  /// report draws between added and already present.
  Future<bool> delete(String id) async {
    final String path = await plannedPath(id);
    bool removed = false;
    for (final String suffix in <String>['', partialSuffix, unpackedSuffix]) {
      final File file = File('$path$suffix');
      if (await file.exists()) {
        await file.delete();
        removed = true;
      }
    }
    final WhisperModel? companion = LocalModelCatalog.byId(id)?.companion;
    if (companion != null && !await _isNeeded(companion, besides: id)) {
      removed = await delete(companion.id) || removed;
    }
    final File marker = File('$path$verifiedSuffix');
    if (await marker.exists()) await marker.delete();
    return removed;
  }

  Future<bool> _isNeeded(
    WhisperModel companion, {
    required String besides,
  }) async {
    for (final WhisperModel model in LocalModelCatalog.all) {
      if (model.id == besides || model.companion?.id != companion.id) continue;
      if (await File(await plannedPath(model.id)).exists()) return true;
    }
    return false;
  }

  /// [_isVerified] for the model and, when it has one, for its companion: half
  /// a checked model is not a checked one.
  Future<bool> _isWholeVerified(WhisperModel model, String path) async {
    final WhisperModel? companion = model.companion;
    return await _isVerified(model, path) &&
        (companion == null ||
            await _isVerified(
              companion,
              await _pathNamed(companion.fileName),
            ));
  }

  Future<bool> _isVerified(WhisperModel model, String path) async {
    final String? pinned = model.sha256;
    if (pinned == null) return false;
    final File marker = File('$path$verifiedSuffix');
    if (!await marker.exists()) return false;
    try {
      final String recorded = (await marker.readAsString()).trim();
      return recorded.toLowerCase() == pinned.toLowerCase();
    } on IOException {
      return false;
    }
  }

  /// Fetches [model], verifies it, and installs it.
  ///
  /// Streamed to `<name>.part` and renamed only once it is whole, which is the
  /// atomic discipline every index in this app already uses — with a stronger
  /// reason here, because a torn model is not unreadable, it is merely worse,
  /// and nothing downstream would ever say so.
  ///
  /// [cancelledBy] aborts the transfer when it completes. A download of this
  /// size has to be interruptible: on a phone it is the difference between a
  /// mistake and a metered gigabyte.
  Future<InstalledModel> download(
    WhisperModel model, {
    void Function(ModelDownloadProgress progress)? onProgress,
    Future<void>? cancelledBy,
  }) async {
    final WhisperModel? companion = model.companion;
    if (companion == null) {
      return _fetch(model, onProgress: onProgress, cancelledBy: cancelledBy);
    }
    final String companionPath = await _pathNamed(companion.fileName);
    final bool hadCompanion = await File(companionPath).exists();
    // First and silently: it is a small fraction of the model, and progress
    // reported for it would run the bar to the end twice. An installed one is
    // kept only while it still matches the pin — nothing in the UI offers to
    // download a companion on its own.
    await _fetch(companion, cancelledBy: cancelledBy, onlyIfVerified: true);
    try {
      final InstalledModel installed = await _fetch(
        model,
        onProgress: onProgress,
        cancelledBy: cancelledBy,
      );
      return InstalledModel(
        id: installed.id,
        path: installed.path,
        bytes: installed.bytes,
        verified: await _isWholeVerified(model, installed.path),
      );
    } catch (_) {
      // A companion this attempt brought in has no row to delete it from.
      if (!hadCompanion) {
        for (final String suffix in <String>['', verifiedSuffix]) {
          final File file = File('$companionPath$suffix');
          if (await file.exists()) await file.delete();
        }
      }
      rethrow;
    }
  }

  /// One file of [download]. [onlyIfVerified] replaces an installed file that
  /// does not carry the current pin's marker instead of keeping it.
  Future<InstalledModel> _fetch(
    WhisperModel model, {
    void Function(ModelDownloadProgress progress)? onProgress,
    Future<void>? cancelledBy,
    bool onlyIfVerified = false,
  }) async {
    final String path = await _pathNamed(model.fileName);
    final File destination = File(path);
    if (await destination.exists()) {
      final bool verified = await _isVerified(model, path);
      if (verified || !onlyIfVerified || model.sha256 == null) {
        return InstalledModel(
          id: model.id,
          path: path,
          bytes: await destination.length(),
          verified: verified,
        );
      }
    }

    final File partial = File('$path$partialSuffix');
    if (await partial.exists()) await partial.delete();
    final File unpacked = File('$path$unpackedSuffix');
    if (await unpacked.exists()) await unpacked.delete();
    // A marker left by an earlier install goes before anything is fetched, so
    // a refused download, or a crash anywhere in here, leaves a model that
    // reports unverified — never one wearing a verdict an older file earned.
    final File marker = File('$path$verifiedSuffix');
    if (await marker.exists()) await marker.delete();

    final http.StreamedResponse response = await _client.send(
      http.Request('GET', model.url),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ModelDownloadException(
        model.id,
        'the server answered ${response.statusCode}',
      );
    }

    final int? total = response.contentLength;
    int received = 0;
    // Accumulated while the bytes stream past rather than by re-reading the
    // finished file: a second full read of half a gigabyte to check something
    // already in hand is a cost with nothing to show for it.
    final _DigestCollector collector = _DigestCollector();
    final ByteConversionSink digestSink = sha256.startChunkedConversion(
      collector,
    );
    final IOSink sink = partial.openWrite();
    bool cancelled = false;
    bool closed = false;
    unawaited(cancelledBy?.then((_) => cancelled = true));

    Future<void> closeSink() async {
      if (closed) return;
      closed = true;
      await sink.close();
    }

    Future<void> discard() async {
      await closeSink();
      if (await partial.exists()) await partial.delete();
    }

    // **Every way out of the transfer discards the partial, including the ones
    // that throw from inside the loop.** Cancellation does exactly that, and
    // with the cleanup sitting after the `try` it never ran — leaving a
    // half-written file under the name a later download checks for. A partial
    // that survives is the one thing this class must not produce: it is not
    // distinguishable from an install by anything downstream.
    try {
      await for (final List<int> chunk in response.stream) {
        if (cancelled) throw const ModelDownloadCancelled();
        sink.add(chunk);
        digestSink.add(chunk);
        received += chunk.length;
        onProgress?.call(
          ModelDownloadProgress(received: received, total: total),
        );
      }
      await sink.flush();
      await closeSink();
    } catch (_) {
      await discard();
      rethrow;
    }

    // The truncation check that needs no catalog data and cannot go stale: what
    // arrived against what the server itself promised.
    if (total != null && received != total) {
      await discard();
      throw ModelDownloadException(
        model.id,
        'the download stopped early — $received of $total bytes arrived',
      );
    }

    digestSink.close();
    final String? pinned = model.sha256;
    if (pinned != null) {
      final String actual = collector.value.toString();
      if (actual.toLowerCase() != pinned.toLowerCase()) {
        await discard();
        throw ModelDownloadException(
          model.id,
          'the downloaded bytes do not match the published checksum',
        );
      }
    }

    if (model.gzipped) {
      await _unpack(model, from: partial, via: unpacked, to: path);
    } else {
      await partial.rename(path);
    }
    bool marked = false;
    if (pinned != null) {
      try {
        await marker.writeAsString(collector.value.toString(), flush: true);
        marked = true;
      } on IOException {
        // Installed, and honestly unverified until fetched again.
      }
    }
    return InstalledModel(
      id: model.id,
      path: path,
      bytes: await destination.length(),
      verified: marked,
    );
  }

  /// Unpacks a verified download beside its destination and renames it there,
  /// so a half-unpacked file is never reachable under the model's name.
  Future<void> _unpack(
    WhisperModel model, {
    required File from,
    required File via,
    required String to,
  }) async {
    try {
      // `pipe`, not `addStream` then `close`: a sink whose stream failed is
      // already closed, and closing it again would replace the real error.
      await from.openRead().transform(gzip.decoder).pipe(via.openWrite());
      await via.rename(to);
    } on FormatException {
      throw ModelDownloadException(
        model.id,
        'the download could not be unpacked',
      );
    } finally {
      if (await via.exists()) await via.delete();
      if (await from.exists()) await from.delete();
    }
  }
}

/// Collects the streamed digest. A sink rather than a return value because
/// `crypto`'s chunked conversion hands its result to one — and an instance
/// rather than a static, so two concurrent downloads cannot read each other's.
class _DigestCollector implements Sink<Digest> {
  Digest? _value;

  Digest get value => _value!;

  @override
  void add(Digest data) => _value = data;

  @override
  void close() {}
}

class ModelDownloadException implements Exception {
  const ModelDownloadException(this.modelId, this.reason);

  final String modelId;
  final String reason;

  @override
  String toString() => 'Could not install "$modelId": $reason.';
}

class ModelDownloadCancelled implements Exception {
  const ModelDownloadCancelled();

  @override
  String toString() => 'The download was cancelled.';
}
