import 'agent_artifact.dart';
import 'capture_category.dart';
import 'capture_instruction.dart';
import 'cleanup_proposal.dart';
import 'commitment.dart';
import 'capture_priority.dart';
import 'capture_segment.dart';
import 'capture_type.dart';
import 'proposed_action.dart';
import 'route_record.dart';
import 'suggested_route.dart';
import 'recording_tag.dart';

/// Generic processing state, not transcription-specific: `pendingTranscription`
/// and `transcribing` mean "queued" and "running" for whichever processor the
/// item's [CaptureType] resolves to (transcription, OCR, text passthrough).
/// The names are kept because renaming ripples through persisted JSON.
enum RecordingStatus {
  saved,
  pendingTranscription,
  transcribing,
  completed,
  failed,
}

/// One item in the queue. Despite the name this covers every [CaptureType] —
/// mic recordings, uploads, images, text notes and video — because they share
/// every field and the whole persistence stack is keyed on one list type.
class Recording {
  static final RegExp _sha256 = RegExp(r'^[0-9a-f]{64}$');

  const Recording({
    required this.id,
    required this.filePath,
    required this.createdAt,
    required this.durationMs,
    required this.status,
    this.sizeBytes = 0,
    this.contentHash,
    this.type = CaptureType.audioRecording,
    this.sourceMimeType,
    this.transcript,
    this.thumbPath,
    this.title,
    this.category,
    this.summary,
    this.priority,
    this.priorityReason,
    this.priorityBasis,
    this.cleanup,
    this.instruction,
    this.tags = const <String>[],
    this.projectId,
    this.projectAuto = false,
    this.suggestedRoute,
    this.proposedAction,
    this.proposedActionReason,
    this.proposedActionConfidence,
    this.commitments,
    this.error,
    this.isProcessedByUser = false,
    this.processedAt,
    this.routes = const <RouteRecord>[],
    this.artifacts = const <AgentArtifact>[],
    this.resurfaceAt,
    this.repeatEveryDays,
    this.isMerged = false,
    this.mergedInto,
    List<CaptureSegment>? segments,
  }) : _segments = segments;

  final String id;
  final String filePath;
  final DateTime createdAt;

  /// Length of the media track; `0` for images and text notes, which the UI
  /// suppresses rather than rendering `00:00`.
  final int durationMs;
  final RecordingStatus status;

  /// Size of the source artifact, measured during the same `length()` check
  /// that verifies the file is non-empty at capture time. `0` on legacy rows,
  /// where the card simply omits the size from its verification footer.
  final int sizeBytes;

  /// Lowercase hexadecimal SHA-256 of the immutable source artifact.
  ///
  /// Null means it has not been computed yet, which is valid for legacy rows
  /// and for a source that was unavailable when the best-effort backfill ran.
  /// This is an attribute used for cross-device duplicate detection; [id]
  /// remains the capture's identity and two rows may legitimately share it.
  final String? contentHash;

  /// Immutable identity, set at construction and never changed by the pipeline.
  final CaptureType type;

  /// Recorded at ingestion so uploads keep their identity (`image/png`,
  /// `audio/mpeg`). Null on legacy rows and on mic captures.
  final String? sourceMimeType;

  /// Processor output text: transcript, OCR result, or the note body. Nullable
  /// until processing completes; this is what the Queue search matches on.
  /// User-editable after processing (never touched by the pipeline once set by
  /// the user — edits and re-processing are distinct paths).
  final String? transcript;

  /// Path to a poster frame extracted from a video source. **Derived**, never
  /// the source: it is generated after the item is already persisted, it plays
  /// no part in the persist-before-process guarantee, and it is safe to lose —
  /// a missing or deleted poster costs a thumbnail, never a capture. Null on
  /// every non-video item, on legacy rows, and whenever the extraction failed.
  final String? thumbPath;

  /// Optional display name, set by the user or by the enrichment stage. Null on
  /// legacy rows and until named, in which case the UI names the item by type
  /// and time (`displayNameFor`) rather than by its uuid filename. Never set by
  /// processing.
  final String? title;

