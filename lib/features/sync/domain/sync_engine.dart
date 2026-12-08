import '../../../core/security/record_id.dart';
import '../../clipboard/domain/clipboard_item.dart';
import '../../logs/domain/log_event.dart';
import '../../projects/domain/project.dart';
import '../../recordings/domain/recording.dart';
import '../../recordings/domain/recording_revision.dart';
import 'sync_row_codec.dart';
import 'sync_snapshot.dart';
import 'sync_table.dart';
import 'sync_transport.dart';

/// What the pull side does to the device — see Task 7. Declared here so the
/// engine has one constructor from the start.
abstract interface class SyncApplier {
  Future<void> upsertRecordings(List<Recording> rows);
  Future<void> upsertProjects(List<Project> rows);
  Future<void> upsertClipboardItems(List<ClipboardItem> rows);
  Future<void> appendRevisions(List<RecordingRevision> rows);

  /// Remove a recording a tombstone says is gone. [hold] is set when the
  /// engine judged the batch too large to trust on its own: the applier must
  /// keep the bytes recoverable and mark them as awaiting confirmation.
  Future<void> deleteRecording(String id, {bool hold = false});
  Future<void> deleteProject(String id);
  Future<void> deleteClipboardItem(String id);
}

const int syncBatchSize = 200;

/// The four tables pulled every run. `segments` rides inside a recording's
/// `payload`/columns and has no separate pull; `devices` and `sync_state`
/// are write-only bookkeeping the device never reads back.
/// `clipboard_items` only when `syncClipboard` is on (#302).
const List<SyncTable> _pulledTables = <SyncTable>[
  SyncTable.projects,
  SyncTable.recordings,
  SyncTable.clipboardItems,
  SyncTable.revisions,
];

/// Diffs a [SyncSnapshot] against device-local bookkeeping and pushes
/// whatever changed through a [SyncTransport], one table at a time; then
/// pulls every table since its cursor and applies the server's view through
/// a [SyncApplier] — see the spec's "Pull" and "Apply" sections.
class SyncEngine {
  /// Pulled tombstones that remove local recordings, in one applied batch,
  /// above which every delete in the batch is held for confirmation (#304).
  ///
  /// Absolute rather than a fraction of the library: a fraction would let a
  /// large library lose dozens of captures without a prompt, and the damage a
  /// stolen session or a bad server can do is counted in captures, not percent.
  static const int defaultTombstoneHoldThreshold = 10;

  SyncEngine({
    required SyncTransport transport,
    required SyncBookkeeping bookkeeping,
    required SyncApplier applier,
    DateTime Function()? clock,
    int pageSize = 500,
    bool syncClipboard = false,
    int tombstoneHoldThreshold = defaultTombstoneHoldThreshold,
    LogSink log = const NoopLogSink(),
  }) : _transport = transport,
       _bookkeeping = bookkeeping,
       _applier = applier,
       _clock = clock ?? (() => DateTime.now().toUtc()),
       _pageSize = pageSize,
       _syncClipboard = syncClipboard,
       _tombstoneHoldThreshold = tombstoneHoldThreshold,
       _log = log;

  final SyncTransport _transport;
  final SyncBookkeeping _bookkeeping;
  final SyncApplier _applier;
  final DateTime Function() _clock;
  final int _pageSize;
  final int _tombstoneHoldThreshold;
  final LogSink _log;

  /// Tombstones for locally present recordings seen so far in the current
  /// [run], across every batch and page. The hold budget is per run: a
  /// push-conflict batch and the pull that follows it draw on the same ten.
  int _presentTombstonesThisRun = 0;

  /// Off: `clipboard_items` is neither pushed, swept nor pulled this run —
  /// bookkeeping and cursor for it are left exactly as they were, so switching
  /// it back on resumes rather than re-syncs. The server rows pushed while it
  /// was on are not tombstoned by switching it off: a tombstone would delete
  /// the other devices' copies too.
  final bool _syncClipboard;

  List<SyncTable> get _tablesToPull => _syncClipboard
      ? _pulledTables
      : <SyncTable>[
          for (final SyncTable t in _pulledTables)
            if (t != SyncTable.clipboardItems) t,
        ];

