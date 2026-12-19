# Supabase sync

Outbox/inbox metadata synchronisation over Postgres. Slice 3 of #187 (schema
from #190); it replaced the Turso + Cloudflare R2 path, which #202 removed
together with its `augustyniak_sync_v1` QR pairing. Media
bytes follow through private Storage — slice 4, #198, see "Media" below — so
a pulled recording is metadata only until the Storage slot of the same run
fetches its source. This file is written to be read whole.

**Every signed-in device converges on the same metadata** — recordings,
segments, projects, clipboard items, revisions, devices, sync state —
without ever issuing `INSERT OR REPLACE`, without losing an edit silently,
and without weakening either durability invariant in the root `CLAUDE.md`.

## Change detection: a device-local ledger, not hooks

No hook at any mutation site and no new field on `Recording`. `sync_rows`
(`app_database.dart`) holds one row per synced id: `table_name`, `id`
(composite ids joined with `/`), `server_version` (the last version the
server acknowledged), `pushed_hash` (sha256 of the canonical row last
pushed), `sealed` (whether this device last saw the row inside an E2EE
envelope; absent or 0 means a legacy plaintext row — see "A sealed row never
comes back unsealed"). It is per install, not part of the backup archive, and never
appears in `recordings.json`.

At sync time each local row is canonicalised to the exact JSON the server
table stores (column names, ISO-8601 UTC, sorted keys) and hashed:

| local | `sync_rows` | outcome |
| --- | --- | --- |
| hash ≠ `pushed_hash` | any | dirty → push at `server_version + 1` (1 when absent) |
| hash = `pushed_hash` | present | clean, nothing to push |
| absent | present | locally deleted → push a tombstone (`deleted_at = now()`) at `server_version + 1` |

A crashed or partial push is harmless: the next run re-diffs and re-pushes
the same rows at the same versions, and the version gate below makes the
retry idempotent.

## One library, one account (#206)

The ledger and the cursors describe what *one* account's server holds. Without
an owner beside them, a second account signing in on the same device would
find already-pushed rows clean, receive a partial copy of the first library,
and pull its own rows into the same store. So `settings['sync.owner']`
(`{"id", "email"}`, `SyncRowsStore.readOwner`/`bindOwner`) binds the device to
one account, and `SyncBindingController.gate` runs at the top of every
Supabase run — inside `_performCloudSync`, **before** either resolver — so a
paused run resolves neither the transport nor the media store and cannot make
a push, pull or Storage call:

| `sync.owner` | condition | outcome |
| --- | --- | --- |
| the signed-in id | — | proceed |
| another id | — | paused; the Account card names the bound email |
| unreadable (not JSON, no string id) | — | paused, as a mismatch — never read as unbound |
| absent | `sync_rows` non-empty (synced before #206) | bind silently, proceed |
| absent | library empty | bind silently, proceed |
| absent | library has data | paused until UPLOAD THIS LIBRARY |

"Library empty" is the recordings, the projects and — only while clipboard
sync is on — the clipboard items: what the run would push. A gate that throws
pauses the run (`failureReason`), never `syncCloud`. Signed out, the gate is
never asked. UNBIND THIS DEVICE (`SyncRowsStore.unbind`) deletes `sync_rows`,
every `sync.cursor.*` key and `sync.owner` in one transaction and nothing
else; the next run on a non-empty library asks again. Moving a library from
one account into another is not offered. Known gap: an unbind while a run of
the bound account is in flight lets that run re-populate part of the ledger,
and the next run then binds silently to the same account as a pre-#206
device would. Tests: `test/sync/sync_binding_store_test.dart`,
`test/sync/sync_binding_controller_test.dart`,
`test/sync/sync_binding_wiring_test.dart`, and the card in
`test/widget/account_section_test.dart`.

## Transport: one RPC, version-gated, RLS intact

`sync_push(table_name, rows)` — `security invoker`, so the RLS policies from
#190 keep applying and the function can only ever touch the caller's own
rows. **`owner_id` is never read from the payload**: the column default
fills it and a trigger refuses any later change, so a client cannot push a
row it does not own no matter what it sends. `table_name` is validated
against the seven known names before it reaches `format()`.

**Derived fields ride `payload`, with no schema change.** `projectAuto` and
`suggestedRoute` (#248, `{kind, reason?, auto}`) are written to the capture
row's `payload` only while present, so an unchanged row hashes as before. The
cost is the one `projectAuto` already has: a client built before the key
existed does not know it, drops it on its next push, and so erases a remote
dismissal (`auto: false`) — the model may then propose that route again. Both
are advisory, so this is accepted rather than versioned.

Per row, the six versioned tables run an upsert gated `where version =
excluded.version - 1`; `revisions` runs `insert … on conflict do nothing` —
no version, no update grant, and a no-op is not a conflict. The RPC answers
`{applied, conflicts: [...server rows...], rejected: [...]}` — a conflict is
a well-formed row that lost the version race, a rejection is one the
function could not apply to its table at all (bad cast, missing column).
Batch size is 200 rows per call.

## The engine fuse: an empty outbox is refused, not swept

A versioned table whose outbox is entirely empty while `sync_rows`
bookkeeping for that table is not looks exactly like every row having been
deleted — and diffing an empty local snapshot against non-empty bookkeeping
would otherwise push a tombstone for every one of them. That premise is
almost always a bug upstream (an unindexed read, a controller constructed
against the wrong directory, a snapshot built before `initialize()`
finished) rather than the user actually deleting everything, so
`SyncEngine._pushTable` refuses the sweep instead of performing it: nothing
is pushed for that table, the row stays bookkept for the next run, and the
run's `failureReason` names the table and the row count refused. This is
the push-side analogue of the index's own "a shrink nobody announced is
backed up first" rule in the root `CLAUDE.md` — an empty local state is
never taken silently at face value against non-empty stored state. The fuse
is per table: one table tripping it does not cost a push on any other table
in the same run. It does not fire on a genuinely partial delete (some rows
still present, one gone) — that is the ordinary per-row tombstone path
above — only on the whole table going from non-empty bookkept to empty
outbox in one step.

**The fuse applies to `recordings` only.** That is the one table whose false
sweep deletes a source file on another device — the tombstone apply path
runs the real `deleteRecording`. `segments` is a child of `recordings`, and
is genuinely, legitimately empty for every single-fragment capture: deleting
the *only* multi-fragment recording in the library makes its segments outbox
go from non-empty bookkept to empty in one step, exactly like the false
positive above, but the parent `recordings` tombstone already covers those
children — a segments-only fuse would jam that table's push on every
subsequent run for no bug at all. `projects` and `clipboard_items` sweep
normally when empty too: their tombstones reach no source file on another
device, and a real "everything in this table is gone" run (the last project
deleted, `clearHistory()`) must be able to push it rather than refuse
forever. The one residual this leaves: deleting the last recording in the
library makes the *push* side report a refusal (`failureReason` names
`recordings`) until another capture exists to make the outbox non-empty
again — pull still runs in the same call, so nothing else in that run is
held back by it.

## Pull: server cursor with a lag window

Paged by 500, ordered `(updated_at, id)`:

```
updated_at >  cursor - 30s
and updated_at <= now() - 30s
```

`updated_at` is transaction-start time, so a push that commits after another
device's pull has read past its stamp would be skipped by a naive `updated_at
> cursor`. Re-reading the last 30 seconds each time covers any transaction
shorter than that; the upper bound keeps the window closed, so a row stamped
inside the last 30 seconds is picked up on the *next* run rather than
half-seen on this one. The version gate makes the overlap a no-op: an
already-applied row is clean and equal.

The cursor per table is the greatest `updated_at` seen — except when this
build skipped a row it could not decode, in which case the cursor holds at
that row's own `updated_at` instead of the newest one seen in the same
page, so the skipped row is re-offered every run until a build that can
decode it comes along (the lag-window re-read above is what makes that
repeat pull safe). Stored locally under `settings['sync.cursor.<table>']`
and mirrored to the server's `sync_state` row for this device, so a
reinstall can see where its predecessor stopped.

In every pulled table (recordings, projects, clipboard items), a row whose id
is not a safe path segment (`isSafeRecordId`, `core/security/record_id.dart`),
live or tombstone, is dropped and counted as skipped **without** holding the
cursor: no build will ever decode it, so holding the cursor on it would stall
every later row of the table (#292).

**Paging is keyset, not offset (#195).** Each page continues strictly
after the previous page's last `(updated_at, key…)` tuple
(`SupabaseSyncTransport.keysetFilter`), spelled out as a nested PostgREST
`or(updated_at.gt.T, and(updated_at.eq.T, k1.gt.V1), …)` because PostgREST
has no row-value comparison. Offset paging skipped a row: when another
device updated a row already returned on an earlier page, that row moved
later in the order, every row behind it shifted one position earlier, and
the row at the next page boundary was never read. With keyset paging the
moved row only moves itself. It is read again later in the same run if its
new `updated_at` is still inside the window, or on the next run through
the lag-window re-read. Every value in the filter is double-quoted, since
`revisions.field` and `sync_state.table_name` are free text. `updated_at`
is passed back exactly as the server returned it, so `eq` keeps
microsecond precision.

## Apply: through the owning controller, never a second writer

**The one rule a future change to this file must not break: apply never
writes underneath a controller that already owns the same state in
memory.** The retired Turso path wrote SQLite directly and then
`reloadFromStorage()` — which is exactly the index/mirror divergence the
durability machinery in the root `CLAUDE.md` exists to catch, and round 1 of
this slice's own review found the same class of bug twice more: a second
`RecordingsRepository`/`ProjectsRepository` instance, writing whatever the
pull side merged, underneath `RecordingsController`/`ProjectsController`'s
own in-memory list. Whichever controller's *own* next mutation persists
next — `_update`, `stopRecording`, `create`, `select` — rewrites its state
wholesale from that stale in-memory copy, silently reverting the pull, with
`sync_rows` already claiming the overwritten rows at the server's version so
they never even re-pull.

So `RepositorySyncApplier` (`features/sync/data/repository_sync_applier.dart`)
does not hold a `RecordingsRepository` or a `ProjectsRepository` at all —
only callbacks bound to the controller that owns each table:

- `applySyncedRecordings` → `RecordingsController.applySyncedRecordings`:
  merges the pulled batch into `_recordings` **in place**, then calls the
  controller's own `_persistAll()` — the same funnel `_update` and
  `stopRecording` use, including its `_saveInFlight` queue. A writer already
  between its own in-memory mutation and its own `_persistAll` when this
  runs is not undone: the merge happens synchronously, before either side's
  `_persistAll` actually reads `_recordings`, so whichever write goes second
  persists the union of both. `docs/architecture/persistence.md`'s
  `updateAll` (load-merge-write under one lock) was tried first and
  rejected — it protects against a *different* writer racing the repository
  underneath both controller and applier, but not against the controller's
  *own* queued writer resuming with a stale `_recordings`, which is the
  actual hazard here.
- `applySyncedProjects` / `applySyncedProjectDelete` →
  `ProjectsController.applySyncedProjects` / `.applySyncedProjectDelete`:
  the same shape — merge or remove against `_projects`, then `_save()`.
  `applySyncedProjectDelete` is `delete` itself, since a pulled tombstone
  needs nothing `delete` does not already do (unknown-id no-op included).
- `deleteRecording` is the controller's own locked removal path, as before
  — but now the applier checks `RecordingsController`'s own list
  (`recordingExists`) after calling it. `RecordingsController.deleteRecording`
  returns normally on a refusal (index unreadable, a source file that would
  not delete) rather than throwing, which is right for a button the user
  can press again — and exactly wrong for a sync tombstone read silently as
  success: without the check, the engine would bookkeep the row as gone and
  never retry it. A refusal throws `StateError` instead, which the engine's
  own `run()` surfaces as `failureReason`, and — because the throw happens
  before `_bookkeeping.remove` runs — leaves the row bookkept for a retry
  next time.
- `upsertClipboardItems` / `deleteClipboardItem` still go straight through
  `ClipboardRepository`, which is safe here on its own: its writes are
  already row-level (`addItem`/`updateItemText`/`deleteItem`), never a
  whole-list rewrite from a captured snapshot, so there is no second-writer
  hazard to close for this table.

For each pulled row, keyed by local hash state:

| local state | server row | action |
| --- | --- | --- |
| absent | live | insert; `sync_rows` ← (version, hash) |
| clean | live | replace; `sync_rows` ← (version, hash) |
| dirty | live, version = ours | ours is newer; leave it, the push side sends it |
| dirty | live, version > ours | **server wins.** Each overwritten field is appended as `RecordingRevision(source: RevisionSource.sync)`; then replace |
| any | `deleted_at` set | if dirty, write revisions first so HISTORY shows what was thrown away; then `SyncApplier.deleteRecording(id, hold:)` → `RecordingsController.applySyncedRecordingDelete` — the row is dropped, the source files go to `.trash/` rather than being unlinked; `sync_rows` row removed |

A pulled tombstone is the user's own intent from another device, not a cloud
failure, which is why it may touch the source file at all. It does **not**
unlink it (#304): a stolen session, a bad server or one bulk delete on one
device would otherwise wipe every device in a single cycle, with nothing on
this side corresponding to the index's second durability rule. The controller
moves the files into `<recordingsDir>/.trash/` as `<epochMs>-<name>` and
`RecordingsRepository.pruneTrash` removes them 30 days later
(`trashRetention`; run after each sync and once from `recoverOrphans`). There
is no restore button: restoring would push a row the server has already
tombstoned and lose it again. The bytes sit in `.trash/` for the user to copy
out by hand. The user's own delete button (`deleteRecording`) is unchanged and
still unlinks.

**Blast-radius cap.** `SyncEngine._applyRecordings` counts the tombstones whose
row this device actually holds (a tombstone for a row it never had removes
nothing). The count is cumulative **within one `run()`**: every recordings batch
adds to it, and once it passes `SyncEngine.defaultTombstoneHoldThreshold` (10,
a constructor parameter) every further delete in that run is applied with
`hold: true`. A batch is every page of one run's recordings pull (`_pullAll`
gathers the pages before applying), and the conflict rows returned by the push
draw on the same budget, so splitting a bulk delete across pages or across
push and pull does not slip under the cap. The conflict batch is applied first:
if it is within budget it is not held, and it is not retroactively held when
the pull then pushes the run's total over the threshold. The conflict batch is
applied one row at a time (so a failure part-way keeps only the outcomes that
landed), but its hold is decided once for the whole batch before the first row
— a batch of twelve present tombstones holds all twelve, not the last two. The
counter starts
over at the top of each run, so a slow drip of ten or fewer per run across many
runs is **not** covered; a rolling window needs persisted bookkeeping and is a
follow-up.

Held files land in `.trash/` as `held-<epochMs>-<name>`, which `pruneTrash`
never touches. The Queue shows "Another device deleted recordings · N files
kept in the recordings folder's .trash · CONFIRM removes them after 30 days"
with a CONFIRM button; `confirmHeldSyncDeletes` renames them to
`<nowMs>-<name>`, so the 30 days start at confirmation. The threshold is
absolute on purpose: a fraction of the library would let a large library lose
dozens of captures without a prompt. `SupabaseSyncResult.tombstonesHeld` counts
the held ones (they are still in `tombstonesApplied`) and the report says
"N removed (M held in trash)".

`trashArtifacts` is all or nothing, and every move — forward and the rollback
— goes through one primitive: `rename`, or copy-then-delete when `rename`
refuses (a source on another filesystem raises `EXDEV`). A copy that fails, or
whose source then refuses to delete, is removed again, so the bytes are in one
place whichever way it ends and a retried tombstone cannot stack a second copy.
If an artifact still cannot move, the ones already moved are put back through
the same primitive and the error is rethrown, so the kept row never points at
files already in `.trash/`. The primitive is injectable (`renameFile`) because
a single filesystem never refuses a `rename`; the tests force the refusal.

**Every `delete*` on `SyncApplier` tolerates an id it has never heard of** — a
tombstone for a row this device never had is a no-op, never a throw.

**A live push racing a tombstone always loses to the tombstone**: deletion
beats a concurrent edit. The editing device is still bookkept at the
version before the delete, so its own push of the edit conflicts —
`sync_push` returns the current (deleted) row, and that conflict is applied
through the same path as a pulled row above, so the editing device adopts
the tombstone and deletes locally on its next pull (or immediately, via the
conflict-resolution path in the same run). There is no path through the
engine where an edit lands on a row another device already tombstoned.

A pulled tombstone over a locally **dirty** recording (edited here since its
last push) counts as a conflict: `conflicts` goes up by one and the result
carries a `serverDeleted` detail naming the fields `_overwritten` recorded as
lost. Before the conflict report (#221) such a delete was counted only in
`tombstonesApplied`, so the same run now reports one more conflict per dirty
row it deletes. A tombstone over a clean row is still not a conflict.

**`transcript` never shrinks.** It accumulates per the segments rule
(`docs/architecture/capture-pipeline.md`) and a pull may never shorten it. A
server transcript shorter than the local one is a per-field conflict the
local side wins: the local transcript is kept, the row is marked dirty and
re-pushed. Every other field follows the table above.

Push runs first, then pull, then push again only if the pull marked rows
dirty (the transcript rule). Conflicts `sync_push` returns are applied
through the same table as pulled rows, in `SyncEngine._resolvePushConflicts`.

### The lost-write hazard `applySyncedRecordings` closes

`RecordingsController` keeps its own in-memory `_recordings` list, captured
into the `SyncSnapshot` once at the start of a run. The applier no longer
writes `recordings.json` on its own at all — `upsertRecordings` calls
`RecordingsController.applySyncedRecordings(upserts)`, which merges the
pulled batch into `_recordings` **in place** (replace by id, insert new,
re-sort createdAt-desc) and then calls the controller's own `_persistAll()`.
A tombstone in the *same* run goes through `deleteRecording`, the
controller's other funnel onto the identical `_recordings` field — so an
upsert followed by an unrelated tombstone in one run sees the upsert's
merge before the tombstone's removal runs, never a stale copy.

The hazard this closes is not a second sync writer racing the repository —
it is the controller's **own** queued writer. `_update`/`stopRecording`
mutate `_recordings` and then `await _persistAll()`; `_persistAll()` itself
queues behind `_saveInFlight` when another write is already in progress. A
naive fix (apply straight through `RecordingsRepository`, then
`reloadFromStorage()`) loses exactly the write that was queued behind that
lock: `reloadFromStorage()` overwrites `_recordings` with whatever is on
disk *right now*, and the queued writer then resumes with its
already-captured, now-stale copy and persists it wholesale, silently
reverting both the sync pull and its own edit. `applySyncedRecordings`
mutates the same `_recordings` field every other writer mutates, so there
is nothing to go stale — whichever write's `_persistAll` runs second
persists the union of both. `test/sync/applied_recordings_concurrency_test.dart`
proves it against a deliberately slowed `saveAll`.

### Clipboard: opt-in (#302)

`clipboard_items` rides a run only when `AppSettings.syncClipboard` is on
(`SyncEngine(syncClipboard:)`, read per run from the controller's
resolver, off by default). The clipboard holds whatever was last copied,
and a source that did not mark its copy sensitive — see
`docs/architecture/clipboard.md` — is persisted in the clear, so the rows
that would ride are the ones most likely to be a password; and E2EE is
per-account opt-in, so "synced" and "sealed" are not the same fact. Off
means the table is neither pushed, swept nor pulled, and neither its
bookkeeping nor its cursor is touched, so turning it on later resumes from
where it stopped rather than re-sending the history. Turning it off does
**not** tombstone the rows pushed while it was on: a tombstone is applied
by every other device as a local delete, and the user asked to stop
syncing, not to lose the history everywhere. The `sync_state` row for
`clipboard_items` is simply not written while it is off.

### Clipboard: a known gap, accepted for this slice

`ClipboardRepository` has no collection-update method, so
`upsertClipboardItems` only ever applies `text`: an existing id gets
`updateItemText` when the pulled text differs, a new id gets `insertItem`. A
pulled row's `collections` are silently not applied — pre-existing
repository behaviour, not something this slice changed; fixing it needs a
new `ClipboardRepository` method and is out of scope here. A new id goes
through `insertItem`, not `addItem`: `addItem`'s adjacent-content dedupe
(same type, text and image path as the single most recent local entry)
silently drops a pulled item identical to the newest local one, while this
applier still bookkept it as applied — the next run then saw the id missing
from the outbox and pushed a tombstone for another device's row.
`insertItem` inserts by id with no dedupe and no-ops only when that id is
already present.

### Projects: the active id

The same lost-write class applies to `ProjectsController._projects` as to
`RecordingsController._recordings`, so the fix is the same shape:
`upsertProjects` calls `ProjectsController.applySyncedProjects(upserts)`,
which merges by id into `_projects` in place and then `_save()`s — the same
field the controller's own `create`/`update`/`select` mutate, so a pulled
project cannot be reverted by the user's next action reading a stale copy.
`deleteProject` calls `ProjectsController.applySyncedProjectDelete(id)`,
which is `delete` itself: deleting the active project reassigns to the
first remaining one, or to nothing when none remain; deleting any other id,
or one this device never had, leaves the active id untouched — the same
`_resolveActive` logic the delete button already runs, so a pulled
tombstone for the active project cannot leave `_activeProjectId` pointing
at a project that no longer exists.

### Projects: launch settings are device-local

A project row carries `name`, `repository_path`, the description, session
name, default agent and Command binding. It does **not** carry
`agentSettings` (extra arguments, initial prompt, skip-permissions).
`SyncRowCodec.project` strips them, `projectFromRow` ignores them when an
older build's row still has them, and `applySyncedProjects` keeps this
device's own settings for an id it already has (a new id gets none). A
backup archive is imported the same way. Two reasons: a row another device
or a hostile server wrote must not decide how an agent is started here, and
leaving them out keeps the row hash stable when they are edited, so a
local-only change never dirties the outbox. `repository_path` still syncs.

### History and mirror refresh

A sync run's `appendRevisions` writes through `RevisionsRepository.append`,
then `RecordingsController.syncCloud()` reloads the history and notifies the
editor. Overwritten values appear in HISTORY without restarting the app.

### A known staleness gap

`applySyncedRecordings` merges into `_recordings` and calls `_persistAll()`
directly — it does not go through `_update`, so a pulled upsert also
bypasses `_mirrorToVault` (the markdown mirror sees a pulled edit only once
`reloadFromStorage()` or the next full launch re-reads it) and the
gamification totals (`GamificationController` only ever
counts what `_update`/`stopRecording` etc. route through it — a pulled
capture is never double-counted, but it is also never counted at all on the
receiving device).

## Media: private Storage, verified before it lands

**The Config tab's BYOC S3 settings are not read here (#415).**
`mediaStoreResolver` always builds `SupabaseMediaStore`; `S3MediaStore` is
only used by the section's connection test, which the section labels as not
used by sync yet. Wiring it needs a decision first: how devices agree on which
store holds a row's media, what happens to media already uploaded, and
unsealing the secret through `usableS3SecretAccessKey`.

Slice 4 of #187 (#198). The second `CloudSyncCoordinator` slot, `syncMedia`,
runs after `syncSupabase`: the metadata pull is what adds
the rows whose sources it fetches, so it reads `_recordings` **at call time**,
never the `SyncSnapshot` the metadata slot captured before its pull. It is
wired only when `hasSupabase` is and `mediaStoreResolver` is non-null, and it
never triggers `reloadFromStorage()` — it writes source files, never the index
behind the controller's back.

**The bucket.** `captures`, private
(`supabase/migrations/20260923090000_capture_media_bucket.sql`). Object keys
are `<auth.uid()>/captures/<recording id>/<file name>`; `SupabaseMediaStore`
adds the owner prefix, and the bucket's `select`/`insert` policies compare
that first folder with `auth.uid()`, so a client can only reach its own
objects whatever key it sends. There is no `update` policy (objects are
write-once, so an upload can never replace a source another device already
verified) and no `delete` policy yet: a tombstoned capture's objects stay in
the bucket, private to their owner, until a later change removes them.
`supabase/tests/capture_media_bucket_test.sql` pins all of it.

**Step 0 — names only.** `SyncRowCodec.recordingFromRow` keeps only the
file name of every path a server row carries (`file_path`, `thumbPath`, each
segment's `filePath`) unless a local row already supplies this device's own
path. So an absolute path in `_recordings` was always written by this
device, and a row can never make it download to — or upload from — a
location of the row's choosing.
`artifacts` never arrive from a remote row at all: the codec keeps the local
row's list (empty for a new row), because the viewer reads whatever path an
artifact names and `AgentArtifactScanner` rediscovers them on the device that
ran the agent.

**Step 1 — re-root.** `RecordingsController._rerootSyncedPaths` points every
bare-name path a pull left behind (`SyncRowCodec.recordingFromRow` with no
local row) into this device's recordings directory — `filePath`, each stored
segment's `filePath`, `thumbPath` — keeping only the name
(`SyncPathPolicy.localFileName`), so a pulled row cannot point outside the
directory; a row whose paths do not actually change is left alone, so an
unusable name never costs an index rewrite per run. It is the `applySyncedRecordings` shape: an in-place merge into
`_recordings`, then `_persistAll()`. The codec basenames these paths on the
way out, so a re-rooted row hashes the same and is not re-pushed. It also
covers rows pulled by a build from before this slice.

**Step 2 — transfer.** `MediaSyncService` (`features/sync/domain/media_sync.dart`,
pure Dart over the `MediaObjectStore` seam) walks every segment of every
recording (`MediaSyncJob.forRecordings`, which skips unsafe ids and paths
that are still not absolute):

| local source | object | outcome |
| --- | --- | --- |
| present, non-empty | present | `unchanged` |
| present, non-empty | absent, local sha256 = `contentHash` | upload (`upsert: false`, sha256 in metadata) → `uploaded`; a racing duplicate counts `unchanged` |
| present, non-empty | absent, sha256 ≠ `contentHash` or none | `waiting` — never uploaded: the bucket is write-once, so a take still being finalised would pin the wrong bytes for every other device |
| absent | any, `contentHash` null, or the path lies outside the recordings directory | `unverifiable` — never downloaded |
| absent | absent | `waiting` — the capturing device has not uploaded yet; not a failure |
| absent | present | download → non-empty **and** sha256 = the synced `contentHash` → `.part` beside the target, flushed → the row still exists (`stillWanted`) → renamed → `downloaded`; otherwise `rejected`, nothing written |

A 429 is the one error waited out in place: `SupabaseMediaStore` maps it to
`MediaRateLimitedException`, and `MediaSyncService` retries that transfer up
to 4 attempts with 1 s, 2 s, 4 s waits (a `retryAfter`, when a store has one,
replaces the wait; none is capped above 30 s). The loop does not move on while
it waits. A transfer still limited after the last attempt counts `rateLimited`
(summary: `N transfers rate limited (HTTP 429)`), apart from `failed`, and
fails the slot. The delay is injected, so tests record it instead of waiting.

A transfer that throws is counted `failed` and the pass moves on, so one
object the server refuses (a size limit, a bad key) never holds back every
older capture behind it; only an unreachable store or a timeout ends the pass.
`SupabaseMediaStore` translates a lost connection into
`MediaStoreUnreachableException` in both shapes it arrives in — raw
(`package:http`'s `ClientException`, `SocketException`) and folded by
`storage_client` into a `StorageException` whose `statusCode` names the
original error type (`test/sync/supabase_media_store_test.dart`). The
`stillWanted` check exists because a capture deleted while its download was
in flight would otherwise be written back with no row, and `findOrphans`
would re-adopt it as a new capture at the next launch. It is asked before
the rename and again after it, and it treats an id `deleteRecording` is
still working on (`_deleting`) as gone, so a delete that overlaps the
rename cannot miss the file either. The `downloadRoot` check covers rows an
older build persisted with an absolute path before Step 0 existed: such a
row is still uploaded from, but never written to.

The hash a download is checked against is the row's own `contentHash`, which
travelled through the version-gated RPC — not the object's metadata. A
`rejected` download or a `failed` transfer fails the slot (`success` is false); `waiting` and
`unverifiable` only show in the counts. The report line is
`Storage: N uploaded · N downloaded · …`.

**Quarantine (#528).** An object this device could not decrypt would
otherwise be downloaded, fail and be counted again on every run. So
`MediaSyncService` remembers it in `MediaQuarantine`, the device-local
SQLite table `media_quarantine` (`SqliteMediaQuarantine`). It is never
synced and not in the backup archive.

- **What enters.** A download where the store threw `E2eeDecryptionException`
  and the transfer then ended on a verdict about the bytes: the failure
  stood (`failed`), or the raw read was `rejected`. A network error, a 429,
  a timeout or a stream that died on the way says nothing about the object,
  so that object is tried again next run. A raw read that lands removes the
  entry.
- **The key.** The entry stores the object key, the row's `contentHash` and
  the key fingerprint that `KeyedMediaStore.keyFingerprint()` reports
  (`EncryptedMediaStore`: an HKDF of the data key under its own domain;
  never logged, never sent). A store without a fingerprint, as in a
  plaintext run, never quarantines.
- **What skips.** A later run returns `quarantined` before it even asks the
  store whether the object exists. It counts apart from `failed`, does not
  fail the slot, and the report line says `N quarantined`.
- **What clears it.** Any of three events: another key (the fingerprint no
  longer matches), a new `contentHash` for the row, or RESET QUARANTINE in
  the Config tab's account card (`RecordingsController.resetMediaQuarantine`).
- **What it never does.** Delete, rewrite or upload the object.
- **Best-effort.** An error reading the table answers "not quarantined", and
  an error writing it is swallowed. Neither can cost a transfer.
- **Known limits.** One undecryptable read is enough, as the decision asks
  ("once per clearing event"). A body that arrives whole but wrong would
  therefore quarantine an object that is healthy, and only a reset would
  bring it back. TLS rules out a garbled body. A connection that closes
  before the declared length makes the HTTP client throw, which is the
  transient path, so that case is not quarantined. A reset made while a
  sync is running can be undone by that run's own failures; resetting
  again after it finishes clears them.

**Step 3 — hand-off.** When anything downloaded, `_performCloudSync` calls
`resumeInterruptedProcessing()` — after its own `reloadFromStorage()`, never
before, since a reload landing between the drain's in-memory update and its
persist would drop that write. That is the whole hand-off: the existing
funnel already filters by status, so a `completed` row pulled with its
transcript only gains a playable source, and a row pushed mid-pipeline
(`pendingTranscription`/`transcribing`) is now enqueued here — the guard in
`_enqueueProcessing` that refused it had only ever been waiting for this file.
Such a row is processed on both devices if both still hold it mid-pipeline;
the `transcript` never-shrinks rule settles the result.

One case the hand-off does not reach: appending a fragment to a pulled
`completed` row while one of its earlier fragments is still `waiting`. The
guard refuses the enqueue (every segment must be here) and the row keeps
`completed`, which the resume sweep does not pick up, so the new fragment is
not transcribed until something enqueues the row again.

**Downloads stream.** `MediaObjectStore.download` yields chunks and takes a
`maxBytes`; `SupabaseMediaStore` reads through `downloadStream`. The service
writes each chunk to the `.part` and into an incremental sha-256 as it
arrives, and refuses the object (`rejected`, nothing landed) as soon as it
crosses the row's `sizeBytes` — 2 GiB for a row an older build synced without
one. Under E2EE the inner ceiling is `maxBytes` plus the 28-byte envelope. That
path still holds one ciphertext copy and one clear copy in memory, because
AES-GCM authenticates the whole envelope: the row's `sizeBytes` (fallback
2 GiB) is the memory bound there, not a streaming one.

**Known gaps.** There is no resumable (TUS) transfer — #187's
resumable-transfer item stays open. Objects of a deleted capture are not
removed from the bucket yet.

## End-to-end encryption: the envelope

`EncryptedSyncTransport` and `EncryptedMediaStore` (`features/sync/data/`)
decorate the plain transport and the media store. On push a row's content
columns — `transcript`, `title`, `summary`, `tags`, `payload`, `category`
for recordings; `text`/`error` for segments; `text`/`preview`/`collections`
for clipboard items; `repository_path`/`payload` for projects;
`from_value`/`to_value` for revisions — are packed into one AES-256-GCM
envelope in `encrypted_payload` and sent null, so Postgres holds no content.
`devices` and `sync_state` carry none and pass through. The migration that
adds the columns is `20261006200000_e2ee_encrypted_payload.sql`;
`20261012090000_e2ee_revisions_payload_kdf_iterations.sql` adds the
revisions column and the KDF iteration count (#298).

**The wiring (#297).** `app.dart` builds one `E2eeService` next to the
`AuthController`, under the same condition (Supabase configured), and both
sync resolvers go through it: `syncTransportResolver` returns
`e2ee.wrapTransport(SupabaseSyncTransport(client), ownerId:, log:)` and
`mediaStoreResolver` returns `e2ee.wrapMediaStore(SupabaseMediaStore(...),
ownerId:)`. With a key held, those are the decorators; without one they are
the plain transport and store. The controller resolves both at the top of
`_performCloudSync`, before either slot runs and with no `await` between,
so the two slots of one run see the same key state and a run is never
half-sealed. The service follows the identity through
`E2eeService.followIdentity(userId)`, which the shell calls on every auth
change: the held key is dropped *before* the new user's is read from the
keyring (a user without a stored key never inherits the previous one), a
restore that lands after the identity moved on is discarded (a fast
sign-out cannot leave a key held), and a repeat call with the same id is a
no-op (the auth controller notifies on busy and error too). Two runs are
refused rather than served: one whose owner is not the followed user (the
gateway's identity moves before the auth controller notifies, so a run can
start as B while the service still holds A's key), and one that starts
while the followed user's key is still being read from the keyring (it
would leave in plaintext although a key exists). Both wrappers throw, and
`_performCloudSync` turns a throwing resolver into a failed Supabase slot
with the reason (`sync skipped: signed-in user changed`, `sync skipped:
encryption key still loading`) — never a plaintext run, never an error
out of `syncCloud`, which the launch and edit paths do not catch. The
next run tries again. The keyring read is time-boxed
(`E2eeService.keyringTimeout`, 10 s): a prompt that never answers counts
as "no key" rather than refusing every run for the session. `lock()` and
`forgetKey` end a restore in flight, so a key just locked cannot land a
moment later. Each resolver is called per run, so a key that
arrives later applies to the next run and never to one in flight.

**The passphrase flow (#317).** Whether an account is encrypted is a server
fact: one `user_e2ee_settings` row per owner (`kdf_salt`, `kdf_algorithm`,
`key_check_hash`, `kdf_iterations`), read and inserted through
`E2eeSettingsStore` (`domain/e2ee_settings_store.dart`;
`SupabaseE2eeSettingsStore` in `data/`, insert-only, no client-side delete
because the table grants none). The row is insert-once at the database
level: `authenticated` has no UPDATE grant and no update policy (migration
`20261023011253_e2ee_settings_insert_once.sql`); a re-key would be a new
migration. `followIdentity` reads the keyring first
and, only when it holds nothing, asks the store — the answer is
`E2eeService.keyOnServer`: true, false, or null when the lookup failed or
timed out (`keyringTimeout` boxes it too). That splits "no key here" into
three states the Queue and the resolvers treat differently (plus the
unlocked one, with a key):

- **Plaintext unconfirmed** (`isPlaintextUnconfirmed`: `keyOnServer == false`
  and no confirmation) — the server answered "no row" on a device with no
  key. Runs are **refused** (`sync skipped: this device has no encryption
  key; confirm SYNC WITHOUT ENCRYPTION…`) under
  `QueueTab.unconfirmedBanner`, which offers `SET UP ENCRYPTION` and `SYNC
  WITHOUT ENCRYPTION`. "No row" is an answer a server can give falsely to
  hide an encrypted account, and the device has nothing local to contradict
  it, so a human has to see the banner once before plaintext leaves (#379).
  `E2eeService.confirmPlaintext()` is the opt-out; it is refused while the
  state is still being read, with a key held, or when the account is (or may
  be) encrypted.
- **Plaintext** (`isPlaintext`: `keyOnServer == false` and confirmed) — the
  account was never set up and the user said to sync anyway. Runs leave
  plain, with the `warn` line, under the red `QueueTab.notEncryptedBanner`
  and its `SET UP ENCRYPTION` button. The confirmation is a `'1'` under
  `ai.augustyniak.capture.e2ee.plaintext-ok.<userId>` in the OS keyring,
  read once by `followIdentity` (an error or timeout reads as "not
  confirmed", so a keyring that never answers asks again), so a relaunch
  keeps it and a reinstall asks again. It is cleared, in memory and in the
  keyring, whenever the account turns out encrypted: set-up or unlock here,
  a keyring key at sign-in, or the per-run re-check below finding a row
  another device wrote. The keyring write in `confirmPlaintext` is best
  effort and follows the in-memory flip: a failed write only means the next
  launch asks again. **No server, no confirmation:** with no settings store
  (tests, a build without Supabase) nothing can lie about the row, so the
  account counts as confirmed and runs go out as before; the shipped app
  always wires a `SupabaseE2eeSettingsStore` when Supabase is configured.
- **Locked** (`isLocked`: `keyOnServer != false`) — the account has a key
  this device lacks: a second device, a device after `LOCK` or `FORGET
  KEY`, or a device that could not reach the server to ask. Runs are
  **refused** (`sync skipped: encryption is locked on this device…`, or
  `…could not check whether this account is encrypted`), never let out in
  plaintext next to sealed rows under the same owner, under
  `QueueTab.lockedBanner` and its `UNLOCK` button. Unknown is treated as
  locked on purpose: "none" is the only answer that permits plaintext, so
  it has to come from the server. `UNLOCK` in that state opens the unlock
  form; `unlock` re-reads the row, and if the server now answers "none"
  the dialog turns into a set-up (`E2eeNotSetUpException`).

"None" is read once, at sign-in, and another device may set the account
up during the session. So the plain transport and store a plaintext run
gets are wrapped (`_PlaintextGuardTransport`, `_PlaintextGuardMediaStore`)
with one more row read in front of their first call: a row that appeared
since refuses the run (`sync skipped: encryption was set up on another
device…`) and flips the device to locked, and the Queue follows. The check
is per run, not per call — a row written while a run is already under way
lets that run finish plain, and the next one is refused. Only a "row
exists" answer moves the state: a lookup that fails refuses that run and
nothing more (an offline blip must not pin an account that never set up to
locked), and an answer that lands after a set-up or unlock went through is
dropped.

`E2eeService.enroll(passphrase)` is the set-up: derive a fresh salt and key,
**insert the row, then** write the keyring and hold the key — in that order,
so a failed insert leaves no key that could seal rows the server has no
parameters for, and as an insert rather than an upsert, so a device that
lost a race against another device's set-up gets
`E2eeSettingsConflictException`, becomes locked (the row exists, whoever
wrote it) and is switched to the unlock form instead of publishing a
second key over the first device's envelopes. An insert that fails any
other way (a timeout, a dropped connection) may have committed
server-side, so it leaves `keyOnServer` unknown — locked — until the next
read. `E2eeService.unlock(passphrase)` reads the row and derives with
*its* salt and iteration count; a wrong passphrase is
`InvalidE2eePassphraseException` and the device stays locked. Both take
no user id: the key binds to the followed identity and no other, and both
re-check after every `await` that the identity and generation captured at
entry still hold (`_checkStill`), so a key derived for A never lands while
B is signed in or after a sign-out. (`setupPassphrase` and
`unlockWithPassphrase`, the primitives without the row, are
`@visibleForTesting`: nothing in the app holds a key the server has no
parameters for.) The table grants its owner `update` as well, but this
client only ever inserts: an update would re-key the account and orphan
every envelope sealed under the first key. The UI is `showE2eePassphraseDialog`
(`presentation/e2ee_passphrase_dialog.dart`), opened from the Queue banner
and from the Account card's ENCRYPTION row, which also carries `LOCK` (drop
the key from memory for this session) and `FORGET KEY` (remove it from this
device's keyring too, after a confirmation). Set-up shows the loss warning
verbatim from the plan — nothing on the server can open an envelope, so
nobody can recover a forgotten passphrase — and needs the passphrase twice,
eight characters or more. **Rows already on the server in plaintext when a
key is set up stay plaintext until they are next edited**: the engine
pushes only changed rows, and this slice does not re-push the library. A
user who wants the back-catalogue sealed edits it, or sets up encryption
before the first sync; a one-time re-push is a separate change if it is
ever wanted.

None of this is silent. `E2eeService` is a `ChangeNotifier`, and the Queue
shows the matching banner (red, persistent, not tied to a run) for as long
as a signed-in user has no key here and no restore is in flight
(`isRestoring`; runs are refused meanwhile, so there is nothing to warn
about yet) — the launch sync and the edit-debounce sync open no panel, so a
line that only showed during a run would miss exactly the runs that leave
plaintext unattended. The sync status panel adds `ENCRYPTION · NOT
ENCRYPTED, notes and files leave in plaintext`, `ENCRYPTION · LOCKED, sync
paused until this device is unlocked` or `ENCRYPTION · end-to-end, sealed
on this device` for a signed-in user. And `wrapTransport` logs one `warn`
line through the controller's `LogSink` on every run it hands back plain,
so the Logs tab records each one. Tests:
`test/sync/e2ee_wiring_test.dart` drives the controller's Supabase slot
through the same resolver shape and reads the wire (sealed with a key,
plaintext without plus the warn line, the signed-in owner and the
controller's `LogSink` handed through, and a source pin on `app.dart`'s
wraps and `followIdentity`); `test/sync/e2ee_service_test.dart` covers A
to B without a key, restore from the keyring, the same-id no-op, the
late restore after sign-out, the two refused runs, and the passphrase
flow (set-up writes the row with the build's iteration count, unlock
right and wrong, the lost race leaving the device locked, the failed
insert leaving it unknown, the unanswered lookup, the per-run re-check
refusing a run once another device set up, a sign-out during set-up and
a user switch during unlock landing nothing, lock and forget leaving the
device locked);
`test/sync/supabase_e2ee_settings_store_test.dart` pins the row shape and
that a malformed row throws rather than reading as "no key";
`test/widget/queue_tab_test.dart` covers the banner appearing on sign-in,
the panel line, set-up from the banner with the loss warning shown first
and the next run sealed, a second device locked, refused and unlocked, a
lost race turning the dialog into an unlock, and an unanswered lookup
turning UNLOCK into a set-up once the server answers "none";
`test/widget/account_section_test.dart` covers the ENCRYPTION row, LOCK
and FORGET KEY.

Four rules, each with a test that fails when it is broken
(`test/sync/e2ee_cipher_test.dart`, `test/sync/encrypted_sync_transport_test.dart`,
`test/sync/encrypted_media_store_test.dart`, `test/sync/sync_row_codec_test.dart`):

- **Every envelope is bound to its place.** `E2eeCipher.seal` takes
  associated data and has no default for it. For a sync row it is the owner
  id, the table name and each key column's value, every part written
  `<length>:<value>` and newline-joined so no two contexts can spell the same
  bytes, with `revisions.at` parsed and re-encoded first because the device
  pushes Dart's `.000Z` and Postgres answers `+00:00`; for a media blob it is
  `<owner id>\n<object key>`, because the inner store prefixes the owner
  folder outside the cipher. The owner id is this device's signed-in user,
  never the row's `owner_id`, which is the server's word. A server that moves `encrypted_payload` between rows,
  tables or owners, or a blob between keys, gets an envelope that fails
  authentication — not one that decrypts into the wrong capture. The prefix
  is `enc:v2:`; `enc:v1:` carried no associated data, was never written by a
  release, and is refused.
- **A row that fails to open stays sealed and is skipped.** `_unsealRow`
  leaves `encrypted_payload` in place, logs one `warn` line through the
  `LogSink` it was given, and never applies a row whose content columns are
  the server's nulls. `SyncRowCodec` refuses any row that still carries an
  envelope (`_stillSealed`), so the engine counts it as a codec skip and
  holds the cursor at its `updated_at` exactly as for any other undecodable
  row. The row is **not** removed from the page: the engine continues keyset
  paging after the last row of the page it was handed, so dropping a row
  here would re-fetch it forever. A transport that *opened* a row removes
  the envelope, which is how the codec tells the two apart — and why an
  install without the key applies nothing rather than blanks.
- **A plaintext-era media object is read, hash-gated (#396).** The bucket is
  write-once, so an object uploaded raw before the account was enrolled stays
  raw, and a sealed device that pulls it cannot open it as an envelope
  (`unsealBytes` says `Envelope too short` or `Authentication failed`, which
  keeps a never-sealed object apart from a wrong key in the log).
  `EncryptedMediaStore.download` stays strict; it also implements
  `PlaintextFallbackMediaStore.downloadUnsealed`, which hands over the stored
  bytes. `MediaSyncService` asks for them only when `download` threw
  `E2eeDecryptionException` before yielding anything **and** its
  `mayReadPlaintext` callback allows it. That callback (`plaintextReadGate`)
  answers one of three `PlaintextRead` values from the recording's
  `sync_rows` entry: `always` for `sealed = 0`, `ifSizeMatches` for
  `sealed = 1`, `never` for an unknown id or any other key shape.
  **Behind a sealed row (#527)** the raw read is allowed only when the row
  carries a `sizeBytes` and the stored object is exactly that size: the read
  is capped at it, and a shorter object is `rejected`. A sealed object is the
  clear size plus `E2eeCipher.envelopeOverheadBytes`, so this tells an object
  uploaded raw before enrollment (whose row was later re-pushed sealed, and
  `sealed` never clears) from one sealed under another key. Without this an
  intact object that may be the only copy was refused for good. **It is not
  an authentication.** `content_hash` and `size_bytes` both travel outside
  the envelope (it holds only `text`/`error`), so a hostile server that
  forges both can still plant raw bytes under a sealed row: the owner
  accepted that trade-off over refusing forever. A row without `sizeBytes`
  is still never read raw behind a sealed row. Otherwise the failure stands
  and is logged as "not read raw". A foreign-key ciphertext behind a sealed
  row is 28 bytes over the cap, so it now ends as `rejected` rather than
  `failed`, after the raw-read `warn` line. When it does read raw it logs one
  `warn` line with the object key and recording id, and runs the bytes through the same
  stream-and-hash check as any download: they land only if they hash to the
  synced `contentHash`. A sealed object can never satisfy that (its bytes are
  the ciphertext), so a wrong key or a swapped blob ends as `rejected`, not
  as a source. Uploads are untouched: nothing is ever written unsealed by
  this path. Every failed or rejected transfer also logs one `warn` line
  (`Storage: <key> failed: …`) tagged with the recording id.
- **A sealed row never comes back unsealed (#377).** The envelope-less
  branch of `_unsealRow` exists for legacy plaintext rows, but on its own it
  would let a hostile server strip the envelope from a sealed row and write
  plaintext of its choosing. So `sync_rows.sealed` records what this device
  last saw: the transport sets the private `syncRowSealedMarker` key
  (`__sealed`) on every row it actually opened, and `SyncPushResult.sealed`
  reports that a push sealed its rows; the engine bookkeeps both. On apply
  (`_applyRecordings`, `_applySimple`, and so push-conflict rows too) a row
  whose bookkept state is `sealed` but which carries no marker is refused
  per row, **after** the codec has decoded it: no apply, no bookkeeping
  change, counted as `SupabaseSyncResult.downgraded`, and one `warn` line per
  run through the engine's `LogSink`. The cursor is not held, so the row is
  seen again only when it changes on the server. A row that still carries its
  envelope (decrypt failed, key rotated, device locked) never reaches that
  check: the codec refuses it, so it is skipped with the cursor held exactly
  as before, and only a row that opened in plaintext is a downgrade. Legacy rows (bookkept `sealed =
  0`) apply exactly as before, and the first sealed apply or push flips the
  flag. `revisions` has no refusal because a known id is skipped before it is
  decoded. The migration adds the column to existing databases with default 0.
  The flag is **sticky**: a plain push or a conflict adoption never clears it,
  and the only way back is the bookkeeping row going away. A refused
  push-conflict row leaves the local row dirty, so it re-conflicts and
  re-logs every run until the server row arrives sealed; that is accepted,
  nothing is corrupted. Tombstones carry no envelope by design, so an
  unmarked tombstone for a sealed id still deletes: a server can always
  withhold or delete rows, and this rule guards content, not presence. A
  plaintext *push* of a sealed-bookkept row is not refused here; that is the
  fresh-device decision in plan 007 Part B.
  **Maintenance:** every new synced table must set `sealed` on push and check
  it on pull; a table that forgets is a table the server can downgrade. A new
  codec decode in the engine without the check beside it is a regression.
- **The master key never meets AES, and the verifier is not the key.**
  `E2eeKeyDerivation` derives the master key from the passphrase with
  PBKDF2-HMAC-SHA256; `E2eeCipher.forMasterKey` HKDFs a data key from it
  under one `info` string and `computeKeyCheckHash` HKDFs the server-side
  check tag (`kc1:` + hex) under another. The tag stored in
  `user_e2ee_settings.key_check_hash` lets a second device confirm a
  passphrase before trusting the key it derived; it opens nothing.
- **The iteration count is data, not a constant.** It travels with the salt
  (`user_e2ee_settings.kdf_iterations`, range 1000..10000000 enforced by
  both the column constraint and `E2eeKeyDerivation`, default for pre-#298
  rows 100000) and `E2eeService.unlockWithPassphrase` derives with the
  stored count, never this build's default. The bound is what stops a
  hostile row from weakening the key or pinning the unlock for hours. A row
  whose check tag predates the `kc1:` prefix is reported as a legacy row to
  set up again, not as a wrong passphrase. The default for a new key is
  `E2eeKeyDerivation.defaultIterations` (600000, OWASP's PBKDF2-SHA256
  figure; about 1.5 s in pure Dart on a desktop, paid once per passphrase
  entry). A server-side verifier is an offline guess oracle by construction
  — anyone with database read can run the KDF against it — so the count is
  the only cost between a leaked row and the passphrase, and it has to be
  raisable without orphaning every existing key.

`test/sync/sync_engine_pull_test.dart` drives a still-sealed row and a
sealed tombstone through the engine: skipped and held, and deleted,
respectively. The pgTAP file `supabase/tests/e2ee_encrypted_payload_test.sql`
covers the columns, the push of a sealed revision and the iteration range. CI does not
run pgTAP; `supabase start && supabase db reset && supabase test db` does.

## Seam

```
lib/features/sync/
  domain/sync_transport.dart      SyncTransport (push, pull, cursor)
                                  DisabledSyncTransport — throws at use
  domain/sync_row_codec.dart      canonical JSON + hash per table
  domain/sync_engine.dart         diff, apply, conflict rules (pure Dart)
                                  SyncApplier — the pull-side interface
  domain/sync_snapshot.dart       SyncSnapshot, SupabaseSyncResult, SyncBookkeeping
  data/sync_rows_store.dart       SyncBookkeeping over sync_rows + settings cursors
  data/supabase_sync_transport.dart  PostgREST + the RPC — the only file that
                                  imports supabase_flutter
  data/repository_sync_applier.dart  SyncApplier over the real repositories
  domain/media_sync.dart          MediaSyncService, MediaSyncJob, MediaObjectStore
                                  DisabledMediaObjectStore — throws at use
  data/supabase_media_store.dart  the private `captures` bucket
  domain/e2ee_settings_store.dart E2eeSettingsStore (read, insert-only create),
                                  E2eePublicParams, E2eeSettingsConflictException
  data/e2ee_service.dart          E2eeService — the key, followIdentity, enroll,
                                  unlock, wrapTransport/wrapMediaStore
  data/supabase_e2ee_settings_store.dart  `user_e2ee_settings`, one row per owner
  presentation/e2ee_passphrase_dialog.dart  set-up / unlock dialog
```

`SyncEngine` is constructed with a `SyncTransport`, a `SyncBookkeeping`
(`SyncRowsStore(db.rawDb)`) and a `SyncApplier` — never the controller, so
the engine stays pure Dart and testable with an in-memory fake transport.
`run(SyncSnapshot)` returns a `SupabaseSyncResult` (`pushed`, `pulled`,
`conflicts`, conflict details without record content, `tombstonesApplied`,
`skipped`, `failureReason`; `success ==
failureReason == null`).

`CloudSyncCoordinator` runs `syncSupabase` first, because its pull may add
recording rows whose media `syncMedia` then fetches. `CloudSyncReport` carries
a `supabase` field beside `media`. On success, `message` separates item
conflicts from sync bookkeeping conflicts and lists up to five item IDs with
their resolution and overwritten field names. It reports the failure reason
on failure.

`RecordingsController` takes eight new constructor parameters, all
resolvers or seams and all null in every existing call site and every
pure-Dart test — `hasSupabase` in `_performCloudSync` requires every one of
the seven it checks (`appVersion` is optional, read into the `devices` row
only when present) **and** `!_indexUnreadable`, so a corrupt index keeps
the Supabase slot out entirely rather than handing the engine an empty
`_recordings` snapshot against non-empty bookkeeping — the controller-side
half of the same guard the engine fuse above is the push-side half of:

- `syncTransportResolver: SyncTransport Function(String ownerId, LogSink
  log)?` — a resolver, not a snapshot, the seam rule the root `CLAUDE.md`
  states once: a Config change only affects a run started afterwards, never
  one already in flight. Called once per run, together with
  `mediaStoreResolver` and before either slot starts, with the signed-in
  owner (an E2EE envelope is bound to it) and the controller's `LogSink`,
  so a row the decorator cannot open is reported in the Logs tab.
- `authGateway: AuthGateway?` — `currentIdentity != null` gates the whole
  slot.
- `projectsRepository`, `clipboardRepository` — read once per run to build
  the snapshot; not held by the applier (see Apply above).
- `syncDeviceId: Future<String?> Function()?` — resolves to
  `SettingsController.ensureSyncDeviceId()`, which is null when
  `SettingsController.initialize()` never actually loaded settings; the
  Supabase slot then reports `failureReason: 'sync skipped: settings
  unavailable'` rather than minting an id and persisting it over
  `AppSettings.empty`.
- `applySyncedProjects: Future<void> Function(List<Project>)?`,
  `applySyncedProjectDelete: Future<void> Function(String)?` — wired to
  `ProjectsController.applySyncedProjects`/`.applySyncedProjectDelete`; see
  Apply above.
- `appVersion: String? Function()?` — read into the `devices` row.
- `mediaStoreResolver: MediaObjectStore Function(String ownerId)?` — added
  with the Storage slot (see Media above); built per run for the signed-in
  user's id. Null keeps that slot out, and it is not one of the seven
  `hasSupabase` checks.

Device identity: `AppSettings.syncDeviceId`, a uuid generated once by
`SettingsController.ensureSyncDeviceId()` and persisted through that
controller — **never** written directly from a bare `SettingsRepository`
elsewhere, because `SettingsController` is `settings.json`'s single writer
and holds its own `AppSettings` snapshot; a second writer's save would be
silently dropped the next time the controller persists anything else. The
`devices` row (`SyncRowCodec.device(id, name, platform, appVersion)`, keyed
on that id) is hash-diffed like every other table, not upserted every run —
so `last_seen_at` only ever holds the timestamp of the run that first
inserted or last changed the row, not this run's time; a row per run would
be noise the server never reads back.

## Triggers

- SYNC NOW routes to Supabase when a session exists, alongside whatever
  legacy providers are configured — `RecordingsController.syncCloud()`.
- One run at launch when a session exists **and** the index is readable
  (`!controller.isIndexUnreadable`): `RecordingsPage._bootstrap()` calls
  `controller.syncCloud()`, `unawaited` and best-effort (the sink contract),
  deliberately placed *after* `recoverOrphans()` and every other
  index-writing step in that method — racing it against `recoverOrphans()`
  would be the same lost-write hazard `applySyncedRecordings` closes above,
  just against a different writer. `syncCloud()` runs the whole
  `CloudSyncCoordinator`, so the launch run covers both the metadata and
  the Storage slot, exactly as SYNC NOW does.
- A hand edit (any `_update` with `RevisionSource.user` — title, summary,
  text, category, project, tags, done) schedules a run `editSyncDelay`
  (2 s) later, restarted by each further edit, so a burst of blurs is one
  run. Signed out it schedules nothing. If a run is already in flight when
  the timer fires, it waits that run out and starts a fresh one: the
  in-flight run took its snapshot before the edit. Best-effort like the
  launch run — a failure leaves the row for the next run.
- A new capture schedules the same debounced run once it is persisted, so
  another device sees it without waiting for SYNC NOW. The hook is
  `_scheduleEditSync()` at the top of `_enqueueAfterPersist` (before its `try`,
  so a failed enqueue still pushes) and right after `_persistAll` in
  `captureScreenshot` and `_captureFromCamera`; `mergeSegments` schedules after
  its original-linking loop, whose edits would otherwise cause a second run. It
  is deliberately **not** in `_enqueueProcessing`: that funnel also serves
  `resumeInterruptedProcessing` after a pull, RETRY and `recoverOrphans`, and a
  push there would echo every pulled row back. `applySyncedRecordings` and the
  startup hash backfill never schedule either.
- Leaving the foreground (`paused`/`hidden`) calls
  `controller.flushPendingSync()`: a pending debounce is cancelled and the run
  starts now. iOS may still suspend before the upload ends; the next launch
  pushes what was left.
- A fingerprint written after the first push (`_computeContentHash`,
  `_refreshSegmentIdentity`) schedules one more run, because the hash is what
  lets another device fetch the media. A pulled row that already carries its
  hash schedules nothing.
- The dispatcher device (Config, Sync: `dispatcherDevice`, device-local, never
  synced) runs `controller.startDispatcherPoll` from the end of
  `RecordingsPage._bootstrap`: every `dispatcherSyncInterval` (2 min) on
  desktop, only signed in with a readable index, it calls `syncCloud()` and
  then `resumeUnfinishedOnDispatcher()`. The flag is read at every tick, so
  toggling needs no restart. Resume retries failed rows with no transcript
  (not "Cancelled by user") through `retryTranscription`, and enriches
  completed rows whose `category` is null while enrichment is configured;
  both only for rows created in the last 24 h and once per row per session. A
  failed row whose media has not landed is not marked, so it is retried after
  the media arrives. Known cost: if the phone enriched but never pushed, the
  host may enrich the same capture a second time.
- Phone-side completion (the transcript and enrichment a phone finishes after
  its capture push) is still not pushed except through these triggers: the
  hash follow-up, a later hand edit, the lifecycle flush, SYNC NOW or launch.
- Nothing runs signed out. Nothing blocks capture.

## Failure handling

- Any transport failure ends the run with `failureReason`; nothing local
  changes for that table. Tables are independent — a failure in
  `clipboard_items` does not roll back an applied `recordings` pull.
- A server row that fails to decode is skipped and counted, never fatal
  (degrade on load, per the root `CLAUDE.md`).
- Sync never marks a recording `failed`, never touches `status`, never
  deletes except through the tombstone rule above. `status` does travel
  verbatim on the wire — a row pushed mid-pipeline can arrive on another
  device as `pendingTranscription`/`transcribing` with no local media yet
  (see Media below) — so the mechanism that keeps this true is on the *receiving*
  end: `RecordingsController._enqueueProcessing`, the funnel behind
  `resumeInterruptedProcessing`, RETRY and every capture path, refuses —
  no status change — when any segment's source file is not on this device.
  See `docs/architecture/capture-pipeline.md`.
- `_cloudSyncInFlight` covers Supabase too — it guards `_performCloudSync`
  as a whole, so two SYNC NOW presses, or a SYNC NOW racing the launch run,
  never run two syncs at once.

## Tests

Pure Dart, in-memory fake transport: `test/sync/sync_engine_push_test.dart`,
`test/sync/sync_engine_pull_test.dart`, `test/sync/sync_row_codec_test.dart`,
`test/sync/sync_rows_store_test.dart`, `test/sync/supabase_sync_transport_test.dart`.
`test/sync/repository_sync_applier_test.dart` covers the wiring in this
file: merge-and-replace, an unknown id no-op for every `delete*`, the active
project id preserved and reassigned, clipboard existing-id-updates-text vs.
new-id-adds. `test/cloud_sync_coordinator_test.dart` covers the metadata
slot, the Storage slot's order and message, and a partial success.
`test/sync/media_sync_test.dart` covers `MediaSyncService` against an
in-memory bucket; `test/sync/media_sync_slot_test.dart` covers the slot
through `RecordingsController.syncCloud()` — re-root, download, hand-off,
rejection, upload. pgTAP for `sync_push` and the `captures` bucket lives in
`supabase/tests/`.