  /// What the item *is*, assigned by the enrichment stage and correctable by
  /// the user.
  ///
  /// **Null and [CaptureCategory.capture] are different states.** Null means
  /// enrichment never ran — no profile configured, or the call failed.
  /// `capture` means it ran and could not place the item. Collapsing them would
  /// make an unconfigured install indistinguishable from a failing model.
  final CaptureCategory? category;

  /// One-line gist from the enrichment stage. Null until enriched.
  final String? summary;

  /// How much this matters against the user's goals. Null means never ranked,
  /// which is a different fact from [CapturePriority.p3] — see the enum.
  ///
  /// Fill-only for enrichment, like [title] and [category]: a rank the user
  /// set is never overwritten by a re-run, and clearing it asks for a new one.
  final CapturePriority? priority;

  /// The model's one-line justification for [priority], citing the goal or
  /// rule it applied. Null whenever the user set the rank by hand — the
  /// model's argument was for a different answer.
  final String? priorityReason;

  /// Fingerprint of the profile ("soul") [priority] was judged against — see
  /// `EnrichmentContext.profileBasis`. Null when the user set the rank by
  /// hand, when no profile was sent, and on every row ranked before this
  /// existed. Comparing it with the current fingerprint tells a rank made
  /// under old goals from a current one.
  final String? priorityBasis;

  /// A cleaned-up transcript waiting for accept or reject (#258). Null means
  /// none was proposed, or the last one was accepted or rejected. Never read
  /// as the transcript: search, the vault and agent briefs all keep reading
  /// [transcript] until the user accepts.
  final CleanupProposal? cleanup;

  /// The capture rewritten as an instruction (#281). Null means none was
  /// written yet. Never read as the transcript — the clipboard and the detail
  /// views prefer it, everything else keeps reading [transcript].
  final CaptureInstruction? instruction;

  /// What the card shows and the copy buttons hand out: the [instruction]
  /// while it still describes the [transcript], the transcript otherwise. A
  /// stale instruction would paste text the user has since corrected.
  String get displayText {
    final CaptureInstruction? current = instruction;
    return current != null && current.matches(transcript)
        ? current.text
        : (transcript ?? '');
  }

  /// The capture's tags: one normalized list, no provenance. Enrichment may
  /// propose it and the user may rewrite it — see [RecordingTags].
  final List<String> tags;

  /// Optional executable context. Null keeps legacy and unassigned captures
  /// fully valid; projects live in their own store and are never embedded here.
  final String? projectId;

  /// True while [projectId] is a stamp nobody chose: copied from the active
  /// project at capture time, and open to the enrichment model's better
  /// answer. Any user edit flips it false, after which enrichment never moves
  /// the project. False on every legacy row.
  final bool projectAuto;

  /// Where enrichment proposed sending this capture. Null means enrichment
  /// never proposed; an explicit `none` means the model looked and would leave
  /// it on the desk. Only a model-written ([SuggestedRoute.auto]) value may be
  /// replaced by a later run, and none is written once the item has a route.
  final SuggestedRoute? suggestedRoute;

  /// The next step the model proposed. Null means never proposed; [review]
  /// means it looked and found nothing that fits. The reason and confidence
  /// exist only alongside an action.
  final ProposedAction? proposedAction;
  final String? proposedActionReason;
  final ProposedConfidence? proposedActionConfidence;

  /// Promises found in the capture (#251). **Null and empty are different
  /// facts**: null means enrichment never extracted any — it never ran, or the
  /// reply said nothing about them — and the key stays out of the JSON; an
  /// empty list means the model looked and found none. Each entry's state is
  /// user-owned: a re-run never reopens what the user marked done or dismissed
  /// (`mergeCommitments`).
  final List<Commitment>? commitments;

  final String? error;

  /// User-level state. This is intentionally separate from AI processing.
  final bool isProcessedByUser;
  final DateTime? processedAt;

  /// Where this capture has been sent, oldest first. Empty on every legacy row
  /// and on anything never routed.
  ///
  /// It is what turns [isProcessedByUser] from an assertion into a record: the
  /// bit says the user is finished with the item, and this says why. Routing
  /// the same capture twice appends rather than replaces — both deliveries
  /// happened, and the second does not undo the first.
  final List<RouteRecord> routes;