  Future<SupabaseSyncResult> run(SyncSnapshot snapshot) async {
    int pushed = 0;
    final _PullOutcome progress = _PullOutcome();
    _presentTombstonesThisRun = 0;
    // Shared with the pull loop below: a tombstone resolved while applying a
    // push conflict removes its id here so the same run's pull pass — which
    // may re-see the row inside the lag window — does not delete it twice.
    final Map<String, Recording> localRecordings = <String, Recording>{
      for (final Recording r in snapshot.recordings) r.id: r,
    };
    // Same idea for the tables `_applySimple` handles (projects, clipboard
    // items), which have no local map to remove an id from — a tombstone
    // adds `'<table.serverName>/<id>'` here so a later call this run (the
    // lag-window re-read) skips it instead of deleting it a second time.
    final Set<String> tombstonedIds = <String>{};
    // Refusals from the empty-outbox fuse in `_pushTable`, one line per
    // table it tripped for. Collected rather than returned immediately so a
    // refusal on one table does not cost the others their own push.
    final List<String> refusals = <String>[];
    try {
      for (final _Outbox outbox in _outboxes(snapshot)) {
        final _PushOutcome outcome = await _pushTable(outbox);
        if (outcome.refusalReason != null) refusals.add(outcome.refusalReason!);
        pushed += outcome.applied;
        progress.skipped += outcome.skipped;
        // Conflicts returned by sync_push are applied with the same path as
        // pulled rows, so the pull pass below does not re-count them.
        if (outcome.conflictRows.isNotEmpty) {
          final int conflictsBefore = progress.conflicts;
          await _resolvePushConflicts(
            outbox.table,
            outcome.conflictRows,
            localRecordings,
            tombstonedIds,
            outbox.rows,
            progress,
          );
          progress.conflicts +=
              outcome.conflicts - (progress.conflicts - conflictsBefore);
        } else {
          progress.conflicts += outcome.conflicts;
        }
      }

      await _pullAll(snapshot, localRecordings, tombstonedIds, progress);

      if (progress.redirtied.isNotEmpty) {
        // The transcript rule kept a local value the server tried to
        // shorten; push it back so the server converges on the longer text.
        // `sweepDeletes: false` — this outbox is a *partial* view of the
        // recordings table (only the redirtied ids), and the ordinary sweep
        // would read every other bookkept recording as locally deleted and
        // tombstone it on the server.
        final _PushOutcome again = await _pushTable(
          _Outbox(SyncTable.recordings, {
            for (final Recording r in progress.redirtied)
              r.id: SyncRowCodec.recording(r),
          }),
          sweepDeletes: false,
        );
        pushed += again.applied;
        progress.skipped += again.skipped;
        progress.conflicts += again.conflicts;
        for (final Map<String, Object?> row in again.conflictRows) {
          progress.details.add(
            SyncConflictDetail(
              table: SyncTable.recordings.serverName,
              id: SyncRowCodec.rowId(SyncTable.recordings, row),
              resolution: SyncConflictResolution.retryNeeded,
            ),
          );
        }
      }
    } catch (error) {
      return SupabaseSyncResult(
        pushed: pushed,
        pulled: progress.pulled,
        conflicts: progress.conflicts,
        conflictDetails: progress.details,
        tombstonesApplied: progress.tombstones,
        tombstonesHeld: progress.tombstonesHeld,
        skipped: progress.skipped,
        downgraded: progress.downgraded,
        failureReason: '$error',
      );
    }
    if (progress.downgraded > 0) {
      _log.log(
        'Sync: refused ${progress.downgraded} row(s) that arrived unencrypted after '
        'being encrypted',
        level: LogLevel.warn,
      );
    }
    return SupabaseSyncResult(
      pushed: pushed,
      pulled: progress.pulled,
      conflicts: progress.conflicts,
      conflictDetails: progress.details,
      tombstonesApplied: progress.tombstones,
      tombstonesHeld: progress.tombstonesHeld,
      skipped: progress.skipped,
      downgraded: progress.downgraded,
      failureReason: refusals.isEmpty ? null : refusals.join('; '),
    );
  }

  /// One table's local rows in server shape, keyed by row id.
  Iterable<_Outbox> _outboxes(SyncSnapshot s) sync* {
    final Set<String> projectIds = {for (final Project p in s.projects) p.id};
    final Set<String> recordingIds = {
      for (final Recording r in s.recordings) r.id,
    };
    yield _Outbox(SyncTable.projects, {
      for (final Project p in s.projects) p.id: SyncRowCodec.project(p),
    });
    yield _Outbox(SyncTable.recordings, {
      for (final Recording r in s.recordings)
        r.id: _recordingRow(r, projectIds),
    });
    yield _Outbox(SyncTable.segments, {
      for (final Recording r in s.recordings)
        for (final Map<String, Object?> seg in SyncRowCodec.segments(r))
          SyncRowCodec.rowId(SyncTable.segments, seg): seg,
    });
    if (_syncClipboard) {
      yield _Outbox(SyncTable.clipboardItems, {
        for (final ClipboardItem c in s.clipboardItems)
          c.id: SyncRowCodec.clipboardItem(c),
      });
    }
    yield _Outbox(SyncTable.revisions, {
      // A revision for a recording not in this snapshot — deleted locally
      // in a session before this one started keeping revisions bookkept, or
      // simply not this device's — would fail `sync_push`'s FK on
      // `revisions.recording_id` every run, forever: `rejected`, never
      // bookkept, retried and counted indefinitely. Drop it from the
      // outbox; `revisions.jsonl` itself is append-only and untouched.
      for (final RecordingRevision rev in s.revisions)
        if (recordingIds.contains(rev.recordingId))
          SyncRowCodec.rowId(SyncTable.revisions, SyncRowCodec.revision(rev)):
              SyncRowCodec.revision(rev),
    });
    if (s.device.isNotEmpty) {
      yield _Outbox(SyncTable.devices, {s.device['id'] as String: s.device});
    }
  }

  /// A recording whose `projectId` names a project not in this snapshot (the
  /// project was deleted before `ProjectsController.delete` ever clears
  /// `Recording.projectId`) would otherwise fail `sync_push`'s FK on
  /// `recordings.project_id` every run, forever — `rejected`, never
  /// bookkept, retried and counted indefinitely, along with its segments
  /// and revisions. Send `project_id: null` instead: the row still syncs,
  /// just without an association the server cannot verify anyway.
  Map<String, Object?> _recordingRow(Recording r, Set<String> projectIds) {
    final Map<String, Object?> row = SyncRowCodec.recording(r);
    final Object? projectId = row['project_id'];
    if (projectId is String && !projectIds.contains(projectId)) {
      row['project_id'] = null;
    }
    return row;
  }

  /// [sweepDeletes] governs the tombstone sweep below: it must be `false`
  /// for a *partial* outbox — one that does not represent every row this
  /// device holds for the table (the transcript rule's redirtied re-push,
  /// say) — because the sweep otherwise reads every bookkept id absent from
  /// the outbox as locally deleted and tombstones it on the server.
  Future<_PushOutcome> _pushTable(_Outbox outbox, {bool sweepDeletes = true}) async {
    final Map<String, SyncRowState> known = _bookkeeping.loadTable(
      outbox.table.serverName,
    );

    // The push-side analogue of the index's "a shrink nobody announced is
    // backed up first" rule. An outbox with nothing in it for a table this
    // device has bookkept rows for is far more likely a bug upstream — a
    // controller wired against the wrong repository, `initialize()` never
    // finishing, a snapshot built too early — than the user genuinely
    // deleting every row of that table in one sitting. The ordinary sweep
    // below cannot tell the difference (an empty outbox reads identically
    // either way), so refuse the whole table's push rather than tombstone
    // every row it knows about; other tables in this run are unaffected.
    //
    // `recordings` only: that is the one table whose false sweep deletes a
    // source file on another device (the tombstone apply path runs the
    // real `deleteRecording`). `segments` is a child table that is
    // genuinely empty for every single-fragment capture — deleting the
    // only multi-fragment recording trips it on every subsequent run
    // otherwise — and `projects`/`clipboard_items` tombstones reach no
    // source file on another device either, so a real "everything in this
    // table was deleted" run (the last project removed, `clearHistory()`)
    // must sweep rather than jam on a permanent refusal. See
    // `docs/architecture/sync.md`.
    if (outbox.table == SyncTable.recordings &&
        sweepDeletes &&
        outbox.rows.isEmpty &&
        known.isNotEmpty) {
      return _PushOutcome(
        0,
        0,
        0,
        const <Map<String, Object?>>[],
        refusalReason:
            'refused: local ${outbox.table.serverName} empty while '
            '${known.length} row${known.length == 1 ? '' : 's'} '
            'bookkept',
      );
    }

    // id, row, hash
    final List<(String, Map<String, Object?>, String)> dirty =
        <(String, Map<String, Object?>, String)>[];

    for (final MapEntry<String, Map<String, Object?>> e in outbox.rows.entries) {
      final String hash = SyncRowCodec.hash(e.value);
      final SyncRowState? state = known[e.key];
      if (state != null && state.pushedHash == hash) continue;
      final Map<String, Object?> row = Map<String, Object?>.from(e.value);
      if (outbox.table.versioned) row['version'] = (state?.serverVersion ?? 0) + 1;
      dirty.add((e.key, row, hash));
    }
    // Known to the server, gone from the device: tombstone at the next version.
    if (outbox.table.versioned && sweepDeletes) {
      for (final MapEntry<String, SyncRowState> e in known.entries) {
        if (outbox.rows.containsKey(e.key)) continue;
        dirty.add((
          e.key,
          _tombstone(outbox.table, e.key, e.value.serverVersion + 1),
          '',
        ));
      }
    }

    int applied = 0;
    int conflicts = 0;
    int skipped = 0;
    final List<Map<String, Object?>> conflictRows = <Map<String, Object?>>[];
    for (int i = 0; i < dirty.length; i += syncBatchSize) {
      final List<(String, Map<String, Object?>, String)> batch = dirty.sublist(
        i,
        (i + syncBatchSize).clamp(0, dirty.length),
      );
      final SyncPushResult result = await _transport.push(outbox.table, [
        for (final (String, Map<String, Object?>, String) d in batch) d.$2,
      ]);
      conflictRows.addAll(result.conflicts);
      final Set<String> conflicted = {
        for (final Map<String, Object?> c in result.conflicts)
          SyncRowCodec.rowId(outbox.table, c),
      };
      final Set<String> rejected = {
        for (final Map<String, Object?> r in result.rejected)
          SyncRowCodec.rowId(outbox.table, r),
      };
      for (final (String id, Map<String, Object?> row, String hash) in batch) {
        if (conflicted.contains(id)) {
          conflicts++;
          continue;
        }
        if (rejected.contains(id)) {
          skipped++;
          continue;
        }
        applied++;
        if (row['deleted_at'] != null) {
          _bookkeeping.remove(outbox.table.serverName, id);
        } else {
          _bookkeeping.put(
            outbox.table.serverName,
            id,
            outbox.table.versioned ? row['version'] as int : 0,
            hash,
            // Sticky: a plain push never clears what this device saw sealed.
            sealed: result.sealed || known[id]?.sealed == true,
          );
        }
      }
    }
    return _PushOutcome(applied, conflicts, skipped, conflictRows);
  }

  Map<String, Object?> _tombstone(SyncTable table, String id, int version) {
    // Single-key tables use the bookkeeping id verbatim — an id containing
    // '/' (a project id, say) must not be split. Only a composite key
    // (segments: recording_id/index) is split apart.
    if (table.keyColumns.length == 1) {
      return <String, Object?>{
        table.keyColumns.single: id,
        'version': version,
        'deleted_at': _clock().toIso8601String(),
      };
    }
    final List<String> parts = id.split('/');
    return <String, Object?>{
      for (int i = 0; i < table.keyColumns.length; i++)
        table.keyColumns[i]: table.keyColumns[i] == 'index'
            ? int.parse(parts[i])
            : parts[i],
      'version': version,
      'deleted_at': _clock().toIso8601String(),
    };
  }