  /// Agent output artifacts, connected notes, or research results produced for
  /// this capture. Empty on legacy rows and captures without agent results.
  final List<AgentArtifact> artifacts;

  /// When a scheduled capture returns to the desk (#383). Until then it waits
  /// off the desk; afterwards it is simply back, read from the clock at every
  /// build — nothing ticks it down and nothing has to clear it.
  ///
  /// Null means never scheduled, and the key stays out of `recordings.json`
  /// so such a row serialises byte for byte as it did before this existed.
  final DateTime? resurfaceAt;

  /// Days between occurrences of a repeating capture, or null for one that
  /// does not repeat. When set, DONE does not close the item: it moves
  /// [resurfaceAt] forward by this many days and logs a closure for the
  /// occurrence. Always positive when present.
  final int? repeatEveryDays;

  /// True for a capture assembled from other captures. Persisted so a later
  /// retry can rebuild its ordered aggregate and run the required rewrite even
  /// after an offline session or restart.
  final bool isMerged;

  /// Id of the merged capture this one was combined into, or null. Set after
  /// the merge is persisted; the original is otherwise untouched. The key stays
  /// out of the JSON while null, so a legacy row serialises as it did before.
  final String? mergedInto;

  /// Waiting off the desk at [now]: scheduled for a moment still ahead.
  bool isScheduledAt(DateTime now) {
    final DateTime? at = resurfaceAt;
    return at != null && at.isAfter(now);
  }

  /// What the DESK view shows at [now]: open, and not waiting for a date.
  bool isOnDeskAt(DateTime now) => !isProcessedByUser && !isScheduledAt(now);

  /// The capture's source artifacts, oldest first, or null on every row that
  /// has never gained a fragment.
  ///
  /// Private and nullable for the same reason `AppSettings._shortcuts` is:
  /// **absent** and **present** are different facts. Absent means the capture
  /// is what it always was — one source — and the key stays out of
  /// `recordings.json`, so such a row serialises byte for byte as it did
  /// before this existed. Present is authoritative.
  final List<CaptureSegment>? _segments;

  /// Every source artifact, always at least one.
  ///
  /// A row with nothing stored synthesises its single segment from the
  /// top-level fields, which is what keeps every legacy row and every existing
  /// construction site of this class valid without a migration.
  List<CaptureSegment> get segments =>
      _segments ??
      <CaptureSegment>[
        CaptureSegment(
          index: 0,
          filePath: filePath,
          type: type,
          sourceMimeType: sourceMimeType,
          createdAt: createdAt,
          durationMs: durationMs,
          sizeBytes: sizeBytes,
          contentHash: contentHash,
          text: transcript,
        ),
      ];

  bool get hasStoredSegments => _segments != null;

  /// Whether any component can be played by the audio player. A merged note
  /// can start with text and still carry voice segments later in the timeline.
  bool get hasPlayableAudio =>
      segments.any((CaptureSegment segment) => segment.type.isPlayableAudio);

  /// A capture whose source is on disk with nothing read out of it yet.
  ///
  /// Distinct from `status == failed`, which says the processor ran and lost.
  /// This is the quieter case: an orphan `recoverOrphans()` re-adopted, or a
  /// take salvaged from a recorder that never returned from `stop()`. Either
  /// way the row is `saved` and no drain will ever pick it up on its own, so
  /// it is what both the startup sweep and the card's RETRY key on.
  bool get awaitsProcessing =>
      status == RecordingStatus.saved && (transcript ?? '').trim().isEmpty;

  /// Sum across segments. The persisted `durationMs` and `sizeBytes` keep
  /// describing segment 0 — they are the archive's deduplication contract —
  /// so the UI reads these instead.
  int get totalDurationMs => segments.fold(
    0,
    (int sum, CaptureSegment segment) => sum + segment.durationMs,
  );

  int get totalSizeBytes => segments.fold(
    0,
    (int sum, CaptureSegment segment) => sum + segment.sizeBytes,
  );