  /// Applies the rows `sync_push` reported as conflicts through the same
  /// apply path a pull would use, for the tables that have a local domain
  /// object to apply them onto. `segments`, `devices` and `sync_state` do
  /// not — there is no repository to write them through — so those are only
  /// *adopted*: bookkeeping is set to the server's version and a hash of the
  /// server row projected onto [localRows]' column set for the same id (a
  /// real conflict row is `to_jsonb(t)` — every column the table has,
  /// including server-default ones the device never sends, e.g.
  /// `devices.created_at`/`last_seen_at`, `sync_state.pushed_through` —
  /// hashing those in would never match what a later unchanged local push
  /// computes), timestamp-normalised (`_canonicalServerRow`). Conflicts are
  /// accounted per row after the local apply or bookkeeping update succeeds,
  /// so a later failure keeps only completed outcomes.
  Future<void> _resolvePushConflicts(
    SyncTable table,
    List<Map<String, Object?>> rows,
    Map<String, Recording> localRecordings,
    Set<String> tombstonedIds,
    Map<String, Map<String, Object?>> localRows,
    _PullOutcome out,
  ) async {
    final Map<String, SyncRowState> known = _bookkeeping.loadTable(table.serverName);
    void addConflictDetail(
      Map<String, Object?> row, {
      required int pulledBefore,
      required int tombstonesBefore,
      required int conflictsBefore,
    }) {
      // A row refused as a downgrade was not applied: it is already counted
      // in `downgraded`, and "server version noted" would misreport it.
      final String id = SyncRowCodec.rowId(table, row);
      if (out.downgradedKeys.contains('${table.serverName}/$id')) return;
      if (!out.details.any(
        (SyncConflictDetail detail) =>
            detail.table == table.serverName && detail.id == id,
      )) {
        out.details.add(
          SyncConflictDetail(
            table: table.serverName,
            id: id,
            resolution: out.tombstones > tombstonesBefore
                ? SyncConflictResolution.serverDeleted
                : out.pulled > pulledBefore
                ? SyncConflictResolution.serverApplied
                : SyncConflictResolution.serverAdopted,
          ),
        );
      }
      if (out.conflicts == conflictsBefore) out.conflicts++;
    }

    Future<void> resolveRows(
      Future<void> Function(Map<String, Object?> row) apply,
    ) async {
      for (final Map<String, Object?> row in rows) {
        final int pulledBefore = out.pulled;
        final int tombstonesBefore = out.tombstones;
        final int conflictsBefore = out.conflicts;
        try {
          await apply(row);
        } catch (_) {
          if (out.pulled > pulledBefore ||
              out.tombstones > tombstonesBefore ||
              out.conflicts > conflictsBefore) {
            addConflictDetail(
              row,
              pulledBefore: pulledBefore,
              tombstonesBefore: tombstonesBefore,
              conflictsBefore: conflictsBefore,
            );
          }
          rethrow;
        }
        addConflictDetail(
          row,
          pulledBefore: pulledBefore,
          tombstonesBefore: tombstonesBefore,
          conflictsBefore: conflictsBefore,
        );
      }
    }

    switch (table) {
      case SyncTable.recordings:
        // Rows are applied one at a time so each outcome is accounted only
        // once it has landed, but the tombstone hold is a property of the
        // whole batch: count it once here and hand every row the same
        // decision, exactly as one batched `_applyRecordings` call would.
        // Deciding per row would let the first [_tombstoneHoldThreshold]
        // deletes through before the budget tripped.
        final bool hold = _countPresentTombstones(rows, localRecordings);
        await resolveRows(
          (Map<String, Object?> row) => _applyRecordings(
            <Map<String, Object?>>[row],
            localRecordings,
            out,
            hold: hold,
          ),
        );
      case SyncTable.projects:
        await resolveRows(
          (Map<String, Object?> row) => _applySimple<Project>(
            table,
            <Map<String, Object?>>[row],
            SyncRowCodec.projectFromRow,
            SyncRowCodec.project,
            _applier.upsertProjects,
            _applier.deleteProject,
            out,
            tombstonedIds,
          ),
        );
      case SyncTable.clipboardItems:
        await resolveRows(
          (Map<String, Object?> row) => _applySimple<ClipboardItem>(
            table,
            <Map<String, Object?>>[row],
            SyncRowCodec.clipboardItemFromRow,
            SyncRowCodec.clipboardItem,
            _applier.upsertClipboardItems,
            _applier.deleteClipboardItem,
            out,
            tombstonedIds,
          ),
        );
      default:
        for (final Map<String, Object?> row in rows) {
          final String id = SyncRowCodec.rowId(table, row);
          final int version = row['version'] is int ? row['version'] as int : 0;
          // Restrict the server row to the columns the device's own push
          // would have sent for this id, before hashing — see the doc
          // comment above.
          final Map<String, Object?>? local = localRows[id];
          final Map<String, Object?> projected = local == null
              ? row
              : <String, Object?>{for (final String key in local.keys) key: row[key]};
          _bookkeeping.put(
            table.serverName,
            id,
            version,
            SyncRowCodec.hash(_canonicalServerRow(projected)),
            sealed: row[syncRowSealedMarker] == true || known[id]?.sealed == true,
          );
          out.conflicts++;
          out.details.add(
            SyncConflictDetail(
              table: table.serverName,
              id: id,
              resolution: SyncConflictResolution.serverAdopted,
            ),
          );
        }
    }
  }

  /// Normalises every timestamp-shaped string in an already-projected server
  /// row to the form the codec's own encoders produce
  /// (`toUtc().toIso8601String()`), and drops the four bookkeeping-only
  /// columns (a no-op if the projection in `_resolvePushConflicts` already
  /// excluded them, harmless either way).
  ///
  /// `sync_push`'s real RPC returns a conflicting row as `to_jsonb(t)`, so a
  /// timestamp column comes back as Postgres renders it
  /// (`2026-09-21T12:00:00+00:00`); `SyncRowCodec.segments()`/`device()`
  /// render the identical instant as Dart's own `toIso8601String()`
  /// (`2026-09-21T12:00:00.000Z`). The server row is projected onto the
  /// columns the device sends, then timestamps are normalised here, so the
  /// stored hash is what the next unchanged local push computes.
  Map<String, Object?> _canonicalServerRow(Map<String, Object?> row) {
    final Map<String, Object?> canonical = <String, Object?>{};
    for (final MapEntry<String, Object?> entry in row.entries) {
      if (entry.key == 'owner_id' ||
          entry.key == 'updated_at' ||
          entry.key == 'version' ||
          entry.key == 'deleted_at' ||
          entry.key == syncRowSealedMarker) {
        continue;
      }
      final Object? value = entry.value;
      if (value is String) {
        final DateTime? parsed = DateTime.tryParse(value);
        canonical[entry.key] = parsed?.toUtc().toIso8601String() ?? value;
      } else {
        canonical[entry.key] = value;
      }
    }
    return canonical;
  }

  Future<void> _pullAll(
    SyncSnapshot s,
    Map<String, Recording> localRecordings,
    Set<String> tombstonedIds,
    _PullOutcome total,
  ) async {
    for (final SyncTable table in _tablesToPull) {
      final DateTime? since = _bookkeeping.cursor(table.serverName);
      DateTime? newest = since;
      Map<String, Object?>? after;
      final List<Map<String, Object?>> rows = [];
      while (true) {
        final SyncPage page = await _transport.pull(
          table,
          since: since,
          after: after,
          limit: _pageSize,
        );
        rows.addAll(page.rows);
        if (!page.hasMore || page.rows.isEmpty) break;
        after = page.rows.last;
      }
      for (final Map<String, Object?> row in rows) {
        final DateTime? at = DateTime.tryParse('${row['updated_at']}')?.toUtc();
        if (at != null && (newest == null || at.isAfter(newest))) newest = at;
      }
      // `total.skippedUpdatedAts` is shared across every table this run —
      // slice out only what this table's own apply call just added.
      final int skippedBefore = total.skippedUpdatedAts.length;
      switch (table) {
        case SyncTable.recordings:
          await _applyRecordings(rows, localRecordings, total);
        case SyncTable.projects:
          await _applySimple<Project>(
            table,
            rows,
            SyncRowCodec.projectFromRow,
            SyncRowCodec.project,
            _applier.upsertProjects,
            _applier.deleteProject,
            total,
            tombstonedIds,
          );
        case SyncTable.clipboardItems:
          await _applySimple<ClipboardItem>(
            table,
            rows,
            SyncRowCodec.clipboardItemFromRow,
            SyncRowCodec.clipboardItem,
            _applier.upsertClipboardItems,
            _applier.deleteClipboardItem,
            total,
            tombstonedIds,
          );
        case SyncTable.revisions:
          await _applyRevisions(rows, total);
        default:
          break;
      }
      // Hold the cursor at the oldest skipped row's `updated_at`, if this
      // table skipped any: `newest` above already includes a row this
      // build could not decode, so advancing the cursor past it would
      // never re-offer it except when it changes again on the server. The
      // lag-window re-read (Pull's own doc comment) makes re-pulling the
      // same row on every run safe.
      for (int i = skippedBefore; i < total.skippedUpdatedAts.length; i++) {
        final DateTime skippedAt = total.skippedUpdatedAts[i];
        if (newest == null || skippedAt.isBefore(newest)) newest = skippedAt;
      }
      if (newest != null) _bookkeeping.setCursor(table.serverName, newest);
    }
    // Mirror the cursors to the server's sync_state row for this device so a
    // reinstall can see where its predecessor stopped. Versioned like any
    // other row; a conflict here is harmless and just counted.
    if (s.device['id'] is String) {
      final String deviceId = s.device['id']! as String;
      final _Outbox syncStateOutbox = _Outbox(SyncTable.syncState, {
        for (final SyncTable t in _tablesToPull)
          '$deviceId/${t.serverName}': <String, Object?>{
            'device_id': deviceId,
            'table_name': t.serverName,
            'pulled_through': _bookkeeping.cursor(t.serverName)?.toIso8601String(),
          },
      });
      final _PushOutcome mirrored = await _pushTable(syncStateOutbox);
      if (mirrored.conflictRows.isNotEmpty) {
        final int conflictsBefore = total.conflicts;
        await _resolvePushConflicts(
          SyncTable.syncState,
          mirrored.conflictRows,
          localRecordings,
          tombstonedIds,
          syncStateOutbox.rows,
          total,
        );
        total.conflicts +=
            mirrored.conflicts - (total.conflicts - conflictsBefore);
      } else {
        total.conflicts += mirrored.conflicts;
      }
    }
  }