  /// One past the highest index in use, never the list length: a segment
  /// dropped by the sync path policy would otherwise hand the next append a
  /// file name that is already taken.
  int get nextSegmentIndex =>
      segments.fold(
        -1,
        (int highest, CaptureSegment segment) =>
            segment.index > highest ? segment.index : highest,
      ) +
      1;

  Recording copyWith({
    RecordingStatus? status,
    int? sizeBytes,
    String? contentHash,
    String? transcript,
    String? thumbPath,
    bool clearThumbPath = false,
    String? title,
    bool clearTitle = false,
    CaptureCategory? category,
    bool clearCategory = false,
    String? summary,
    bool clearSummary = false,
    CapturePriority? priority,
    bool clearPriority = false,
    String? priorityReason,
    bool clearPriorityReason = false,
    String? priorityBasis,
    bool clearPriorityBasis = false,
    CleanupProposal? cleanup,
    bool clearCleanup = false,
    CaptureInstruction? instruction,
    bool clearInstruction = false,
    List<String>? tags,
    String? projectId,
    bool clearProjectId = false,
    bool? projectAuto,
    SuggestedRoute? suggestedRoute,
    bool clearSuggestedRoute = false,
    ProposedAction? proposedAction,
    String? proposedActionReason,
    ProposedConfidence? proposedActionConfidence,
    bool clearProposedAction = false,
    List<Commitment>? commitments,
    String? error,
    bool clearError = false,
    bool? isProcessedByUser,
    DateTime? processedAt,
    bool clearProcessedAt = false,
    List<RouteRecord>? routes,
    List<AgentArtifact>? artifacts,
    DateTime? resurfaceAt,
    bool clearResurfaceAt = false,
    int? repeatEveryDays,
    bool clearRepeatEveryDays = false,
    bool? isMerged,
    String? mergedInto,
    List<CaptureSegment>? segments,
  }) {
    final ProposedAction? nextAction = clearProposedAction
        ? null
        : (proposedAction ?? this.proposedAction);
    return Recording(
      id: id,
      filePath: filePath,
      createdAt: createdAt,
      durationMs: durationMs,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      contentHash: contentHash ?? this.contentHash,
      type: type,
      sourceMimeType: sourceMimeType,
      status: status ?? this.status,
      transcript: transcript ?? this.transcript,
      thumbPath: clearThumbPath ? null : (thumbPath ?? this.thumbPath),
      title: clearTitle ? null : (title ?? this.title),
      category: clearCategory ? null : (category ?? this.category),
      summary: clearSummary ? null : (summary ?? this.summary),
      priority: clearPriority ? null : (priority ?? this.priority),
      priorityReason: clearPriorityReason
          ? null
          : (priorityReason ?? this.priorityReason),
      priorityBasis: clearPriorityBasis
          ? null
          : (priorityBasis ?? this.priorityBasis),
      cleanup: clearCleanup ? null : (cleanup ?? this.cleanup),
      instruction: clearInstruction ? null : (instruction ?? this.instruction),
      tags: RecordingTags.normalize(tags ?? this.tags),
      projectId: clearProjectId ? null : (projectId ?? this.projectId),
      projectAuto: projectAuto ?? this.projectAuto,
      suggestedRoute: clearSuggestedRoute
          ? null
          : (suggestedRoute ?? this.suggestedRoute),
      // A new action replaces its reason and confidence outright (null
      // included): they describe that answer, not the previous one.
      proposedAction: nextAction,
      proposedActionReason: nextAction == null
          ? null
          : (proposedAction != null
                ? proposedActionReason
                : (proposedActionReason ?? this.proposedActionReason)),
      proposedActionConfidence: nextAction == null
          ? null
          : (proposedAction != null
                ? proposedActionConfidence
                : (proposedActionConfidence ?? this.proposedActionConfidence)),
      commitments: commitments ?? this.commitments,
      error: clearError ? null : (error ?? this.error),
      isProcessedByUser: isProcessedByUser ?? this.isProcessedByUser,
      processedAt: clearProcessedAt ? null : (processedAt ?? this.processedAt),
      routes: routes ?? this.routes,
      artifacts: artifacts ?? this.artifacts,
      resurfaceAt: clearResurfaceAt ? null : (resurfaceAt ?? this.resurfaceAt),
      repeatEveryDays: clearRepeatEveryDays
          ? null
          : (repeatEveryDays ?? this.repeatEveryDays),
      isMerged: isMerged ?? this.isMerged,
      mergedInto: mergedInto ?? this.mergedInto,
      segments: segments ?? _segments,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'filePath': filePath,
    'createdAt': createdAt.toIso8601String(),
    'durationMs': durationMs,
    'sizeBytes': sizeBytes,
    'contentHash': contentHash,
    'status': status.name,
    'type': type.name,
    'sourceMimeType': sourceMimeType,
    'transcript': transcript,
    'thumbPath': thumbPath,
    'title': title,
    'category': category?.name,
    'summary': summary,
    // Omitted while unranked, so a row written before priority existed — and
    // every row never ranked since — serialises byte for byte as it did.
    if (priority != null) 'priority': priority!.name,
    if (priorityReason != null) 'priorityReason': priorityReason,
    if (priorityBasis != null) 'priorityBasis': priorityBasis,
    if (cleanup != null) 'cleanup': cleanup!.toJson(),
    if (instruction != null) 'instruction': instruction!.toJson(),
    'tags': tags,
    'projectId': projectId,
    // Omitted unless true, so a legacy row serialises byte for byte as before.
    if (projectAuto) 'projectAuto': true,
    // Omitted while null: "never proposed" is a different fact from `none`.
    if (suggestedRoute != null) 'suggestedRoute': suggestedRoute!.toJson(),
    // Omitted while null, so a row never proposed serialises as it always did;
    // reason and confidence only ever ride with an action.
    if (proposedAction != null) ...<String, dynamic>{
      'proposedAction': proposedAction!.name,
      if (proposedActionReason != null)
        'proposedActionReason': proposedActionReason,
      if (proposedActionConfidence != null)
        'proposedActionConfidence': proposedActionConfidence!.name,
    },
    // Omitted while null: "never extracted" is a different fact from `[]`.
    if (commitments != null)
      'commitments': commitments!.map((Commitment c) => c.toJson()).toList(),
    'error': error,
    'isProcessedByUser': isProcessedByUser,
    'processedAt': processedAt?.toIso8601String(),
    'routes': routes.map((RouteRecord route) => route.toJson()).toList(),
    'artifacts': artifacts.map((AgentArtifact a) => a.toJson()).toList(),
    // Both omitted while null, so an unscheduled row serialises byte for byte
    // as it did before scheduling existed.
    if (resurfaceAt != null) 'resurfaceAt': resurfaceAt!.toIso8601String(),
    if (repeatEveryDays != null) 'repeatEveryDays': repeatEveryDays,
    if (isMerged) 'isMerged': true,
    if (mergedInto != null) 'mergedInto': mergedInto,
    if (_segments != null)
      'segments': _segments.map((CaptureSegment s) => s.toJson()).toList(),
  };

  factory Recording.fromJson(Map<String, dynamic> json) {
    return Recording(
      id: json['id'] as String,
      filePath: json['filePath'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      durationMs: json['durationMs'] as int,
      // Absent on every row written before the card showed a size.
      sizeBytes: json['sizeBytes'] as int? ?? 0,
      // Absent on every row written before content fingerprints existed.
      contentHash:
          json['contentHash'] is String &&
              _sha256.hasMatch(json['contentHash'] as String)
          ? json['contentHash'] as String
          : null,
      status: RecordingStatus.values.byName(json['status'] as String),
      // Legacy rows have no `type`; unknown names from a newer build degrade
      // the same way rather than throwing.
      type: CaptureType.fromName(json['type'] as String?),
      sourceMimeType: json['sourceMimeType'] as String?,
      transcript: json['transcript'] as String?,
      // Absent on every row written before posters existed, and type-checked
      // rather than cast for the same reason as `summary`: a hand-edited
      // recordings.json holding a non-string here would otherwise throw out of
      // the whole load. A null poster is simply "no thumbnail".
      thumbPath: json['thumbPath'] is String
          ? json['thumbPath'] as String
          : null,
      title: json['title'] as String?,
      // Absent on every row written before enrichment existed. A missing value
      // stays null — "never enriched" — while a *present* unknown name degrades
      // to `capture`, the same forward-compatibility rule as `type`.
      // Type-checked, not cast, for the same reason as `tags` below: a
      // hand-edited recordings.json holding a number here would otherwise throw
      // out of the whole load and take every other recording with it.
      category: json['category'] is String
          ? CaptureCategory.fromName(json['category'] as String)
          : null,
      summary: json['summary'] is String ? json['summary'] as String : null,
      // Absent on every row written before ranking existed; an unknown name
      // from a newer build stays unranked rather than guessing a rank.
      priority: CapturePriority.tryName(json['priority']),
      priorityReason: json['priorityReason'] is String
          ? json['priorityReason'] as String
          : null,
      priorityBasis: json['priorityBasis'] is String
          ? json['priorityBasis'] as String
          : null,
      cleanup: CleanupProposal.fromJson(json['cleanup']),
      instruction: CaptureInstruction.fromJson(json['instruction']),
      // Reads the plain string list *and* the retired `{value, source}` form,
      // which is already on disk. Invalid entries degrade individually rather
      // than taking down the index.
      tags: RecordingTags.fromJson(json['tags']),
      projectId: json['projectId'] is String
          ? json['projectId'] as String
          : null,
      // Absent on every legacy row, which is user-owned: enrichment never
      // moves a project it did not stamp.
      projectAuto: json['projectAuto'] == true,
      suggestedRoute: SuggestedRoute.fromJson(json['suggestedRoute']),
      // Absent on every row written before proposals existed. A reason or
      // confidence with no action is an orphan and is dropped.
      proposedAction: ProposedAction.fromName(json['proposedAction']),
      proposedActionReason:
          ProposedAction.fromName(json['proposedAction']) == null
          ? null
          : ProposedAction.clampReason(
              json['proposedActionReason'] is String
                  ? json['proposedActionReason'] as String
                  : null,
            ),
      proposedActionConfidence:
          ProposedAction.fromName(json['proposedAction']) == null
          ? null
          : ProposedConfidence.tryName(json['proposedActionConfidence']),
      // Absent on every row written before commitments existed, and on every
      // row enrichment never extracted them for. Unreadable entries are
      // dropped one at a time, like `routes`.
      commitments: Commitment.listFromJson(json['commitments']),
      error: json['error'] as String?,
      isProcessedByUser: json['isProcessedByUser'] as bool? ?? false,
      processedAt: json['processedAt'] == null
          ? null
          : DateTime.parse(json['processedAt'] as String),
      // Absent on every row written before routing existed. Unreadable entries
      // are dropped one at a time rather than throwing out of the whole load —
      // the same rule `tags` and `category` follow.
      routes: RouteRecord.listFromJson(json['routes']),
      artifacts: AgentArtifact.listFromJson(json['artifacts']),
      // Absent on every row written before scheduling existed. Type-checked
      // rather than cast, like `summary`: an unreadable value degrades to
      // "not scheduled" instead of costing the whole load.
      resurfaceAt: json['resurfaceAt'] is String
          ? DateTime.tryParse(json['resurfaceAt'] as String)
          : null,
      repeatEveryDays:
          json['repeatEveryDays'] is int && (json['repeatEveryDays'] as int) > 0
          ? json['repeatEveryDays'] as int
          : null,
      isMerged: json['isMerged'] == true,
      mergedInto: json['mergedInto'] is String
          ? json['mergedInto'] as String
          : null,
      // An empty parsed list means every segment row was unreadable, which is
      // the same information as no list at all — fall back to synthesis rather
      // than to a capture with no sources.
      segments: switch (CaptureSegment.listFromJson(json['segments'])) {
        final List<CaptureSegment> parsed when parsed.isNotEmpty => parsed,
        _ => null,
      },
    );
  }
}

/// How many of [items] are off the desk at [now]: handed off, or waiting for
/// a date (#383). The queue's chip and the nav rail's progress both read
/// this, so the two counts cannot drift apart.
int countOffDesk(Iterable<Recording> items, DateTime now) =>
    items.where((Recording item) => !item.isOnDeskAt(now)).length;