  /// Adds [rows]' tombstones that will actually remove a local file to the
  /// run's budget and answers whether deletes from this batch are held. One
  /// for a row this device never had is a no-op and says nothing about the
  /// blast radius. Cumulative within the run, so splitting a bulk delete
  /// across a conflict batch and pulled pages cannot slip under the
  /// threshold. An earlier batch that was within budget is not
  /// retroactively held.
  bool _countPresentTombstones(
    List<Map<String, Object?>> rows,
    Map<String, Recording> local,
  ) {
    final int present = rows
        .where((Map<String, Object?> r) => r['deleted_at'] != null && local.containsKey(r['id']))
        .length;
    _presentTombstonesThisRun += present;
    return _presentTombstonesThisRun > _tombstoneHoldThreshold;
  }

  /// [hold], when given, is a decision the caller already made for a larger
  /// batch these rows belong to (see `_resolvePushConflicts`); the rows are
  /// then not counted again.
  Future<void> _applyRecordings(
    List<Map<String, Object?>> rows,
    Map<String, Recording> local,
    _PullOutcome out, {
    bool? hold,
  }) async {
    final Map<String, SyncRowState> known = _bookkeeping.loadTable(
      SyncTable.recordings.serverName,
    );
    final bool holdDeletes = hold ?? _countPresentTombstones(rows, local);
    final List<Recording> upserts = [];
    final List<RecordingRevision> revisions = [];
    final List<SyncConflictDetail> conflictDetails = <SyncConflictDetail>[];
    // (id, version, hash, sealed) — the actual `_bookkeeping.put` calls are
    // deferred until after `upsertRecordings` returns, below, so a repository
    // write failure (e.g. `IndexUnreadableException`) never leaves
    // bookkeeping claiming a version the local index does not actually hold.
    final List<(String, int, String, bool)> pendingBookkeeping = [];
    for (final Map<String, Object?> row in rows) {
      final String? id = row['id'] as String?;
      if (id == null) {
        _recordSkip(row, out);
        continue;
      }
      if (!isSafeRecordId(id)) {
        // Dropped, not skipped: no build will ever decode this id, so holding
        // the cursor on it (what `_recordSkip` does for a row a newer build may
        // read) would stall the table behind one bad row (#292).
        out.skipped++;
        continue;
      }
      final int serverVersion = row['version'] is int ? row['version'] as int : 0;
      final Recording? mine = local[id];
      final SyncRowState? state = known[id];
      final bool dirty = mine != null &&
          (state == null ||
              SyncRowCodec.hash(SyncRowCodec.recording(mine)) != state.pushedHash);

      if (row['deleted_at'] != null) {
        if (mine == null) {
          _bookkeeping.remove(SyncTable.recordings.serverName, id);
          known.remove(id);
          continue;
        }
        // Revisions before the delete — HISTORY must show what was thrown
        // away before the row (and its source file) are gone.
        final List<RecordingRevision> lost = dirty
            ? _overwritten(mine, null)
            : <RecordingRevision>[];
        if (dirty) {
          if (lost.isNotEmpty) await _applier.appendRevisions(lost);
        }
        await _applier.deleteRecording(id, hold: holdDeletes);
        out.tombstones++;
        if (holdDeletes) out.tombstonesHeld++;
        if (dirty) {
          out.conflicts++;
          out.details.add(
            SyncConflictDetail(
              table: SyncTable.recordings.serverName,
              id: id,
              resolution: SyncConflictResolution.serverDeleted,
              overwrittenFields: [
                for (final RecordingRevision revision in lost) revision.field,
              ],
            ),
          );
        }
        _bookkeeping.remove(SyncTable.recordings.serverName, id);
        known.remove(id);
        // Prevent a later apply pass in this same run (the lag-window
        // re-read, or a second push-conflict batch) from deleting again.
        local.remove(id);
        continue;
      }
      if (state != null && serverVersion <= state.serverVersion) continue; // already have it
      final Recording? theirs = SyncRowCodec.recordingFromRow(row, local: mine);
      if (theirs == null) {
        _recordSkip(row, out);
        continue;
      }
      // Sealed -> unsealed is a downgrade (#377): a row that opened in
      // plaintext for an id this device last saw sealed is refused untouched
      // and counted. Bookkeeping keeps `sealed`, so a later sealed version
      // applies normally. (A row still carrying its envelope never reaches
      // here: the codec refused it above and the cursor is held.)
      final bool wasSealed = row[syncRowSealedMarker] == true;
      if (state?.sealed == true && !wasSealed) {
        out.noteDowngrade(SyncTable.recordings.serverName, id);
        continue;
      }

      // Transcript never shrinks — decided before the conflict diff below,
      // so a transcript the rule kept is never itself reported as an
      // overwritten field. An empty local transcript counts as absent:
      // there is nothing to protect.
      Recording next = theirs;
      final String? mineTranscript = mine?.transcript;
      final bool transcriptShrinks = mineTranscript != null &&
          mineTranscript.isNotEmpty &&
          (theirs.transcript == null || theirs.transcript!.length < mineTranscript.length);
      if (transcriptShrinks) {
        next = theirs.copyWith(transcript: mineTranscript);
      }

      if (mine != null && dirty) {
        final List<RecordingRevision> overwritten = _overwritten(mine, next);
        revisions.addAll(overwritten);
        conflictDetails.add(
          SyncConflictDetail(
            table: SyncTable.recordings.serverName,
            id: id,
            resolution: transcriptShrinks
                ? SyncConflictResolution.localTranscriptKept
                : SyncConflictResolution.serverApplied,
            overwrittenFields: [
              for (final RecordingRevision revision in overwritten)
                revision.field,
            ],
          ),
        );
      }

      final String hash;
      if (transcriptShrinks) {
        out.redirtied.add(next);
        hash = 'redirtied'; // hash mismatch on purpose
      } else {
        hash = SyncRowCodec.hash(SyncRowCodec.recording(next));
      }
      // Update the in-memory maps immediately so a later row in this same
      // page (a duplicate id) sees the fresh state; the persistent
      // bookkeeping write is deferred (see `pendingBookkeeping` above).
      known[id] = SyncRowState(
        serverVersion: serverVersion,
        pushedHash: hash,
        sealed: wasSealed,
      );
      local[id] = next;
      pendingBookkeeping.add((id, serverVersion, hash, wasSealed));
      upserts.add(next);
    }
    // Conflict revisions after the upsert, not before: a thrown
    // upsertRecordings must not leave a SYNC revision on disk for a row
    // that was never actually replaced — the next run would re-diff the
    // same overwrite and duplicate it. (A tombstone's revisions stay
    // before deleteRecording, above — HISTORY must show what a delete
    // threw away before the row is gone, and there is no "row never
    // replaced" case for a delete to undo.)
    if (upserts.isNotEmpty) {
      await _applier.upsertRecordings(upserts);
      out.pulled += upserts.length;
      out.conflicts += conflictDetails.length;
    }
    if (revisions.isNotEmpty) await _applier.appendRevisions(revisions);
    out.details.addAll(conflictDetails);
    for (final (id, version, hash, sealed) in pendingBookkeeping) {
      _bookkeeping.put(
        SyncTable.recordings.serverName,
        id,
        version,
        hash,
        sealed: sealed,
      );
    }
  }

  /// Counts a codec-skipped row and, when it carries a parseable
  /// `updated_at`, remembers it so `_pullAll` can hold that table's cursor
  /// at the oldest one instead of advancing past it — see finding 8.
  void _recordSkip(Map<String, Object?> row, _PullOutcome out) {
    out.skipped++;
    final DateTime? at = DateTime.tryParse('${row['updated_at']}')?.toUtc();
    if (at != null) out.skippedUpdatedAts.add(at);
  }

  /// One revision per field the server value replaces. `theirs == null` is a
  /// tombstone: every non-empty local field is recorded as lost. Mirrors
  /// `CaptureHistory.recordRevisions` field for field: same names, same
  /// `truncate`, same "a change out of an empty value is never recorded".
  List<RecordingRevision> _overwritten(Recording mine, Recording? theirs) {
    final DateTime at = _clock();
    RecordingRevision? diff(String field, String? from, String? to) {
      if (from == null || from.isEmpty || from == to) return null;
      return RecordingRevision(
        recordingId: mine.id,
        at: at,
        field: field,
        from: RecordingRevision.truncate(from),
        to: RecordingRevision.truncate(to),
        source: RevisionSource.sync,
      );
    }

    return <RecordingRevision?>[
      diff('title', mine.title, theirs?.title),
      diff('category', mine.category?.name, theirs?.category?.name),
      diff('summary', mine.summary, theirs?.summary),
      diff('tags', mine.tags.join(', '), theirs?.tags.join(', ')),
      diff('transcript', mine.transcript, theirs?.transcript),
    ].whereType<RecordingRevision>().toList();
  }

  /// Decodes each row, skips a decode failure, bookkeeps `(version, hash)`
  /// gated the same way `_applyRecordings` gates a plain replace, counts
  /// `pulled`, and hands the batch to the applier. A tombstone calls
  /// [delete] and removes bookkeeping instead of decoding.
  ///
  /// The hash is taken by re-encoding the decoded value through [encode] —
  /// never the raw pulled `row` — because Postgres `jsonb` reorders a nested
  /// map's keys on storage (`SyncRowCodec.hash`'s own doc comment). Hashing
  /// the raw row would make an unchanged pull look locally dirty on the next
  /// push and re-push it forever.
  ///
  /// [tombstonedIds] is shared across every call this run (push-conflict
  /// resolution, then the pull pass): once a row's tombstone is applied its
  /// `'<table>/<id>'` key is added, so a later call for the same id — the
  /// row is gone from bookkeeping, so nothing else marks it "already
  /// handled" — does not call [delete] a second time.
  Future<void> _applySimple<T>(
    SyncTable table,
    List<Map<String, Object?>> rows,
    T? Function(Map<String, Object?>) decode,
    Map<String, Object?> Function(T) encode,
    Future<void> Function(List<T>) upsert,
    Future<void> Function(String id) delete,
    _PullOutcome out,
    Set<String> tombstonedIds,
  ) async {
    final Map<String, SyncRowState> known = _bookkeeping.loadTable(table.serverName);
    final List<T> upserts = <T>[];
    // (id, version, hash, sealed) — deferred until `upsert` returns; see
    // `_applyRecordings`'s matching comment for why.
    final List<(String, int, String, bool)> pendingBookkeeping = [];
    for (final Map<String, Object?> row in rows) {
      final String id = SyncRowCodec.rowId(table, row);
      if (!isSafeRecordId(id)) {
        // Dropped without holding the cursor; see `_applyRecordings` (#292).
        out.skipped++;
        continue;
      }
      final String tombstoneKey = '${table.serverName}/$id';
      if (tombstonedIds.contains(tombstoneKey)) continue;
      final int serverVersion = row['version'] is int ? row['version'] as int : 0;
      final SyncRowState? state = known[id];
      if (state != null && serverVersion <= state.serverVersion) continue;
      if (row['deleted_at'] != null) {
        await delete(id);
        out.tombstones++;
        _bookkeeping.remove(table.serverName, id);
        known.remove(id);
        tombstonedIds.add(tombstoneKey);
        continue;
      }
      final T? decoded = decode(row);
      if (decoded == null) {
        _recordSkip(row, out);
        continue;
      }
      // Sealed -> unsealed is a downgrade; see `_applyRecordings` (#377).
      final bool wasSealed = row[syncRowSealedMarker] == true;
      if (state?.sealed == true && !wasSealed) {
        out.noteDowngrade(table.serverName, id);
        continue;
      }
      final String hash = SyncRowCodec.hash(encode(decoded));
      known[id] = SyncRowState(
        serverVersion: serverVersion,
        pushedHash: hash,
        sealed: wasSealed,
      );
      pendingBookkeeping.add((id, serverVersion, hash, wasSealed));
      upserts.add(decoded);
    }
    if (upserts.isNotEmpty) {
      await upsert(upserts);
      out.pulled += upserts.length;
    }
    for (final (id, version, hash, sealed) in pendingBookkeeping) {
      _bookkeeping.put(table.serverName, id, version, hash, sealed: sealed);
    }
  }

  /// Revisions are append-only: bookkeep each pulled row's id at version 0
  /// and skip ids already known, so `appendRevisions` never re-appends a
  /// line the repository already has.
  ///
  /// The id is keyed from the *decoded-then-re-encoded* row, never the raw
  /// pulled row: PostgREST renders a timestamp as `2026-09-21T08:00:00+00:00`
  /// while `SyncRowCodec.revision`'s own `_utc()` renders the same instant
  /// as `2026-09-21T08:00:00.000Z` (Dart's `toIso8601String()`). Keying by
  /// the raw string would never match the canonical id `_outboxes` bookkept
  /// when this device originally pushed the same revision, so every
  /// lag-window re-read would look unknown and get re-appended forever.
  Future<void> _applyRevisions(List<Map<String, Object?>> rows, _PullOutcome out) async {
    final Map<String, SyncRowState> known = _bookkeeping.loadTable(
      SyncTable.revisions.serverName,
    );
    final List<RecordingRevision> toAppend = [];
    final List<(String, String, bool)> pendingBookkeeping = [];
    for (final Map<String, Object?> row in rows) {
      final RecordingRevision? rev = SyncRowCodec.revisionFromRow(row);
      if (rev == null) {
        _recordSkip(row, out);
        continue;
      }
      final Map<String, Object?> canonical = SyncRowCodec.revision(rev);
      final String id = SyncRowCodec.rowId(SyncTable.revisions, canonical);
      if (known.containsKey(id)) continue;
      final String hash = SyncRowCodec.hash(canonical);
      // No downgrade check here: a known id is skipped above before it is
      // decoded, so an unsealed copy of a revision never replaces anything.
      final bool wasSealed = row[syncRowSealedMarker] == true;
      known[id] = SyncRowState(
        serverVersion: 0,
        pushedHash: hash,
        sealed: wasSealed,
      );
      pendingBookkeeping.add((id, hash, wasSealed));
      toAppend.add(rev);
    }
    if (toAppend.isNotEmpty) {
      await _applier.appendRevisions(toAppend);
      out.pulled += toAppend.length;
    }
    for (final (id, hash, sealed) in pendingBookkeeping) {
      _bookkeeping.put(
        SyncTable.revisions.serverName,
        id,
        0,
        hash,
        sealed: sealed,
      );
    }
  }
}

class _Outbox {
  const _Outbox(this.table, this.rows);
  final SyncTable table;
  final Map<String, Map<String, Object?>> rows;
}

class _PushOutcome {
  const _PushOutcome(
    this.applied,
    this.conflicts,
    this.skipped,
    this.conflictRows, {
    this.refusalReason,
  });
  final int applied;
  final int conflicts;
  final int skipped;

  /// The raw server rows `sync_push` returned as conflicts — the current
  /// server content for that id — so the caller can apply them the same way
  /// a pulled row is applied.
  final List<Map<String, Object?>> conflictRows;

  /// Set when `_pushTable`'s empty-outbox fuse tripped: nothing was pushed
  /// for this table, [applied]/[conflicts]/[skipped] are all zero, and
  /// [run] surfaces this as the overall run's `failureReason` once every
  /// other table has still had its turn.
  final String? refusalReason;
}

/// One run's pull/apply progress, mutated as each row is committed.
class _PullOutcome {
  int pulled = 0;
  int conflicts = 0;
  int tombstones = 0;
  int tombstonesHeld = 0;
  int skipped = 0;
  int get downgraded => downgradedKeys.length;

  /// `table/id` of every row refused as a downgrade this run. A push-conflict
  /// apply and the pull pass that follows it (the cursor is held) see the same
  /// server row, so the count is per row, not per refusal (#515).
  final Set<String> downgradedKeys = <String>{};
  void noteDowngrade(String table, String id) => downgradedKeys.add('$table/$id');
  final List<Recording> redirtied = <Recording>[];
  final List<SyncConflictDetail> details = <SyncConflictDetail>[];

  /// `updated_at` of each row a decode failure skipped this run, across
  /// every table the shared instance sees — `_pullAll` slices out the
  /// entries added during one table's own processing before folding them
  /// into that table's cursor. See `_pullAll`'s doc comment.
  final List<DateTime> skippedUpdatedAts = <DateTime>[];
}
