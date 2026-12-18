import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../../app/ui_kit.dart';
import '../../../core/sync/cloud_sync_coordinator.dart';
import '../../settings/domain/app_settings.dart';
import '../../connections/domain/daily_connections.dart';
import '../../connections/presentation/daily_connections_dialog.dart';
import '../../connections/presentation/daily_triage_controller.dart';
import '../../connections/presentation/daily_triage_dialog.dart';
import '../../costs/data/usage_repository.dart';
import '../../costs/domain/price_book.dart';
import '../../costs/domain/usage_event.dart';
import '../../projects/domain/project.dart';
import '../../projects/presentation/projects_controller.dart';
import '../../settings/domain/queue_density.dart';
import '../../sync/data/e2ee_service.dart';
import '../../sync/domain/media_sync.dart';
import '../../sync/domain/sync_snapshot.dart';
import '../../sync/presentation/e2ee_passphrase_dialog.dart';
import '../domain/agent_artifact.dart';
import '../domain/capture_category.dart';
import '../domain/capture_priority.dart';
import '../domain/capture_segment.dart';
import '../data/plugin_commitment_exporter.dart';
import '../domain/capture_type.dart';
import '../domain/commitment.dart';
import '../domain/commitment_list.dart';
import '../domain/recording.dart';
import '../domain/route_record.dart';
import '../domain/suggested_route.dart';
import 'agent_artifact_viewer_modal.dart';
import 'capture_focus_view.dart';
import 'card_parts.dart';
import 'commitments_dialog.dart';
import 'compact_queue_header.dart';
import 'handoff_sheet.dart';
import 'queue_list_row.dart';
import 'queue_priority.dart';
import 'queue_toolbar.dart';
import 'recording_card.dart';
import 'recording_editor.dart';
import 'related_section.dart';
import '../domain/related_captures.dart';
import 'recordings_controller.dart';

/// The five buckets from the design. They **partition** the queue: every item
/// matches exactly one of `queue`/`ready`/`failed`/`raw`, and `all` is their
/// union — which is what lets each chip carry a count that adds up.
enum RecordingFilter { all, queue, ready, failed, raw }

/// The *review* axis — deliberately not a sixth [RecordingFilter].
///
/// `Recording` carries two independent state axes: where the pipeline has got
/// to, and whether the user has dealt with the item. [RecordingFilter] covers
/// the first and partitions it; folding "have I dealt with this" into that row
/// would break the arithmetic that lets every chip's count add up, and would
/// claim a relationship between the two that does not exist. So they are two
/// rows that compose by intersection.
///
/// It exists because the header already promoted `CLEAR 27 / 28` to the
/// biggest number on the screen while offering no way to act on it: the queue
/// held every capture ever taken, and ticking one off changed a progress bar
/// and nothing else. [desk] is the default for that reason — it is what turns
/// the review toggle from decoration into the control that empties the list.
///
/// The names are the delegation vocabulary, not mail: a capture sits on the
/// user's [desk] until they decide who executes it, and leaves as [handedOff].
/// An inbox is what the world puts on you; this queue only ever holds your own
/// thoughts, so the arrow points the other way.
enum ReviewFilter { desk, handedOff, all }

/// The *capture type* axis — filters the queue by source media type.
enum CaptureTypeFilter { all, audio, image, text, video, file }

/// The original Phase-1 screen: header, review progress, search, status filters
/// and the capture list. Owns only view state; every mutation goes through
/// [RecordingsController].
class QueueTab extends StatefulWidget {
  const QueueTab({
    super.key,
    required this.controller,
    this.projects,
    this.initialProjectId,
    this.hasTranscriptionProfile = true,
    this.onConfigureModels,
    this.usageRepository,
    this.storagePrice = StoragePrice.defaults,
    this.onAppendRecording,
    this.onRecordNew,
    this.onAppendNote,
    this.onAppendUpload,
    this.density = QueueDensity.compact,
    this.onDensityChanged,
    this.sort = QueueSort.priority,
    this.onSortChanged,
    this.now = DateTime.now,
    this.dailyConnectionsService,
    this.exportCommitment = exportCommitmentWithPlugins,
    this.dailyTriage,
    this.e2ee,
    this.splitRatio = AppSettings.defaultQueueSplitRatio,
    this.onSplitRatioChanged,
    this.detailReadingWidth = AppSettings.defaultDetailReadingWidth,
    this.onDetailReadingWidthChanged,
    this.detailMetaWidth = AppSettings.defaultDetailMetaWidth,
    this.onDetailMetaWidthChanged,
    this.pageMaxWidth = AppSettings.defaultPageMaxWidth,
    this.mergeRecordings,
  });

  /// Whether cloud sync seals rows and files before they leave. Null where
  /// Supabase is not configured, so nothing here mentions encryption;
  /// non-null, a signed-in user without a key sees [notEncryptedBanner] or
  /// [lockedBanner] for as long as that holds, each with the button that
  /// ends it, and the sync panel names the state.
  final E2eeService? e2ee;

  /// Shown while signed in with no encryption key anywhere. Every sync run
  /// in that state — launch, edit-debounce or SYNC CLOUD — sends notes and
  /// files in plaintext, so the line stays up, not only during a run.
  static const String notEncryptedBanner =
      'NOT ENCRYPTED · cloud sync sends notes and files in plaintext; '
      'no encryption key on this device';

  /// Shown while signed in, the server says the account was never set up,
  /// and the user has not yet confirmed syncing without encryption. Runs are
  /// refused, not let out in plaintext, until SET UP ENCRYPTION or SYNC
  /// WITHOUT ENCRYPTION ends the state (#379): "no row" is an answer a
  /// server can give falsely, so a human has to see it once.
  static const String unconfirmedBanner =
      'NOT ENCRYPTED · cloud sync is paused until you set up encryption or '
      'confirm syncing without it';

  /// Shown while signed in to an encrypted account on a device without its
  /// key (a new install, or after LOCK). Runs are refused, not let out in
  /// plaintext, until the passphrase unlocks the device (#317).
  static const String lockedBanner =
      'ENCRYPTION LOCKED · cloud sync is paused until you unlock this '
      'device with your passphrase';

  /// Row height in the master list. Owned by settings; the toolbar's toggle
  /// writes back through [onDensityChanged], and a host that passes none
  /// draws no toggle.
  final QueueDensity density;
  final ValueChanged<QueueDensity>? onDensityChanged;

  /// The list order the tab opens in. Owned by settings so it survives a
  /// restart; a change writes back through [onSortChanged].
  final QueueSort sort;
  final ValueChanged<QueueSort>? onSortChanged;

  /// The clock the overdue count and the day headers read.
  final DateTime Function() now;

  final RecordingsController controller;

  /// Override for hosts that own the merge transaction. The app delegates to
  /// [RecordingsController.mergeRecordings].
  final Future<String?> Function(
    Iterable<String> ids, {
    bool closeOriginals,
  })?
  mergeRecordings;
  final DailyConnectionsService? dailyConnectionsService;

  /// Hands one commitment to the user's calendar. The plugin-backed share or
  /// save by default; a test passes a fake so no platform channel is touched.
  final Future<void> Function(Recording recording, Commitment commitment)
  exportCommitment;

  /// Null hides the TRIAGE action.
  final DailyTriageController? dailyTriage;
  final ProjectsController? projects;
  final String? initialProjectId;

  /// Add a further source artifact to the capture with the given id.
  ///
  /// Owned by the shell rather than run here: appending a recording has to
  /// reveal the Queue before the mic opens, and appending a note has to compose
  /// one — both are the shell's jobs, and the same ones the capture dock uses.
  /// Null on every host that has neither, which renders the editor as before.
  final ValueChanged<String>? onAppendRecording;
  final ValueChanged<String>? onAppendNote;
  final void Function(String id, CaptureType type)? onAppendUpload;

  /// Starts a new, unrelated recording from the capture view's RECORD button.
  /// The shell's own entry point, the one the capture dock calls; null on a
  /// host that cannot record, which hides the button.
  final VoidCallback? onRecordNew;

  /// Whether audio captured here has anywhere to be transcribed.
  ///
  /// **Defaults to true, and that default is the safe one.** The claim this
  /// flag makes is "your setup is unfinished", which is worth making only when
  /// the shell has actually looked at the settings; a caller that does not pass
  /// it (every existing widget test) must not have the first-run prompt
  /// invented for it. The shell answers `settings.activeProfile != null`.
  ///
  /// Deliberately narrower than "nothing is configured": a text note needs no
  /// profile at all, so this gates a message about *audio*, not about the app.
  final bool hasTranscriptionProfile;

  /// Takes the user to the Models tab. Null where there is no tab to go to, in
  /// which case the prompt still states the problem and simply offers no
  /// button — a control that does nothing is worse than no control.
  final VoidCallback? onConfigureModels;

  /// Null until the shell's database open resolves (or on a build that never
  /// opened one) — the editor's `COST` section reads through this the same way
  /// the Config tab's PRICING section does, and renders nothing while it is
  /// null rather than a section with no data behind it.
  final UsageRepository? usageRepository;

  /// What the capture's stored source costs to keep, per GB-month. Read off
  /// `AppSettings.storagePrice` by the shell, which already three-state-
  /// defaults to [StoragePrice.defaults] for an install that never overrode
  /// a rate.
  final StoragePrice storagePrice;

  /// Ratio of screen width allocated to the capture list in master-detail mode.
  final double splitRatio;
  final ValueChanged<double>? onSplitRatioChanged;

  /// Maximum reading measure for the detail panel.
  final double detailReadingWidth;
  final ValueChanged<double>? onDetailReadingWidthChanged;

  /// Width of metadata column in the detail panel on wide viewports.
  final double detailMetaWidth;
  final ValueChanged<double>? onDetailMetaWidthChanged;

  /// Maximum page content width.
  final double pageMaxWidth;

  @override
  State<QueueTab> createState() => _QueueTabState();
}

class _QueueTabState extends State<QueueTab> {
  RecordingFilter selectedFilter = RecordingFilter.all;
  CaptureTypeFilter selectedTypeFilter = CaptureTypeFilter.all;
  PriorityFilter priorityFilter = PriorityFilter.all;

  /// Seeded from [QueueTab.sort] and written back on change: unlike the
  /// filters, the order outlives a restart.
  late QueueSort queueSort = widget.sort;

  /// Narrows the desk to the captures [isOverdue] flags. Not persisted.
  bool overdueOnly = false;

  double? _localSplitRatio;

  double get effectiveSplitRatio => _localSplitRatio ?? widget.splitRatio;

  /// The master list's width for a Queue [width] wide, from the stored split.
  ///
  /// The note gets priority (#554): the list never takes so much that the
  /// detail panel drops below [_noteWithInspectorWidth], the width at which
  /// it shows the inspector beside 480 px of text. Without that cap a 0.49
  /// split at a 1440 px window left the note ~690 px and no inspector. A list
  /// already narrower than the cap keeps the ratio the divider set.
  double _masterListWidth(double width) {
    final double reserved = _noteWithInspectorWidth + _listHandleWidth;
    return (width * effectiveSplitRatio).clamp(
      360.0,
      math.max(360.0, math.min(width - 380.0, width - reserved)),
    );
  }

  static const double _noteWithInspectorWidth = 780;
  static const double _listHandleWidth = 9;

  void _handleSplitRatioDelta(double delta, double width) {
    if (width <= 0) return;
    final double currentWidth = _masterListWidth(width);
    final double targetRatio = AppSettings.clampQueueSplitRatio(
      (currentWidth + delta) / width,
    );
    if (widget.onSplitRatioChanged != null) {
      widget.onSplitRatioChanged!(targetRatio);
    } else {
      setState(() => _localSplitRatio = targetRatio);
    }
  }

  void _handleSplitRatioReset() {
    if (widget.onSplitRatioChanged != null) {
      widget.onSplitRatioChanged!(AppSettings.defaultQueueSplitRatio);
    } else {
      setState(() => _localSplitRatio = null);
    }
  }

  ReviewFilter reviewFilter = ReviewFilter.desk;
  String searchQuery = '';
  String? projectFilterId;
  final TextEditingController searchController = TextEditingController();

  /// The row currently in edit mode, if any.
  ///
  /// Kept here rather than inside the row because the controller notifies on
  /// every pipeline tick — a flag living in the card would survive that, but a
  /// card scrolled out of the list would not, and the mode would silently end.
  /// One id also enforces the rule that only one row is editable at a time,
  /// which keeps "where is my keyboard focus" answerable.
  ///
  /// It is also read by [_filter], which exempts this row from every filter for
  /// the reason stated there.
  String? editingId;

  /// The row the keyboard is on, if any. Null means "no row selected", which is
  /// the state the tab opens in — a selection the user did not ask for would
  /// make the first arrow press act on an arbitrary capture.
  ///
  /// An id rather than an index, for the same reason [editingId] is: the list
  /// re-sorts and re-filters under the user, and an index would silently move
  /// the selection onto whatever item slid into that slot.
  String? focusedId;

  void _setSort(QueueSort value) {
    setState(() => queueSort = value);
    widget.onSortChanged?.call(value);
  }

  /// The overdue filter counts desk captures only, so leaving the desk ends it
  /// rather than leaving a hidden filter narrowing another view.
  void _setReview(ReviewFilter value) {
    setState(() {
      reviewFilter = value;
      if (value != ReviewFilter.desk) overdueOnly = false;
    });
  }

  /// Ordinary focus opens one capture. This separate set is the material for
  /// a new, non-destructive combined capture.
  final Set<String> selectedForMerge = <String>{};
  bool _isMerging = false;
  String? _mergeError;

  /// The row a Shift+click range starts from: the last one toggled.
  String? _mergeAnchorId;

  /// The phone selects through a mode rather than a checkbox: it begins with a
  /// long-press and ends when the selection empties.
  bool _compactLayout = false;
  bool get _selectionMode => _compactLayout && selectedForMerge.isNotEmpty;

  void _toggleMergeSelection(String id, bool selected) {
    if (_isMerging) return;
    setState(() {
      _mergeError = null;
      _mergeAnchorId = id;
      if (selected) {
        selectedForMerge.add(id);
      } else {
        selectedForMerge.remove(id);
      }
    });
  }

  void _clearMergeSelection() {
    if (_isMerging) return;
    setState(() {
      selectedForMerge.clear();
      _mergeError = null;
    });
  }

  /// Adds every visible row between the anchor and [id], inclusive.
  void _selectMergeRange(String id) {
    if (_isMerging) return;
    final int to = _visible.indexWhere((Recording item) => item.id == id);
    final int from = _visible.indexWhere(
      (Recording item) => item.id == (_mergeAnchorId ?? focusedId),
    );
    if (to < 0 || from < 0) {
      _toggleMergeSelection(id, !selectedForMerge.contains(id));
      return;
    }
    setState(() {
      _mergeError = null;
      for (int i = math.min(from, to); i <= math.max(from, to); i++) {
        selectedForMerge.add(_visible[i].id);
      }
    });
  }

  void _selectAllVisible() {
    if (_isMerging) return;
    setState(() {
      _mergeError = null;
      selectedForMerge.addAll(_visible.map((Recording item) => item.id));
    });
  }

  /// A row click. In selection mode, or with Ctrl/Cmd (Shift for a range) on a
  /// wide layout, it selects instead of opening; [open] is the layout's own.
  void _tapRow(Recording item, VoidCallback open) {
    if (_selectionMode) {
      _toggleMergeSelection(item.id, !selectedForMerge.contains(item.id));
      return;
    }
    if (!_compactLayout) {
      final HardwareKeyboard keyboard = HardwareKeyboard.instance;
      if (keyboard.isControlPressed || keyboard.isMetaPressed) {
        _toggleMergeSelection(item.id, !selectedForMerge.contains(item.id));
        listFocus.requestFocus();
        return;
      }
      if (keyboard.isShiftPressed) {
        _selectMergeRange(item.id);
        listFocus.requestFocus();
        return;
      }
    }
    open();
  }

  /// Shows the captures in the order they will be merged and asks whether to
  /// close the originals. Cancelling keeps the selection.
  Future<void> _openMergePreview() async {
    if (_isMerging || selectedForMerge.length < 2) return;
    final List<Recording> picked = <Recording>[
      for (final String id in selectedForMerge)
        for (final Recording item in widget.controller.recordings)
          if (item.id == id) item,
    ];
    if (picked.length < 2) return;
    // Dart's sort is not stable; the index keeps equal timestamps in the order
    // they were selected.
    final List<int> order = List<int>.generate(picked.length, (int i) => i)
      ..sort((int a, int b) {
        final int byTime = picked[a].createdAt.compareTo(picked[b].createdAt);
        return byTime != 0 ? byTime : a.compareTo(b);
      });
    final List<Recording> ordered = <Recording>[
      for (final int i in order) picked[i],
    ];
    final bool? closeOriginals = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        bool close = true;
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setDialogState) =>
              AlertDialog(
                backgroundColor: Console.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: BorderSide(color: Console.border),
                ),
                title: Text(
                  'Merge ${ordered.length} captures',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                content: SizedBox(
                  width: 420,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Merged in this order, oldest first:',
                        style: ConsoleText.body.copyWith(color: Console.muted),
                      ),
                      const SizedBox(height: 8),
                      Flexible(
                        child: ListView(
                          shrinkWrap: true,
                          children: <Widget>[
                            for (int i = 0; i < ordered.length; i++)
                              Padding(
                                key: ValueKey<String>('merge-preview-$i'),
                                padding: const EdgeInsets.symmetric(
                                  vertical: 3,
                                ),
                                child: Row(
                                  children: <Widget>[
                                    SizedBox(
                                      width: 24,
                                      child: Text(
                                        '${i + 1}.',
                                        style: ConsoleText.cardMeta.copyWith(
                                          color: Console.muted,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: Text(
                                        displayNameFor(ordered[i]),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: ConsoleText.body,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                      CheckboxListTile(
                        value: close,
                        onChanged: (bool? value) =>
                            setDialogState(() => close = value ?? false),
                        title: Text(
                          'Mark originals done',
                          style: ConsoleText.body,
                        ),
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        dense: true,
                      ),
                    ],
                  ),
                ),
                actions: <Widget>[
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: const Text('CANCEL'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(close),
                    child: const Text('MERGE'),
                  ),
                ],
              ),
        );
      },
    );
    if (closeOriginals == null || !mounted) return;
    await _mergeSelected(
      <String>[for (final Recording item in ordered) item.id],
      closeOriginals: closeOriginals,
    );
  }

  Future<void> _mergeSelected(
    List<String> ids, {
    required bool closeOriginals,
  }) async {
    if (_isMerging || ids.length < 2) return;
    setState(() {
      _isMerging = true;
      _mergeError = null;
    });
    try {
      final String? mergedId = await (widget.mergeRecordings ??
          (Iterable<String> ids, {bool closeOriginals = false}) =>
              widget.controller.mergeRecordings(
                ids,
                closeOriginals: closeOriginals,
              ))(
        ids,
        closeOriginals: closeOriginals,
      );
      if (!mounted) return;
      if (mergedId == null) {
        setState(() {
          _mergeError = widget.controller.error ??
              'The selected captures could not be merged.';
        });
        return;
      }
      selectedForMerge.clear();
      _selectUnfiltered(mergedId);
    } catch (error) {
      if (mounted) setState(() => _mergeError = error.toString());
    } finally {
      if (mounted) setState(() => _isMerging = false);
    }
  }

  /// Phone DONE: closes every selected capture that is still open through the
  /// row check's own path, and ends the selection mode.
  Future<void> _markSelectedDone() async {
    if (_isMerging) return;
    final List<Recording> open = <Recording>[
      for (final Recording item in widget.controller.recordings)
        if (selectedForMerge.contains(item.id) && !item.isProcessedByUser) item,
    ];
    setState(() {
      selectedForMerge.clear();
      _mergeError = null;
    });
    for (final Recording item in open) {
      if (!mounted) return;
      await _toggleProcessed(item);
    }
  }

  /// Bring [capture] into view the way the layout opens one: selected beside
  /// the list on a wide screen (every filter cleared, so it cannot be hidden),
  /// its own page on a phone, the focus view in between. [edit] opens it in
  /// the editor where the layout allows, for a jump that started in one.
  void _revealCapture(Recording capture, {bool edit = false}) {
    final double width =
        context.size?.width ?? MediaQuery.sizeOf(context).width;
    if (width >= Console.masterDetailBreakpoint) {
      _selectUnfiltered(capture.id, edit: edit);
    } else if (width < Console.compactBreakpoint) {
      _openDetailPage(capture);
    } else {
      _openFocus(capture);
    }
  }

  /// Clears every filter so [id] cannot be hidden, then selects it.
  void _selectUnfiltered(String id, {bool edit = false}) {
    setState(() {
      reviewFilter = ReviewFilter.all;
      overdueOnly = false;
      selectedFilter = RecordingFilter.all;
      selectedTypeFilter = CaptureTypeFilter.all;
      projectFilterId = null;
      searchQuery = '';
      searchController.clear();
      focusedId = id;
      if (edit) editingId = id;
    });
  }

  /// Selects the voice note that Save just persisted. A phone stays on the
  /// list, while master-detail reveals the capture's live processing state.
  /// Filters are cleared only when they would hide the new row (#435).
  void _focusAddedCapture() {
    final added = widget.controller.addedCapture.value;
    if (added == null || !mounted) return;
    final Recording? capture = widget.controller.recordings
        .where((Recording item) => item.id == added.id)
        .firstOrNull;
    if (capture == null) return;
    final double width =
        context.size?.width ?? MediaQuery.sizeOf(context).width;
    final List<Project> projects =
        widget.projects?.projects ?? const <Project>[];
    final String? effectiveProjectFilterId =
        projects.any((Project project) => project.id == projectFilterId)
        ? projectFilterId
        : null;
    final bool hidden = _filter(<Recording>[
      capture,
    ], effectiveProjectFilterId).isEmpty;
    setState(() {
      // With no explicit selection the panel falls back to the first row,
      // which is about to be the new capture: pin the one it showed instead.
      if (width >= Console.masterDetailBreakpoint && focusedId == null) {
        focusedId = _visible
            .where((Recording item) => item.id != capture.id)
            .firstOrNull
            ?.id;
      }
      if (hidden) {
        reviewFilter = ReviewFilter.all;
        selectedFilter = RecordingFilter.all;
        selectedTypeFilter = CaptureTypeFilter.all;
        projectFilterId = null;
        searchQuery = '';
        searchController.clear();
      }
    });
    if (queueSort != QueueSort.newest) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_masterScroll.hasClients) return;
      _masterScroll.jumpTo(_masterScroll.position.minScrollExtent);
    });
  }

  Future<void> _openDailyConnections() async {
    final DailyConnectionsService? service = widget.dailyConnectionsService;
    if (service == null) return;
    final Map<String, String> projectNames = <String, String>{
      for (final Project project in widget.projects?.projects ?? <Project>[])
        project.id: project.name,
    };
    await showDialog<void>(
      context: context,
      builder: (BuildContext context) => DailyConnectionsDialog(
        service: service,
        captures: () => widget.controller.recordings,
        projectNames: projectNames,
        onOpenCapture: _revealCapture,
        onSelectCaptures: _selectForMerge,
      ),
    );
  }

  /// A suggested group becomes the queue's own selection, so MERGE and DONE
  /// act on it and the user can still add or drop a capture first.
  void _selectForMerge(List<String> ids) {
    final Set<String> live = <String>{
      for (final Recording item in widget.controller.recordings) item.id,
    };
    setState(() {
      _mergeError = null;
      selectedForMerge
        ..clear()
        ..addAll(ids.where(live.contains));
    });
  }

  Future<void> _openCommitments() async {
    final RecordingsController controller = widget.controller;
    await showDialog<void>(
      context: context,
      builder: (BuildContext context) => CommitmentsDialog(
        listenable: controller,
        captures: () => controller.recordings,
        onSetState: (String id, Commitment commitment, CommitmentState state) =>
            controller.setCommitmentState(id, commitment.key, state),
        onExport: (Recording recording, Commitment commitment) =>
            controller.exportCommitment(
              recording.id,
              commitment,
              widget.exportCommitment,
            ),
        onOpenCapture: _revealCapture,
      ),
    );
  }

  Future<void> _openDailyTriage() async {
    final DailyTriageController? triage = widget.dailyTriage;
    if (triage == null) return;
    await showDialog<void>(
      context: context,
      builder: (BuildContext context) => DailyTriageDialog(
        triage: triage,
        captures: () => widget.controller.recordings,
        onOpenCapture: _revealCapture,
        onSelectCaptures: _selectForMerge,
      ),
    );
  }

  /// Desktop completion feedback has to outlive the card: the default Desk
  /// filter removes a capture the moment its durable review write lands. The
  /// in-card spinner covers the write; this small overlay carries the result
  /// across that removal so the disappearing row reads as an outcome, not a
  /// glitch.
  final Set<String> markingDoneIds = <String>{};
  _DoneFeedbackState? doneFeedback;
  int _doneFeedbackSequence = 0;
  Timer? _doneFeedbackTimer;

  /// One-shot rebuild at the soonest future `resurfaceAt` (#383), so a
  /// scheduled capture returns to the desk at its moment rather than at the
  /// next unrelated repaint. It only wakes the build — which reads the date
  /// from the clock — and never counts anything down itself.
  Timer? _resurfaceTimer;

  /// The instant the current build filtered the desk at.
  DateTime _now = DateTime.now();

  /// Long waits are re-armed rather than held, so a laptop that slept through
  /// a date still wakes within a bounded span of it.
  static const Duration _maxResurfaceWait = Duration(hours: 1);

  void _armResurfaceTimer(List<Recording> all, DateTime now) {
    _resurfaceTimer?.cancel();
    _resurfaceTimer = null;
    DateTime? soonest;
    for (final Recording item in all) {
      final DateTime? at = item.resurfaceAt;
      if (item.isProcessedByUser || at == null || !at.isAfter(now)) continue;
      if (soonest == null || at.isBefore(soonest)) soonest = at;
    }
    if (soonest == null) return;
    Duration wait = soonest.difference(now) + const Duration(seconds: 1);
    if (wait > _maxResurfaceWait) wait = _maxResurfaceWait;
    _resurfaceTimer = Timer(wait, () {
      if (mounted) setState(() {});
    });
  }

  /// Whether the compact header's two panels are open *by the user's hand*.
  ///
  /// Not the whole answer: a panel whose control is engaged is forced open
  /// regardless, so a query or a status filter can never be the invisible reason
  /// the list is short. See [CompactQueueHeader]. Both are ignored in the wide
  /// forms, where the controls are always on screen.
  bool searchPanelOpen = false;
  bool filterPanelOpen = false;

  final FocusNode searchFocus = FocusNode();
  final FocusNode listFocus = FocusNode(debugLabel: 'queue-shortcuts');

  bool _isSyncing = false;
  CloudSyncProgress? _syncProgress;
  Timer? _syncStatusTimer;

  /// The master list's scroll position. Owned here, not by the list, so
  /// choosing a row — which rebuilds the whole tab — never moves the list.
  final ScrollController _masterScroll = ScrollController();

  /// Attached to the selected row only, so a keyboard move can bring it into
  /// view without the list having to know row heights.
  final GlobalKey _selectedRowKey = GlobalKey(debugLabel: 'queue-selected-row');

  /// What the last build showed, in order. Read by Mark done so the selection
  /// can step to the neighbour of a row the Desk filter is about to remove.
  List<Recording> _visible = const <Recording>[];

  /// Every visible capture's summed cost, refreshed once per [build] from
  /// `widget.usageRepository` — a single grouped query rather than one lookup
  /// per row. `_buildCard`/`_buildMobileRow` read it by id; a capture absent
  /// from it (no repository yet, or every one of its events unpriced) passes
  /// null through to `VerificationLine`, which renders `cost —`.
  Map<String, double> _costTotals = const <String, double>{};

  Future<void> _handleSync(
    BuildContext context,
    RecordingsController controller,
  ) async {
    if (_isSyncing) return;
    _syncStatusTimer?.cancel();
    setState(() {
      _isSyncing = true;
      _syncProgress = const CloudSyncProgress(CloudSyncStage.checking);
    });
    try {
      // Pull-to-refresh is one of the two moments Command outcomes are read
      // back — the other is the app coming to the foreground. Never a timer:
      // nothing here is worth a wake-up, and a phone polling a homelab on a
      // schedule spends battery with nobody waiting on the answer.
      unawaited(controller.refreshCommandOutcomes());
      final CloudSyncReport report = await controller.syncCloud(
        onProgress: (CloudSyncProgress progress) {
          if (mounted) setState(() => _syncProgress = progress);
        },
      );
      if (mounted) {
        setState(() => _syncProgress = CloudSyncProgress(
          CloudSyncStage.complete,
          supabase: report.supabase,
          media: report.media,
        ));
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(report.message),
            duration: report.supabase?.conflictDetails.isNotEmpty == true
                ? const Duration(seconds: 12)
                : const Duration(seconds: 4),
            backgroundColor: report.success && !report.hasItemConflicts
                ? Console.green
                : report.success || report.partialSuccess
                ? Console.amber
                : Console.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSyncing = false);
        _syncStatusTimer = Timer(const Duration(seconds: 12), () {
          if (mounted) setState(() => _syncProgress = null);
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    projectFilterId = widget.initialProjectId;
    widget.controller.addedCapture.addListener(_focusAddedCapture);
  }

  @override
  void didUpdateWidget(QueueTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sort != oldWidget.sort) {
      setState(() => queueSort = widget.sort);
    }
    if (widget.controller != oldWidget.controller) {
      oldWidget.controller.addedCapture.removeListener(_focusAddedCapture);
      widget.controller.addedCapture.addListener(_focusAddedCapture);
    }
    if (widget.initialProjectId != oldWidget.initialProjectId) {
      setState(() {
        projectFilterId = widget.initialProjectId;
      });
    }
    if (widget.splitRatio != oldWidget.splitRatio) {
      _localSplitRatio = null;
    }
  }

  @override
  void dispose() {
    widget.controller.addedCapture.removeListener(_focusAddedCapture);
    _syncStatusTimer?.cancel();
    _doneFeedbackTimer?.cancel();
    _resurfaceTimer?.cancel();
    searchController.dispose();
    searchFocus.dispose();
    listFocus.dispose();
    _masterScroll.dispose();
    super.dispose();
  }

  /// Moves the selection by [delta] through what is currently *visible*, so
  /// arrowing never lands on a row the active filters exclude.
  ///
  /// [from] names the row the move starts at when it is not [focusedId] —
  /// the master–detail layout shows the first row as selected before the user
  /// has chosen anything, and the first press must move *off* it.
  void _moveFocus(List<Recording> visible, int delta, {String? from}) {
    if (visible.isEmpty) return;
    final String? origin = from ?? focusedId;
    final int current = visible.indexWhere(
      (Recording item) => item.id == origin,
    );
    // No selection yet: the first press takes the end the user is moving
    // towards rather than jumping to the middle of the list.
    final int next = current < 0
        ? (delta > 0 ? 0 : visible.length - 1)
        : (current + delta).clamp(0, visible.length - 1);
    setState(() => focusedId = visible[next].id);
    _revealSelectedRow(delta > 0);
  }

  /// Scrolls the master list just far enough to show the selected row. A
  /// no-op in the card layouts, where the key is attached to nothing.
  void _revealSelectedRow(bool downwards) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final BuildContext? row = _selectedRowKey.currentContext;
      if (row == null || !row.mounted) return;
      Scrollable.ensureVisible(
        row,
        duration: const Duration(milliseconds: 120),
        alignmentPolicy: downwards
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    });
  }

  /// Reads [recording]'s outcome aloud. The controller answers false rather
  /// than throwing when there is nothing to say or nothing to say it with, so
  /// the keyboard path can call this on any row.
  void _listenToOutcome(Recording recording) {
    if (!widget.controller.canListenToOutcome) return;
    if (!widget.controller.hasOutcome(recording.id)) return;
    unawaited(widget.controller.listenToOutcome(recording.id));
  }

  /// Starts a spoken reply onto [recording] — `startRecording(appendTo:)`
  /// through the controller, nothing else.
  void _replyToOutcome(Recording recording) {
    if (widget.controller.isRecording) return;
    if (!widget.controller.hasOutcome(recording.id)) return;
    unawaited(widget.controller.replyToOutcome(recording.id));
  }

  /// The row the master–detail layout shows: the user's choice while it is
  /// still visible, otherwise the first row — so the panel is never empty
  /// while the list is not.
  String? _selectedIdIn(List<Recording> visible) {
    if (visible.isEmpty) return null;
    for (final Recording item in visible) {
      if (item.id == focusedId) return item.id;
    }
    return visible.first.id;
  }

  @override
  Widget build(BuildContext context) {
    final RecordingsController controller = widget.controller;
    final List<Recording> all = controller.recordings;
    _now = widget.now();
    _armResurfaceTimer(all, _now);
    // Resolved once here, not once per card: `totalsByCapture()` is a single
    // grouped query, and a thousand-row queue must not turn into a thousand
    // repository reads on every pipeline tick.
    _costTotals =
        widget.usageRepository?.totalsByCapture() ?? const <String, double>{};
    final List<Project> projects =
        widget.projects?.projects ?? const <Project>[];
    final String? effectiveProjectFilterId =
        projects.any((Project project) => project.id == projectFilterId)
        ? projectFilterId
        : null;
    // Sorted here, once, so the list, its section headers and the keyboard all
    // walk the same order — `_visible` is what j/k and mark-done step through.
    final List<Recording> visible = sortForQueue(
      _filter(all, effectiveProjectFilterId),
      queueSort,
    );
    _visible = visible;
    final int overdueCount = all
        .where(
          (Recording item) =>
              _matchesReview(ReviewFilter.desk, item, _now) &&
              isOverdue(item, _now),
        )
        .length;
    // Hidden at zero, but a filter left on after the last item cleared would
    // strand the user on an empty list with no control to end it.
    final Widget? overdue =
        reviewFilter != ReviewFilter.desk || (overdueCount == 0 && !overdueOnly)
        ? null
        : QueueOverduePill(
            count: overdueCount,
            active: overdueOnly,
            onTap: () => setState(() => overdueOnly = !overdueOnly),
          );
    // Everything not on the desk: handed off, and waiting for a date.
    final int reviewedCount = countOffDesk(all, _now);
    final int openCommitmentCount = openCommitments(all).length;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool compact = constraints.maxWidth < Console.compactBreakpoint;
        _compactLayout = compact;
        final bool masterDetail =
            constraints.maxWidth >= Console.masterDetailBreakpoint;
        // Every shortcut goes through [onSelected], so a key press with
        // nothing selected is a no-op rather than an action on a guessed item.
        // In master–detail a row is always shown as selected, so there the
        // shortcuts act on that row even before the user has picked one.
        final String? selectedId = masterDetail
            ? _selectedIdIn(visible)
            : focusedId;
        void onSelected(void Function(Recording) action) {
          if (selectedId == null) return;
          for (final Recording item in visible) {
            if (item.id == selectedId) {
              action(item);
              return;
            }
          }
        }

        // Counted before the search is applied: the chips describe the queue,
        // not the current query — otherwise every count would collapse to
        // whatever the user last typed.
        final Map<RecordingFilter, int> counts = <RecordingFilter, int>{
          for (final RecordingFilter filter in RecordingFilter.values)
            filter: all
                .where((Recording item) => _matches(filter, item))
                .length,
        };
        final Map<CaptureTypeFilter, int> typeCounts = <CaptureTypeFilter, int>{
          for (final CaptureTypeFilter filter in CaptureTypeFilter.values)
            filter: all
                .where((Recording item) => _matchesType(filter, item))
                .length,
        };
        final Map<PriorityFilter, int> priorityCounts = <PriorityFilter, int>{
          for (final PriorityFilter filter in PriorityFilter.values)
            filter: all
                .where((Recording item) => matchesPriority(filter, item))
                .length,
        };
        // A panel the user did not open, but cannot be allowed to miss: with the
        // control off screen its effect on the list is unexplainable.
        final bool searchOpen = searchPanelOpen || searchQuery.isNotEmpty;
        final bool filtersOpen =
            filterPanelOpen ||
            selectedFilter != RecordingFilter.all ||
            selectedTypeFilter != CaptureTypeFilter.all ||
            priorityFilter != PriorityFilter.all ||
            queueSort != QueueSort.priority ||
            effectiveProjectFilterId != null;
        return PopScope(
          // Back leaves the phone's selection mode instead of the screen.
          canPop: !_selectionMode,
          onPopInvokedWithResult: (bool didPop, Object? result) {
            if (!didPop) _clearMergeSelection();
          },
          child: _QueueShortcuts(
          focusNode: listFocus,
          // Rebuilt with the current `visible` list on every frame, so a shortcut
          // can never act on a row that the filters have since removed.
          onNext: () => _moveFocus(visible, 1, from: selectedId),
          onPrevious: () => _moveFocus(visible, -1, from: selectedId),
          // `Ctrl+F` has to reveal the box before it can focus it —
          // on a phone it is behind the header's search button.
          onSearch: () {
            setState(() => searchPanelOpen = true);
            searchFocus.requestFocus();
          },
          onOpen: () => onSelected(_openFocus),
          onListenOutcome: () => onSelected(_listenToOutcome),
          onReplyOutcome: () => onSelected(_replyToOutcome),
          // Escape ends a selection before it clears the focused row.
          onClearFocus: () {
            if (selectedForMerge.isNotEmpty && !_isMerging) {
              _clearMergeSelection();
            } else {
              setState(() => focusedId = null);
            }
          },
          onToggleSelect: () => onSelected(
            (Recording item) => _toggleMergeSelection(
              item.id,
              !selectedForMerge.contains(item.id),
            ),
          ),
          onMerge: _openMergePreview,
          onSelectAll: _selectAllVisible,
          child: Stack(
            children: <Widget>[
              SafeArea(
                bottom: false,
                child: Column(
                  children: <Widget>[
                    // No page title on a phone. It is the one screen that can spare
                    // none: the header, the progress strip and the always-open
                    // controls took roughly a third of a 393x852 device before the
                    // first capture was drawn, and Queue is the tab the app opens
                    // on. The four other tabs keep theirs — they are destinations
                    // the user navigated to, and each needs to say what it is.
                    if (!compact && !masterDetail)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                        child: ConsoleHeader(
                          title: 'Queue',
                          trailing:
                              '${all.length} ${all.length == 1 ? 'capture' : 'captures'}',
                          action: ElevatedButton.icon(
                            icon: SyncSpinIcon(
                              isSyncing: _isSyncing,
                              size: 14,
                              color: Colors.black,
                            ),
                            label: Text(_isSyncing ? 'SYNCING…' : 'SYNC CLOUD'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Console.green,
                              foregroundColor: Colors.black,
                              disabledBackgroundColor: Console.green.withValues(
                                alpha: 0.8,
                              ),
                              disabledForegroundColor: Colors.black,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                            ),
                            onPressed: _isSyncing
                                ? null
                                : () => _handleSync(context, controller),
                          ),
                        ),
                      ),
                    if (controller.error != null) ...<Widget>[
                      const SizedBox(height: 10),
                      ErrorBanner(message: controller.error!),
                    ],
                    // Persistent, not tied to the sync panel: the launch
                    // sync and the edit-debounce sync show no panel, and
                    // those are the runs that would otherwise leave
                    // plaintext with nothing on screen saying so (#297).
                    if (widget.e2ee case final E2eeService e2ee)
                      ListenableBuilder(
                        listenable: e2ee,
                        builder: (BuildContext context, Widget? _) =>
                            e2ee.isPlaintext ||
                                e2ee.isLocked ||
                                e2ee.isPlaintextUnconfirmed
                                ? _EncryptionBanner(e2ee: e2ee)
                                : const SizedBox.shrink(),
                      ),
                    if (controller.heldSyncTrashFiles > 0)
                      _HeldDeletesBanner(
                        files: controller.heldSyncTrashFiles,
                        onConfirm: controller.confirmHeldSyncDeletes,
                      ),
                    // Pinned above the scroll area, not scrolled with it.
                    //
                    // These four are the screen's entire navigation, and as list children
                    // they left the screen on the first drag. The consequence is worse
                    // than the inconvenience: with the chips off-screen, "empty because a
                    // filter excludes everything" and "empty because there is nothing"
                    // become the same picture, and the user has no way to tell which one
                    // they are looking at without scrolling back up to check.
                    if (compact)
                      CompactQueueHeader(
                        total: all.length,
                        reviewed: reviewedCount,
                        filter: reviewFilter,
                        onFilterChanged: _setReview,
                        onSync: () => _handleSync(context, controller),
                        searchOpen: searchOpen,
                        // Toggles the user's own flag, never the resolved one: a
                        // panel forced open by a live filter must stay open, and
                        // folding the two together would also make "clear the
                        // filter" close the panel out from under the finger that
                        // cleared it.
                        onToggleSearch: () {
                          setState(() => searchPanelOpen = !searchPanelOpen);
                          if (searchPanelOpen) searchFocus.requestFocus();
                        },
                        search: QueueSearchField(
                          controller: searchController,
                          focusNode: searchFocus,
                          value: searchQuery,
                          onChanged: (String value) {
                            setState(() => searchQuery = value);
                          },
                        ),
                        overdue: overdue,
                        filtersOpen: filtersOpen,
                        onToggleFilters: () {
                          setState(() => filterPanelOpen = !filterPanelOpen);
                        },
                        filters: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            if (projects.isNotEmpty) ...<Widget>[
                              QueueProjectFilter(
                                projects: projects,
                                selectedId: effectiveProjectFilterId,
                                onChanged: (String? value) {
                                  setState(() => projectFilterId = value);
                                },
                              ),
                              const SizedBox(height: 10),
                            ],
                            QueueTypeChips(
                              selected: selectedTypeFilter,
                              counts: typeCounts,
                              onSelected: (CaptureTypeFilter value) {
                                setState(() => selectedTypeFilter = value);
                              },
                            ),
                            const SizedBox(height: 10),
                            QueueStatusChips(
                              selected: selectedFilter,
                              counts: counts,
                              onSelected: (RecordingFilter value) {
                                setState(() => selectedFilter = value);
                              },
                            ),
                            const SizedBox(height: 10),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: QueuePriorityMenu(
                                selected: priorityFilter,
                                counts: priorityCounts,
                                onSelected: (PriorityFilter value) {
                                  setState(() => priorityFilter = value);
                                },
                                sort: queueSort,
                                onSortChanged: _setSort,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                        child: QueueToolbar(
                          total: all.length,
                          reviewed: reviewedCount,
                          reviewFilter: reviewFilter,
                          onReviewChanged: _setReview,
                          searchController: searchController,
                          searchFocusNode: searchFocus,
                          searchQuery: searchQuery,
                          onSearchChanged: (String value) {
                            setState(() => searchQuery = value);
                          },
                          projects: projects,
                          selectedProjectId: effectiveProjectFilterId,
                          onProjectChanged: (String? value) {
                            setState(() => projectFilterId = value);
                          },
                          typeFilter: selectedTypeFilter,
                          typeCounts: typeCounts,
                          onTypeChanged: (CaptureTypeFilter value) {
                            setState(() => selectedTypeFilter = value);
                          },
                          statusFilter: selectedFilter,
                          counts: counts,
                          onStatusChanged: (RecordingFilter value) {
                            setState(() => selectedFilter = value);
                          },
                          priorityFilter: priorityFilter,
                          priorityCounts: priorityCounts,
                          onPriorityChanged: (PriorityFilter value) {
                            setState(() => priorityFilter = value);
                          },
                          sort: queueSort,
                          onSortChanged: _setSort,
                          overdue: overdue,
                          leading: masterDetail
                              ? _ToolbarTitle(
                                  total: all.length,
                                  reviewed: reviewedCount,
                                )
                              : null,
                          trailing: masterDetail
                              ? <Widget>[
                                  if (widget.onDensityChanged != null)
                                    _DensityToggle(
                                      value: widget.density,
                                      onChanged: widget.onDensityChanged!,
                                    ),
                                  _SyncButton(
                                    syncing: _isSyncing,
                                    onPressed: () =>
                                        _handleSync(context, controller),
                                  ),
                                ]
                              : const <Widget>[],
                        ),
                      ),
                    if (widget.dailyConnectionsService != null ||
                        openCommitmentCount > 0 ||
                        widget.dailyTriage != null)
                      Align(
                        alignment: Alignment.centerRight,
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 12 : 20,
                          ),
                          child: Wrap(
                            alignment: WrapAlignment.end,
                            spacing: 8,
                            children: <Widget>[
                              if (openCommitmentCount > 0)
                                TextButton.icon(
                                  onPressed: _openCommitments,
                                  icon: const Icon(
                                    Icons.event_available_outlined,
                                    size: 18,
                                  ),
                                  label: Text(
                                    'COMMITMENTS ($openCommitmentCount)',
                                  ),
                                ),
                              if (widget.dailyTriage
                                  case final DailyTriageController triage)
                                ListenableBuilder(
                                  listenable: triage,
                                  builder: (BuildContext context, _) {
                                    final int pending = triage.proposals.length;
                                    return TextButton.icon(
                                      onPressed: _openDailyTriage,
                                      icon: const Icon(
                                        Icons.rule_outlined,
                                        size: 18,
                                      ),
                                      label: Text(
                                        pending == 0
                                            ? 'TRIAGE'
                                            : 'TRIAGE ($pending)',
                                      ),
                                    );
                                  },
                                ),
                              if (widget.dailyConnectionsService != null)
                                TextButton.icon(
                                  onPressed: _openDailyConnections,
                                  icon: const Icon(
                                    Icons.hub_outlined,
                                    size: 18,
                                  ),
                                  label: const Text('REVIEW CONNECTIONS'),
                                ),
                            ],
                          ),
                        ),
                      ),
                    if (_syncProgress case final CloudSyncProgress progress)
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          compact ? 12 : 20,
                          8,
                          compact ? 12 : 20,
                          0,
                        ),
                        child: _CloudSyncStatus(
                          progress: progress,
                          e2ee: widget.e2ee,
                        ),
                      ),
                    if (selectedForMerge.isNotEmpty || _mergeError != null)
                      _buildMergeSelectionBar(compact),
                    if (masterDetail && visible.isNotEmpty)
                      Expanded(
                        child: _buildMasterDetail(
                          visible,
                          selectedId!,
                          constraints.maxWidth,
                        ),
                      )
                    else if (compact && visible.isNotEmpty)
                      Expanded(child: _buildPhoneList(visible))
                    else
                    Expanded(
                      child: RefreshIndicator(
                        onRefresh: () => _handleSync(context, controller),
                        color: Console.accent,
                        backgroundColor: Console.surface,
                        // **`.builder`, not `children:`.** A keyed child list
                        // builds every element the moment the list does, and
                        // this list is rebuilt on every `notifyListeners()` —
                        // which the pipeline emits per status transition, per
                        // poster, per enrichment. With `children:` a queue of
                        // four hundred captures paid for four hundred
                        // `RecordingCard` subtrees to move one status pill. The
                        // builder pays for the viewport.
                        child: visible.isEmpty
                            ? ListView(
                                padding: _listPadding(compact),
                                children: <Widget>[
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                    ),
                                    child: _emptyPanel(all),
                                  ),
                                ],
                              )
                                : ListView.builder(
                                    padding: _listPadding(compact),
                                    itemCount: visible.length,
                                    itemBuilder: (
                                      BuildContext context,
                                      int index,
                                    ) {
                                      final Recording recording =
                                          visible[index];
                                      return Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          4,
                                          0,
                                          4,
                                          10,
                                        ),
                                        // The row grows into the editor in place.
                                        // Animating the height is what keeps the
                                        // rows below from jumping — the edited item
                                        // has to stay under the finger that opened
                                        // it.
                                        child: AnimatedSize(
                                          duration: const Duration(
                                            milliseconds: 220,
                                          ),
                                          curve: Curves.easeOutCubic,
                                          alignment: Alignment.topCenter,
                                          child: _buildMergeSelectableCard(
                                            recording,
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                right: 20,
                bottom: 22,
                child: IgnorePointer(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    reverseDuration: const Duration(milliseconds: 140),
                    transitionBuilder:
                        (Widget child, Animation<double> animation) {
                          final Animation<Offset> offset =
                              Tween<Offset>(
                                begin: const Offset(0, .18),
                                end: Offset.zero,
                              ).animate(
                                CurvedAnimation(
                                  parent: animation,
                                  curve: Curves.easeOutCubic,
                                ),
                              );
                          return FadeTransition(
                            opacity: animation,
                            child: SlideTransition(
                              position: offset,
                              child: child,
                            ),
                          );
                        },
                    child: doneFeedback == null
                        ? const SizedBox.shrink()
                        : _DoneFeedback(
                            key: ValueKey<String>(
                              '${doneFeedback!.id}:${doneFeedback!.phase.name}',
                            ),
                            state: doneFeedback!,
                          ),
                  ),
                ),
              ),
            ],
          ),
        ));
      },
    );
  }

  /// Shared by both branches of the list so the empty panel and the rows sit in
  /// the same gutter. Two literals drifted apart is exactly how an empty state
  /// ends up inset differently from the list it replaces.
  EdgeInsets _listPadding(bool compact) => compact
      ? const EdgeInsets.fromLTRB(10, 6, 10, 24)
      : const EdgeInsets.fromLTRB(16, 14, 16, 190);

  /// Why the list is empty, in the user's terms.
  ///
  /// **Three causes, not two.** A filter can be hiding the work, or nothing has
  /// been captured — and those were already told apart. The third is the one
  /// this app got wrong for its whole life: a fresh install has no provider
  /// profile, so every audio capture lands `failed`, and the panel greeting
  /// that user advertised the durability guarantee ("written to disk and
  /// verified before processing is even attempted") to someone staring at a red
  /// row. It is a true sentence and the least useful one available. The setup
  /// case is checked first because it outranks the other two: a filter is
  /// something the user did, an unconfigured endpoint is something the app
  /// never asked them to do.
  Widget _emptyPanel(List<Recording> all) {
    if (all.isEmpty && !widget.hasTranscriptionProfile) {
      return EmptyPanel(
        icon: Icons.memory_outlined,
        tone: Console.amber,
        title: 'No transcription model configured.',
        blurb:
            'Recordings are saved and kept either way — but nothing will be '
            'transcribed until a provider profile is active. Text notes work '
            'without one.',
        action: widget.onConfigureModels == null
            ? null
            : TextButton.icon(
                onPressed: widget.onConfigureModels,
                icon: const Icon(Icons.tune, size: 17),
                label: const Text('SET UP A MODEL'),
              ),
      );
    }
    return EmptyPanel(
      // An empty list has two very different causes and they look identical:
      // nothing was captured, or a filter is hiding what was. Naming the filter
      // that emptied the list is the whole difference between "you are done"
      // and "you cannot see your work".
      icon: all.isEmpty ? Icons.graphic_eq : Icons.inbox_outlined,
      title: _emptyLabel(
        selectedFilter,
        reviewFilter,
        type: selectedTypeFilter,
        priority: priorityFilter,
        hasAny: all.isNotEmpty,
      ),
      blurb: all.isEmpty
          ? 'Every capture is written to disk and verified before processing '
                'is even attempted.'
          : 'Adjust the review, status, type, priority, project, or search '
                'filters to '
                'broaden the queue.',
    );
  }

  /// The queue narrowed by the status chips, the type filter, the project selector and the
  /// search box — with one deliberate exemption.
  ///
  /// **The row in edit mode is never filtered away.** A typed-but-uncommitted
  /// value lives only inside [RecordingEditor], which does not write on
  /// disposal, so removing its row would discard the edit with nothing left to
  /// recover it from. Both ways that can happen are ordinary: the user types
  /// into the search box while the title field is dirty, or a background stage
  /// finishes and moves the item into a bucket the active chip excludes. The
  /// exemption covers exactly one row and ends when DONE closes the mode.
  List<Recording> _filter(
    List<Recording> recordings,
    String? effectiveProjectFilterId,
  ) {
    final String query = searchQuery.trim().toLowerCase();
    return recordings.where((Recording item) {
      if (item.id == editingId) return true;
      // Keep an optimistically updated row visible until its disk write
      // settles, otherwise the default Desk filter removes the very spinner
      // that tells the user the Done action is still in progress.
      if (markingDoneIds.contains(item.id)) return true;
      if (!_matchesReview(reviewFilter, item, _now)) return false;
      if (!_matches(selectedFilter, item)) return false;
      if (!_matchesType(selectedTypeFilter, item)) return false;
      if (!matchesPriority(priorityFilter, item)) return false;
      if (overdueOnly && !isOverdue(item, widget.now())) return false;
      if (effectiveProjectFilterId != null &&
          item.projectId != effectiveProjectFilterId) {
        return false;
      }
      if (query.isEmpty) return true;
      final String haystack = <String?>[
        item.transcript,
        item.title,
        // The model's paraphrase is usually what the user actually remembers
        // about a capture ("the one about the database migration"), and it was
        // the one piece of its own output the search could not see.
        item.summary,
        item.category?.name,
        ...item.tags,
        item.filePath.split(Platform.pathSeparator).last,
        item.id,
      ].whereType<String>().join(' ').toLowerCase();
      return haystack.contains(query);
    }).toList();
  }

  Widget _buildMergeSelectionBar(bool compact) {
    final int count = selectedForMerge.length;
    return Padding(
      padding: EdgeInsets.fromLTRB(compact ? 12 : 20, 8, compact ? 12 : 20, 0),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Console.surfaceRaised,
          border: Border.all(color: Console.border),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: <Widget>[
              // Phone: `✕  N selected` leads, as a selection mode's header does.
              if (compact)
                IconButton(
                  tooltip: 'Leave selection mode',
                  onPressed: _isMerging ? null : _clearMergeSelection,
                  icon: const Icon(Icons.close, size: 18),
                ),
              Expanded(
                child: Text(
                  _mergeError ?? '$count selected',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ConsoleText.body.copyWith(
                    color: _mergeError == null ? Console.muted : Console.red,
                  ),
                ),
              ),
              TextButton(
                onPressed: count >= 2 && !_isMerging ? _openMergePreview : null,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (_isMerging) ...<Widget>[
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Console.accent,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Text(_isMerging ? 'MERGING' : 'MERGE $count'),
                  ],
                ),
              ),
              if (compact)
                TextButton(
                  onPressed: count >= 1 && !_isMerging
                      ? _markSelectedDone
                      : null,
                  child: const Text('DONE'),
                )
              else
                IconButton(
                  tooltip: 'Clear merge selection',
                  onPressed: _isMerging ? null : _clearMergeSelection,
                  icon: const Icon(Icons.close, size: 18),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMergeSelectableCard(Recording recording) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Semantics(
          container: true,
          label: 'Select ${displayNameFor(recording)} to merge',
          checked: selectedForMerge.contains(recording.id),
          excludeSemantics: true,
          child: Checkbox(
            value: selectedForMerge.contains(recording.id),
            onChanged: _isMerging
                ? null
                : (bool? value) =>
                    _toggleMergeSelection(recording.id, value ?? false),
          ),
        ),
        Expanded(
          child: recording.id == editingId
              ? _buildEditor(recording)
              : _buildCard(recording),
        ),
      ],
    );
  }

  Widget _buildCard(Recording recording) {
    final RecordingsController controller = widget.controller;
    return RecordingCard(
      recording: recording,
      agentJobs: controller.agentJobs,
      isPlaying: controller.playingId == recording.id,
      // View-only: the enrichment stage has no persisted status, so this comes
      // off the controller's in-flight set rather than off the item.
      isEnriching: controller.isEnriching(recording.id),
      projectName: _projectName(recording.projectId),
      focused: recording.id == focusedId,
      isMarkingDone: markingDoneIds.contains(recording.id),
      canRoute: controller.canRoute(recording),
      onRoute: () => controller.route(recording.id),
      canHandoff:
          controller.canHandoff(recording) || controller.canSend(recording),
      onHandoff: () => _openHandoff(recording),
      // Re-checked here, every build, against the item as it is now: the
      // destination may have been unbound since the model proposed it.
      suggestedRoute: controller.suggestedRouteAction(recording),
      onConfirmSuggestedRoute: () => _confirmSuggestedRoute(recording),
      onDismissSuggestedRoute: () =>
          controller.dismissSuggestedRoute(recording.id),
      onOpenOutcome: controller.openCommandOutcome,
      canOpenOutcome: (RouteOutcome outcome) =>
          controller.commandOutcomeUrl(outcome) != null,
      // Spoken review (#252): offered on the outcome line only, so a capture
      // with no outcome never carries either control.
      onListenOutcome: controller.canListenToOutcome
          ? () => _listenToOutcome(recording)
          : null,
      onReplyOutcome: controller.isRecording
          ? null
          : () => _replyToOutcome(recording),
      // Offered wherever a session can be launched at all; a session that has
      // since ended is refused by name, through the controller's error.
      onAttachSession: controller.canHandoff(recording)
          ? controller.attachSession
          : null,
      onSelectArtifact: (AgentArtifact artifact) {
        showAgentArtifactViewer(
          context,
          controller: controller,
          recording: recording,
          artifact: artifact,
        );
      },
      onTogglePlay: () => controller.togglePlayback(recording.id),
      onOpen: () => controller.openSource(recording.id),
      onRetry: () => controller.retryTranscription(recording.id),
      onEnrich: () => controller.retryEnrichment(recording.id),
      onCancelProcessing: () => controller.cancelProcessing(recording.id),
      processingTicker: controller.processingElapsedFor(recording.id) != null
          ? controller.processingTicker
          : null,
      onEdit: () => setState(() => editingId = recording.id),
      onToggleProcessed: () => _toggleProcessed(recording),
      onOpenFocus: () => _openFocus(recording),
      onConfigureModels: widget.onConfigureModels,
      costUsd: _costTotals[recording.id],
      relatedCount: controller.relatedFor(recording.id).length,
      repeatCount: controller.repeatCount(recording.id),
    );
  }

  /// The wide layout: a column of rows to scan beside the selected capture.
  ///
  /// The list is a `CustomScrollView` of one group per day, each a pinned
  /// header over a lazily built `SliverList` — the pin is scoped to its group,
  /// so `TODAY` gives way to `YESTERDAY` instead of stacking under it, and only
  /// the rows in the viewport are built, as in the card layouts.
  Widget _buildMasterDetail(
    List<Recording> visible,
    String selectedId,
    double width,
  ) {
    final RecordingsController controller = widget.controller;
    final double listWidth = _masterListWidth(width);
    final Recording selected = visible.firstWhere(
      (Recording item) => item.id == selectedId,
    );
    final List<QueueDayGroup> groups = groupForQueue(visible, queueSort, widget.now());

    final Widget list = CustomScrollView(
      controller: _masterScroll,
      slivers: <Widget>[
        for (final QueueDayGroup group in groups)
          SliverMainAxisGroup(
            slivers: <Widget>[
              SliverPersistentHeader(
                pinned: true,
                delegate: _DayHeaderDelegate(group.label),
              ),
              SliverList.builder(
                itemCount: group.items.length,
                itemBuilder: (BuildContext context, int index) {
                  final Recording item = group.items[index];
                  final bool isSelected = item.id == selectedId;
                  return _swipeToDone(
                    item,
                    QueueListRow(
                    key: isSelected
                        ? _selectedRowKey
                        : ValueKey<String>(item.id),
                    recording: item,
                    agentJobs: controller.agentJobs,
                    selected: isSelected,
                    isEnriching: controller.isEnriching(item.id),
                    density: widget.density,
                    projectName: _projectName(item.projectId),
                    mergeSelected: selectedForMerge.contains(item.id),
                    mergeSelectionEnabled: !_isMerging,
                    anyMergeSelected: selectedForMerge.isNotEmpty,
                    onToggleMergeSelection: (bool selected) =>
                        _toggleMergeSelection(item.id, selected),
                    onToggleDone: () => _toggleProcessed(item),
                    isMarkingDone: markingDoneIds.contains(item.id),
                    onTap: () => _tapRow(item, () {
                      setState(() => focusedId = item.id);
                      // A click lands focus on the row's ink, which is outside
                      // nothing the shortcut layer owns; hand it back so j/k
                      // keep working after a mouse pick.
                      listFocus.requestFocus();
                    }),
                ),
                  );
                },
              ),
            ],
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 120)),
      ],
    );

    final Widget detail = selected.id == editingId
        ? SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(32, 24, 32, 48),
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: widget.pageMaxWidth),
                child: _buildEditor(selected),
              ),
            ),
          )
        : CaptureDetailPanel(
            // Keyed by id so each capture opens at the top of its text rather
            // than at the previous one's scroll offset.
            key: ValueKey<String>('detail-${selected.id}'),
            controller: controller,
            recording: selected,
            projectName: _projectName(selected.projectId),
            showMetaColumn: width >= Console.detailMetaBreakpoint,
            onEdit: () => setState(() => editingId = selected.id),
            onAppendRecording: widget.onAppendRecording == null
                ? null
                : () => widget.onAppendRecording!(selected.id),
            onAppendNote: widget.onAppendNote == null
                ? null
                : () => widget.onAppendNote!(selected.id),
            onRecordNew: widget.onRecordNew,
            onAppendUpload: widget.onAppendUpload == null
                ? null
                : (CaptureType type) =>
                    widget.onAppendUpload!(selected.id, type),
            onConfirmSuggestedRoute: () => _confirmSuggestedRoute(selected),
            onToggleProcessed: () => _toggleProcessed(selected),
            isMarkingDone: markingDoneIds.contains(selected.id),
            onConfigureModels: widget.onConfigureModels,
            costUsd: _costTotals[selected.id],
            projects: widget.projects?.projects ?? const <Project>[],
            tagSuggestions: _tagSuggestions(selected),
            readingMaxWidth: widget.detailReadingWidth,
            onReadingMaxWidthChanged: widget.onDetailReadingWidthChanged,
            detailMetaWidth: widget.detailMetaWidth,
            onDetailMetaWidthChanged: widget.onDetailMetaWidthChanged,
          );

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: Console.border)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(width: listWidth, child: list),
            PaneResizeHandle(
              semanticLabel: 'Resize capture list',
              onDragDelta: (double delta) => _handleSplitRatioDelta(delta, width),
              onReset: _handleSplitRatioReset,
            ),
            Expanded(child: detail),
          ],
        ),
      ),
    );
  }

  /// The phone form of the same idea: the day-grouped rows, full width, and a
  /// tap opens the capture on a page of its own rather than beside the list.
  /// Pull-to-refresh still syncs, as it did over the cards.
  Widget _buildPhoneList(List<Recording> visible) {
    final RecordingsController controller = widget.controller;
    final List<QueueDayGroup> groups = groupForQueue(visible, queueSort, widget.now());
    return RefreshIndicator(
      onRefresh: () => _handleSync(context, controller),
      color: Console.accent,
      backgroundColor: Console.surface,
      child: CustomScrollView(
        controller: _masterScroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: <Widget>[
          for (final QueueDayGroup group in groups)
            SliverMainAxisGroup(
              slivers: <Widget>[
                SliverPersistentHeader(
                  pinned: true,
                  delegate: _DayHeaderDelegate(group.label),
                ),
                SliverList.builder(
                  itemCount: group.items.length,
                  itemBuilder: (BuildContext context, int index) {
                    final Recording item = group.items[index];
                    return _swipeToDone(
                      item,
                      QueueListRow(
                      key: ValueKey<String>(item.id),
                      recording: item,
                      agentJobs: controller.agentJobs,
                      selected: item.id == focusedId,
                      isEnriching: controller.isEnriching(item.id),
                      density: widget.density,
                      projectName: _projectName(item.projectId),
                      narrow: true,
                      mergeSelected: selectedForMerge.contains(item.id),
                      mergeSelectionEnabled: !_isMerging,
                      mergeSelectionMode: _selectionMode,
                      onToggleMergeSelection: (bool selected) =>
                          _toggleMergeSelection(item.id, selected),
                      onLongPress: () => _toggleMergeSelection(item.id, true),
                      onToggleDone: () => _toggleProcessed(item),
                      isMarkingDone: markingDoneIds.contains(item.id),
                      onTap: () =>
                          _tapRow(item, () => _openDetailPage(item)),
                    ),
                    );
                  },
                ),
              ],
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }

  /// Pushes the capture's detail page. It resolves the item by id on every
  /// notification, like the dialog it replaced on a phone, and closes itself
  /// when the capture is deleted.
  Future<void> _openDetailPage(Recording recording) async {
    setState(() => focusedId = recording.id);
    final RecordingsController controller = widget.controller;
    String? pageEditingId;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ConsolePaletteScope(
          builder: (BuildContext context) => _CaptureDetailPage(
            controller: controller,
            recordingId: recording.id,
            // The queue's visible order, the one j/k walks, read at the
            // moment of the swipe so a capture that left the filter is
            // skipped rather than revisited.
            neighbour: (String id, int delta) {
              final int index = _visible.indexWhere(
                (Recording item) => item.id == id,
              );
              final int target = index + delta;
              if (index < 0 || target < 0 || target >= _visible.length) {
                return null;
              }
              return _visible[target].id;
            },
            onShown: (String id) {
              if (mounted) setState(() => focusedId = id);
            },
            panelBuilder: (Recording item, VoidCallback onEdit) =>
                CaptureDetailPanel(
                  controller: controller,
                  recording: item,
                  projectName: _projectName(item.projectId),
                  showMetaColumn: false,
                  compact: true,
                  onEdit: onEdit,
                  onAppendRecording: widget.onAppendRecording == null
                      ? null
                      : () {
                          Navigator.of(context).pop();
                          widget.onAppendRecording!(item.id);
                        },
                  onAppendNote: widget.onAppendNote == null
                      ? null
                      : () => widget.onAppendNote!(item.id),
                  onAppendUpload: widget.onAppendUpload == null
                      ? null
                      : (CaptureType type) =>
                          widget.onAppendUpload!(item.id, type),
                  // Popped first, like the append path above: the recording
                  // screen belongs to the shell, under this page.
                  onRecordNew: widget.onRecordNew == null
                      ? null
                      : () {
                          Navigator.of(context).pop();
                          widget.onRecordNew!();
                        },
                  onConfirmSuggestedRoute: () => _confirmSuggestedRoute(item),
                  onToggleProcessed: () => _toggleProcessed(item),
                  isMarkingDone: markingDoneIds.contains(item.id),
                  onConfigureModels: widget.onConfigureModels == null
                      ? null
                      : () {
                          Navigator.of(context).pop();
                          widget.onConfigureModels!();
                        },
                  costUsd: _costTotals[item.id],
                  projects: widget.projects?.projects ?? const <Project>[],
                  tagSuggestions: _tagSuggestions(item),
                ),
            // `editingId` is set while the page edits, so the filters keep
            // the row — the exemption [_filter] documents — even though the
            // editor is drawn on the page, not in the list.
            onEditingChanged: (String? id) {
              pageEditingId = id;
              if (!mounted) return;
              setState(() => editingId = id);
            },
            editorBuilder: (Recording item, VoidCallback onDone) =>
                _buildEditor(
                  item,
                  onDone: onDone,
                  onAppendRecording: widget.onAppendRecording == null
                      ? null
                      : () {
                          Navigator.of(context).pop();
                          widget.onAppendRecording!(item.id);
                        },
                ),
          ),
        ),
      ),
    );
    if (mounted && pageEditingId != null && editingId == pageEditingId) {
      setState(() => editingId = null);
    }
  }

  /// Opens the capture in expanded inline edit mode.
  void _openFocus(Recording recording) {
    setState(() {
      focusedId = recording.id;
      editingId = recording.id;
    });
  }

  /// Left-to-right swipe marks an open capture done, through the same
  /// [_toggleProcessed] the check uses. The dismiss is always refused: the
  /// active filter removes the row once the write lands, and a failed write
  /// leaves it where it was. Right-to-left does nothing.
  Widget _swipeToDone(Recording item, Widget row) {
    if (item.isProcessedByUser ||
        markingDoneIds.contains(item.id) ||
        _selectionMode) {
      return row;
    }
    return Dismissible(
      key: ValueKey<String>('swipe-${item.id}'),
      direction: DismissDirection.startToEnd,
      confirmDismiss: (DismissDirection _) async {
        unawaited(_toggleProcessed(item));
        return false;
      },
      background: Container(
        color: Console.green.withValues(alpha: .22),
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 24),
        child: Icon(Icons.check_circle_rounded, color: Console.green, size: 30),
      ),
      child: row,
    );
  }

  Future<void> _toggleProcessed(Recording recording) async {
    final RecordingsController controller = widget.controller;
    // Reopening an off-desk item is an immediate reversible action. The richer
    // sequence is reserved for Done, where the default filter removes the card
    // and would otherwise erase all visual feedback with it.
    if (recording.isProcessedByUser) {
      await controller.toggleProcessed(recording.id);
      return;
    }
    if (markingDoneIds.contains(recording.id)) return;

    final int sequence = ++_doneFeedbackSequence;
    setState(() {
      markingDoneIds.add(recording.id);
      doneFeedback = _DoneFeedbackState(
        id: recording.id,
        phase: _DoneFeedbackPhase.saving,
      );
    });
    // Cosmetic feedback never gates the disk write.
    unawaited(HapticFeedback.selectionClick());

    try {
      await controller.toggleProcessed(recording.id);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        markingDoneIds.remove(recording.id);
        if (sequence == _doneFeedbackSequence) {
          doneFeedback = _DoneFeedbackState(
            id: recording.id,
            phase: _DoneFeedbackPhase.failed,
          );
        }
      });
      _scheduleFeedbackDismiss(sequence, const Duration(milliseconds: 1800));
      return;
    }

    if (!mounted) return;
    // The Desk filter is about to drop this row. If it was the selection,
    // step to the row after it (or before, at the end) so the detail panel
    // moves on rather than falling back to the top of the list.
    String? next;
    if (focusedId == recording.id && reviewFilter == ReviewFilter.desk) {
      final int index = _visible.indexWhere(
        (Recording item) => item.id == recording.id,
      );
      if (index >= 0 && _visible.length > 1) {
        next = _visible[index + 1 < _visible.length ? index + 1 : index - 1].id;
      }
    }
    setState(() {
      markingDoneIds.remove(recording.id);
      if (next != null) focusedId = next;
      if (sequence == _doneFeedbackSequence) {
        doneFeedback = _DoneFeedbackState(
          id: recording.id,
          phase: _DoneFeedbackPhase.done,
        );
      }
    });
    _scheduleFeedbackDismiss(sequence, const Duration(milliseconds: 1100));
  }

  void _scheduleFeedbackDismiss(int sequence, Duration delay) {
    if (sequence != _doneFeedbackSequence) return;
    _doneFeedbackTimer?.cancel();
    _doneFeedbackTimer = Timer(delay, () {
      if (!mounted || sequence != _doneFeedbackSequence) return;
      setState(() => doneFeedback = null);
    });
  }

  /// The handoff is the one queue action that asks a question before it acts —
  /// which agent, and with what opening line — so it opens a sheet where every
  /// other control here fires on the tap.
  void _openHandoff(Recording recording, {String? preselectAgentId}) {
    showHandoffSheet(
      context,
      controller: widget.controller,
      recording: recording,
      projectName: _projectName(recording.projectId),
      preselectAgentId: preselectAgentId,
    );
  }

  /// Confirms a model-proposed destination through the entry point the manual
  /// control uses. A file or Command kind goes straight to `route`, delivery
  /// first and state second. An agent opens the handoff sheet and stops there:
  /// the prompt is reviewed by a human before anything is launched.
  Future<void> _confirmSuggestedRoute(Recording recording) async {
    final SuggestedRouteAction? action = widget.controller.suggestedRouteAction(
      recording,
    );
    if (action == null) return;
    if (action.kind == SuggestedRouteKind.agent) {
      _openHandoff(recording, preselectAgentId: action.agentId);
    } else {
      await widget.controller.route(recording.id);
    }
  }

  /// The same row, in edit mode.
  ///
  /// Every callback is fire-and-forget on purpose: each one persists on its
  /// own and the controller notifies when it lands, so awaiting here would only
  /// hold a keystroke behind a disk write. The keyed subtree is what makes the
  /// editor's own state (its text controllers, its dirty flags) belong to *this
  /// item* — without it, editing one row and then another would inherit the
  /// first row's fields.
  Widget _buildEditor(
    Recording recording, {
    VoidCallback? onDone,
    VoidCallback? onAppendRecording,
  }) {
    final RecordingsController controller = widget.controller;
    return RecordingEditor(
      key: ValueKey<String>('editor-${recording.id}'),
      recording: recording,
      agentJobs: controller.agentJobs,
      revisions: controller.revisionsFor(recording.id),
      tagSuggestions: _tagSuggestions(recording),
      projects: widget.projects?.projects ?? const <Project>[],
      onTitleChanged: (String value) =>
          controller.setTitle(recording.id, value),
      onSummaryChanged: (String value) =>
          controller.setSummary(recording.id, value),
      onTextChanged: (String value) =>
          controller.editTranscript(recording.id, value),
      onCategoryChanged: (CaptureCategory? value) =>
          controller.setCategory(recording.id, value),
      onPriorityChanged: (CapturePriority? value) =>
          controller.setPriority(recording.id, value),
      onTagsChanged: (List<String> values) =>
          controller.setTags(recording.id, values),
      onProjectChanged: (String? value) =>
          controller.setProject(recording.id, value),
      onDelete: () => _confirmDelete(recording),
      onDone: onDone ?? () => setState(() => editingId = null),
      onAppendRecording: onAppendRecording ??
          (widget.onAppendRecording == null
              ? null
              : () => widget.onAppendRecording!(recording.id)),
      onAppendNote: widget.onAppendNote == null
          ? null
          : () => widget.onAppendNote!(recording.id),
      onAppendUpload: widget.onAppendUpload == null
          ? null
          : (CaptureType type) => widget.onAppendUpload!(recording.id, type),
      // Resolved here rather than handed to the editor as a repository: the
      // editor's `CostSection` stays a pure widget over a plain list, the same
      // rule `revisions` already follows for `RevisionHistorySection`. Null
      // repository (database not open yet) degrades to no events at all.
      usageEvents:
          widget.usageRepository?.forCapture(recording.id) ??
          const <UsageEvent>[],
      storagePrice: widget.storagePrice,
      onCleanUp: RecordingsController.canCleanUp(recording)
          ? () => controller.proposeCleanup(recording.id)
          : null,
      onAcceptCleanup: () => controller.acceptCleanup(recording.id),
      onRejectCleanup: () => controller.rejectCleanup(recording.id),
      cleaning: controller.isCleaning(recording.id),
      cleanupError: controller.cleanupError(recording.id),
      related: <RelatedEntry>[
        for (final RelatedCapture match in controller.relatedFor(recording.id))
          if (controller.recordings
                  .where((Recording r) => r.id == match.id)
                  .firstOrNull
              case final Recording other)
            RelatedEntry(recording: other, match: match),
      ],
      onOpenRelated: (Recording other) =>
          _revealCapture(other, edit: true),
    );
  }

  /// The one irreversible action in the queue, so it is the one that asks.
  ///
  /// Awaited rather than fired and forgotten, unlike every other editor
  /// callback: those each persist one field and the controller notifies when it
  /// lands, while this one has to leave edit mode *after* the row is gone —
  /// clearing `editingId` first would flash the read-only card for a frame
  /// before it disappears, and clearing it never would leave the tab holding the
  /// id of an item that no longer exists.
  Future<void> _confirmDelete(Recording recording) async {
    // The same name the card shows, so the dialog names the row the user is
    // looking at rather than a filename they have never seen.
    final String name = displayNameFor(recording);
    final bool confirmed = await confirmDestructive(
      context,
      title: 'Delete this capture?',
      message:
          '"$name" and its source file are removed from disk. The text, tags '
          'and category go with it. This cannot be undone.',
      confirmLabel: 'DELETE',
    );
    if (!confirmed || !mounted) return;
    await widget.controller.deleteRecording(recording.id);
    if (!mounted) return;
    setState(() {
      editingId = null;
      // The selection is an id, and this one no longer resolves — leaving it
      // would point the keyboard layer at a row that is gone.
      if (focusedId == recording.id) focusedId = null;
    });
  }

  /// The vocabulary already in use elsewhere, most-used first, excluding this
  /// item's own tags. Offered as one-tap chips so tagging converges on a set of
  /// words instead of accumulating near-duplicates.
  List<String> _tagSuggestions(Recording current) {
    final Map<String, int> uses = <String, int>{};
    for (final Recording item in widget.controller.recordings) {
      if (item.id == current.id) continue;
      for (final String tag in item.tags) {
        uses[tag] = (uses[tag] ?? 0) + 1;
      }
    }
    final List<String> values = uses.keys.toList()
      ..sort((String a, String b) => uses[b]!.compareTo(uses[a]!));
    return values;
  }

  String? _projectName(String? id) {
    if (id == null) return null;
    for (final Project project
        in widget.projects?.projects ?? const <Project>[]) {
      if (project.id == id) return project.name;
    }
    return 'Missing project';
  }
}

enum _DoneFeedbackPhase { saving, done, failed }

class _DoneFeedbackState {
  const _DoneFeedbackState({required this.id, required this.phase});

  final String id;
  final _DoneFeedbackPhase phase;
}

/// A compact desktop status capsule rather than a snackbar: it belongs to the
/// queue action, never covers content, and does not ask to be dismissed.
class _DoneFeedback extends StatelessWidget {
  const _DoneFeedback({super.key, required this.state});

  final _DoneFeedbackState state;

  @override
  Widget build(BuildContext context) {
    final bool failed = state.phase == _DoneFeedbackPhase.failed;
    final bool saving = state.phase == _DoneFeedbackPhase.saving;
    final Color color = failed ? Console.redSoft : Console.green;
    final String label = failed
        ? 'Could not move · try again'
        : saving
        ? 'Moving to Done…'
        : 'Moved to Done';

    return Semantics(
      liveRegion: true,
      label: label,
      excludeSemantics: true,
      child: Container(
        constraints: const BoxConstraints(minHeight: 42),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: Console.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: .42)),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Console.shadow,
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (saving)
              SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: color,
                  backgroundColor: color.withValues(alpha: .16),
                ),
              )
            else
              Icon(
                failed ? Icons.error_outline_rounded : Icons.check_rounded,
                size: 18,
                color: color,
              ),
            const SizedBox(width: 9),
            Text(
              label.toUpperCase(),
              style: ConsoleText.chip.copyWith(color: color),
            ),
          ],
        ),
      ),
    );
  }
}

/// Single definition of what each bucket contains — used both to filter the
/// list and to count the chips, so the two can never disagree.
bool _matches(RecordingFilter filter, Recording item) => switch (filter) {
  RecordingFilter.all => true,
  RecordingFilter.queue =>
    item.status == RecordingStatus.pendingTranscription ||
        item.status == RecordingStatus.transcribing,
  RecordingFilter.ready => item.status == RecordingStatus.completed,
  RecordingFilter.failed => item.status == RecordingStatus.failed,
  // Persisted and verified, but not handed to a processor yet.
  RecordingFilter.raw => item.status == RecordingStatus.saved,
};

/// Single definition of the review axis, for the same reason [_matches] is one:
/// the chip counts and the list must be answering the same question.
///
/// A capture scheduled for later (#383) is off the desk until its date, so
/// OFF DESK lists what is waiting beside what was handed off.
bool _matchesReview(ReviewFilter filter, Recording item, DateTime now) =>
    switch (filter) {
      ReviewFilter.all => true,
      ReviewFilter.desk => item.isOnDeskAt(now),
      ReviewFilter.handedOff => !item.isOnDeskAt(now),
    };

/// Single definition of the capture type axis, matching [_matches] and [_matchesReview].
bool _matchesType(CaptureTypeFilter filter, Recording item) => switch (filter) {
  CaptureTypeFilter.all => true,
  CaptureTypeFilter.audio => item.segments.any(
      (CaptureSegment segment) => segment.type.isPlayableAudio,
    ),
  CaptureTypeFilter.image => item.type == CaptureType.image,
  CaptureTypeFilter.text => item.type == CaptureType.text,
  CaptureTypeFilter.video => item.type == CaptureType.video,
  CaptureTypeFilter.file => item.type == CaptureType.file,
};

/// Keyboard control for the queue.
///
/// The app is desktop-first — it ships system-wide global hotkeys — and until
/// this existed the window itself had exactly one key binding in it (Escape,
/// in the editor). Reaching the third card meant roughly fifteen presses of
/// Tab, because every card contributes three to five focusable buttons.
///
/// `CallbackShortcuts` reacts only while focus is inside its subtree, which is
/// why the [focusNode] is `autofocus` and `canRequestFocus`: without a focus
/// owner the bindings would exist and never fire — the same trap the editor's
/// Escape fell into. `skipTraversal` keeps it out of the Tab order, so this
/// node never becomes a stop the user has to press through.
///
class _QueueShortcuts extends StatelessWidget {
  const _QueueShortcuts({
    required this.focusNode,
    required this.onNext,
    required this.onPrevious,
    required this.onOpen,
    required this.onSearch,
    required this.onListenOutcome,
    required this.onReplyOutcome,
    required this.onClearFocus,
    required this.onToggleSelect,
    required this.onMerge,
    required this.onSelectAll,
    required this.child,
  });

  final FocusNode focusNode;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final VoidCallback onOpen;
  final VoidCallback onSearch;
  final VoidCallback onListenOutcome;
  final VoidCallback onReplyOutcome;
  final VoidCallback onClearFocus;
  final VoidCallback onToggleSelect;
  final VoidCallback onMerge;
  final VoidCallback onSelectAll;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.arrowDown): onNext,
        const SingleActivator(LogicalKeyboardKey.arrowUp): onPrevious,
        // Reading a capture is what the list is *for*, so it takes the key a
        // list already means it with. `O` would have been a second mnemonic
        // for the one thing every row does.
        //
        // A single-line field does not insert a newline, so `Enter` reaches this layer
        // unhandled, and submitting a search query would have opened whatever
        // row the keyboard was last on.
        const SingleActivator(LogicalKeyboardKey.enter): _unlessTyping(onOpen),
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _unlessTyping(
          onOpen,
        ),
        const SingleActivator(LogicalKeyboardKey.escape): onClearFocus,
        // Both spellings: control on Linux/Windows, meta on macOS.
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): onSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): onSearch,
        // Spoken review of the selected row's agent outcome (#252). Chords,
        // not letters: single-key actions were taken out of this layer (#219),
        // and Shift keeps them clear of the app's Ctrl/Cmd bindings.
        const SingleActivator(
          LogicalKeyboardKey.keyL,
          control: true,
          shift: true,
        ): onListenOutcome,
        const SingleActivator(
          LogicalKeyboardKey.keyL,
          meta: true,
          shift: true,
        ): onListenOutcome,
        const SingleActivator(
          LogicalKeyboardKey.keyR,
          control: true,
          shift: true,
        ): onReplyOutcome,
        const SingleActivator(
          LogicalKeyboardKey.keyR,
          meta: true,
          shift: true,
        ): onReplyOutcome,
      },
      // Multi-select (#546): `x` toggles the focused row, `m` opens the merge
      // preview, Ctrl/Cmd+A selects every visible row. Letters cannot go
      // through `CallbackShortcuts` like the keys above: it reports every
      // matching press as handled, and a handled press never reaches the text
      // input, so typing `x` in the search box would lose the letter. An
      // action that is disabled while typing makes `Shortcuts` answer
      // `ignored` instead.
      child: Shortcuts(
        shortcuts: <ShortcutActivator, Intent>{
          const SingleActivator(LogicalKeyboardKey.keyX): VoidCallbackIntent(
            onToggleSelect,
          ),
          const SingleActivator(LogicalKeyboardKey.keyM): VoidCallbackIntent(
            onMerge,
          ),
          const SingleActivator(LogicalKeyboardKey.keyA, control: true):
              VoidCallbackIntent(onSelectAll),
          const SingleActivator(LogicalKeyboardKey.keyA, meta: true):
              VoidCallbackIntent(onSelectAll),
        },
        child: Actions(
          actions: <Type, Action<Intent>>{
            VoidCallbackIntent: _UnlessTypingAction(),
          },
          child: Focus(
            focusNode: focusNode,
            autofocus: true,
            skipTraversal: true,
            child: child,
          ),
        ),
      ),
    );
  }

  /// Drops the press when the caret is in a text field — the search box, or a
  /// field in the inline editor.
  ///
  /// Asked of the focus manager rather than of this tab's own search node: the
  /// editor's title and transcript fields live in the same subtree, and a
  /// binding that only knew about one of them would be a bug the next field
  /// reintroduces.
  ///
  /// The ancestor lookup is the part that is easy to get wrong: a focused
  /// field's primary focus node belongs to the `Focus` *inside* `EditableText`,
  /// so the node's own widget is a `Focus` — identical to this layer's own
  /// node, and to every other focus scope on the page. Only the ancestor
  /// separates them.
  VoidCallback _unlessTyping(VoidCallback action) => () {
    if (_isTyping()) return;
    action();
  };
}

bool _isTyping() =>
    FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<EditableText>() !=
    null;

/// Runs the intent's callback, and is disabled while the caret is in a text
/// field, so the press is reported unhandled and stays ordinary typing.
class _UnlessTypingAction extends Action<VoidCallbackIntent> {
  @override
  bool isEnabled(VoidCallbackIntent intent) => !_isTyping();

  @override
  Object? invoke(VoidCallbackIntent intent) {
    intent.callback();
    return null;
  }
}

/// [hasAny] separates "this install has captured nothing" from "the filters
/// excluded everything", which is the same fact the panel's icon and blurb
/// switch on. The review axis wins the wording when it is the one narrowing the
/// list, because clearing the desk is an outcome worth naming rather than an
/// absence to apologise for.
String _emptyLabel(
  RecordingFilter filter,
  ReviewFilter review, {
  CaptureTypeFilter type = CaptureTypeFilter.all,
  PriorityFilter priority = PriorityFilter.all,
  required bool hasAny,
}) {
  if (!hasAny) return 'Nothing captured yet.';
  if (type != CaptureTypeFilter.all || priority != PriorityFilter.all) {
    return 'Nothing matches the selected filters.';
  }
  if (filter != RecordingFilter.all && review != ReviewFilter.all) {
    return 'Nothing matches the selected status and review filters.';
  }
  if (filter == RecordingFilter.all) {
    return switch (review) {
      ReviewFilter.desk => "Desk clear — it's all with someone.",
      ReviewFilter.handedOff => 'Nothing handed off yet.',
      ReviewFilter.all => 'Nothing matches the current filters.',
    };
  }
  return switch (filter) {
    RecordingFilter.all => 'Nothing matches the current filters.',
    RecordingFilter.queue => 'The processing queue is empty.',
    RecordingFilter.ready => 'No finished output yet.',
    RecordingFilter.failed => 'No failed jobs.',
    RecordingFilter.raw => 'Nothing waiting to be queued.',
  };
}

class _DayHeaderDelegate extends SliverPersistentHeaderDelegate {
  _DayHeaderDelegate(this.label);

  final String label;

  @override
  double get minExtent => QueueDayHeader.height;

  @override
  double get maxExtent => QueueDayHeader.height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) => QueueDayHeader(label: label);

  // Always rebuilt: the header paints palette colours, and a theme swap must
  // reach it even though its label did not change.
  @override
  bool shouldRebuild(_DayHeaderDelegate oldDelegate) => true;
}

/// `Queue` and its counter, on the toolbar line in the master–detail layout.
class _ToolbarTitle extends StatelessWidget {
  _ToolbarTitle({required this.total, required this.reviewed});

  final int total;
  final int reviewed;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: <Widget>[
        Text('Queue', style: ConsoleText.cardTitle.copyWith(fontSize: 18)),
        const SizedBox(width: 10),
        Text('$total · $reviewed clear', style: ConsoleText.counter),
      ],
    );
  }
}

class _DensityToggle extends StatelessWidget {
  _DensityToggle({required this.value, required this.onChanged});

  final QueueDensity value;
  final ValueChanged<QueueDensity> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Console.surfaceRaised,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (final QueueDensity option in QueueDensity.values)
            Semantics(
              button: true,
              selected: option == value,
              label: '${option.label} rows',
              excludeSemantics: true,
              child: InkWell(
                onTap: () => onChanged(option),
                borderRadius: BorderRadius.circular(6),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: option == value
                        ? Console.surface
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    option.label,
                    style: ConsoleText.body.copyWith(
                      fontSize: 12,
                      color: option == value ? Console.text : Console.muted,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The red line plus the button that ends the state: SET UP ENCRYPTION
/// for an account that was never set up, UNLOCK for one this device holds
/// no key to. While plaintext is still unconfirmed, SYNC WITHOUT
/// ENCRYPTION sits beside SET UP as the one-time opt-out. The dialog reports
/// back through the service the banner already listens to, so there is
/// nothing to return.
class _EncryptionBanner extends StatelessWidget {
  _EncryptionBanner({required this.e2ee});

  final E2eeService e2ee;

  @override
  Widget build(BuildContext context) {
    final bool locked = e2ee.isLocked;
    final bool unconfirmed = e2ee.isPlaintextUnconfirmed;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ErrorBanner(
            message: locked
                ? QueueTab.lockedBanner
                : unconfirmed
                ? QueueTab.unconfirmedBanner
                : QueueTab.notEncryptedBanner,
          ),
          Wrap(
            alignment: WrapAlignment.end,
            children: <Widget>[
              if (unconfirmed)
                TextButton(
                  onPressed: () => unawaited(e2ee.confirmPlaintext().catchError((Object _) {})),
                  style: TextButton.styleFrom(foregroundColor: Console.red),
                  child: const Text('SYNC WITHOUT ENCRYPTION'),
                ),
              TextButton.icon(
                onPressed: () => showE2eePassphraseDialog(context, e2ee),
                icon: Icon(
                  locked ? Icons.lock_open_rounded : Icons.enhanced_encryption_rounded,
                  size: 16,
                ),
                label: Text(locked ? 'UNLOCK' : 'SET UP ENCRYPTION'),
                style: TextButton.styleFrom(foregroundColor: Console.red),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A large batch of deletes pulled from another device, parked in the local
/// trash until the user accepts it (#304). Nothing was unlinked yet.
class _HeldDeletesBanner extends StatelessWidget {
  _HeldDeletesBanner({required this.files, required this.onConfirm});

  final int files;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ErrorBanner(
            message:
                'Another device deleted recordings · $files '
                '${files == 1 ? 'file' : 'files'} kept in the recordings '
                "folder's .trash · CONFIRM removes them after 30 days",
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: onConfirm,
              style: TextButton.styleFrom(foregroundColor: Console.red),
              child: const Text('CONFIRM'),
            ),
          ),
        ],
      ),
    );
  }
}

class _CloudSyncStatus extends StatelessWidget {
  const _CloudSyncStatus({required this.progress, this.e2ee});

  final CloudSyncProgress progress;
  final E2eeService? e2ee;

  /// The line under NOTES and FILES. Red unless sealed: plaintext is the
  /// state #297 found shipping silently, and locked means the run that
  /// opened this panel was refused.
  static String encryptionStatus(E2eeService e2ee) {
    if (e2ee.isUnlocked) return 'ENCRYPTION · end-to-end, sealed on this device';
    if (e2ee.isPlaintextUnconfirmed) {
      return 'ENCRYPTION · NOT CONFIRMED, sync paused until you choose';
    }
    if (e2ee.keyOnServer == false) {
      return 'ENCRYPTION · NOT ENCRYPTED, notes and files leave in plaintext';
    }
    return 'ENCRYPTION · LOCKED, sync paused until this device is unlocked';
  }

  @override
  Widget build(BuildContext context) {
    final bool complete = progress.stage == CloudSyncStage.complete;
    final bool metadataActive = progress.stage == CloudSyncStage.metadata;
    final bool storageActive = progress.stage == CloudSyncStage.storage;
    final bool metadataPassed =
        progress.stage.index > CloudSyncStage.metadata.index;
    final bool storagePassed = complete;
    final SupabaseSyncResult? metadata = progress.supabase;
    final MediaSyncResult? storage = progress.media;
    final String title = switch (progress.stage) {
      CloudSyncStage.checking => 'Checking sync setup…',
      CloudSyncStage.metadata => 'Checking notes and changes…',
      CloudSyncStage.storage => 'Checking files…',
      CloudSyncStage.complete =>
        metadata == null && storage == null
            ? 'Cloud sync is not configured'
            : metadata?.success == false || storage?.success == false
            ? 'Sync finished with issues'
            : 'Sync complete',
    };

    return Semantics(
      liveRegion: true,
      label: title,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: Console.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Console.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: Text(
                title,
                key: ValueKey<String>(title),
                style: ConsoleText.body.copyWith(fontSize: 12),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: _stepBar(
                    metadataActive,
                    metadataPassed,
                    metadata?.success,
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _stepBar(
                    storageActive,
                    storagePassed,
                    storage?.success,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 7),
            Text(
              'NOTES · ${_metadataStatus(metadata, metadataActive, metadataPassed)}',
              style: ConsoleText.chip.copyWith(color: Console.muted),
            ),
            const SizedBox(height: 3),
            Text(
              'FILES · ${_storageStatus(storage, storageActive, storagePassed)}',
              style: ConsoleText.chip.copyWith(color: Console.muted),
            ),
            // Only for a signed-in user: signed out, no run uses the
            // transport, so there is no sealed-or-plain fact to state.
            if (e2ee case final E2eeService e2ee when e2ee.hasIdentity) ...<Widget>[
              const SizedBox(height: 3),
              ListenableBuilder(
                listenable: e2ee,
                builder: (BuildContext context, Widget? _) => Text(
                  encryptionStatus(e2ee),
                  style: ConsoleText.chip.copyWith(
                    color: e2ee.isUnlocked ? Console.muted : Console.red,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _stepBar(bool active, bool passed, bool? success) {
    if (active) {
      return SizedBox(
        height: 4,
        child: LinearProgressIndicator(
          color: Console.accent,
          backgroundColor: Console.track,
        ),
      );
    }
    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      height: 4,
      decoration: BoxDecoration(
        color: !passed
            ? Console.track
            : success == false
            ? Console.red
            : success == null
            ? Console.muted
            : Console.green,
        borderRadius: BorderRadius.circular(4),
      ),
    );
  }

  String _metadataStatus(SupabaseSyncResult? result, bool active, bool passed) {
    if (active) return 'checking';
    if (!passed) return 'waiting';
    if (result == null) return 'not configured';
    if (!result.success) return result.failureReason ?? 'failed';
    return '${result.pushed} sent · ${result.pulled} received';
  }

  String _storageStatus(MediaSyncResult? result, bool active, bool passed) {
    if (active) return 'checking';
    if (!passed) return 'waiting';
    if (result == null) return 'not configured';
    if (!result.success) return result.failureReason ?? 'failed';
    final String moved =
        '${result.uploaded} uploaded · ${result.downloaded} downloaded';
    if (result.quarantined == 0) return moved;
    return '$moved · ${result.quarantined} quarantined';
  }
}

/// Sync as a quiet outlined button; the state is a dot, not a green slab.
class _SyncButton extends StatelessWidget {
  _SyncButton({required this.syncing, required this.onPressed});

  final bool syncing;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: syncing ? null : onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: Console.text,
        disabledForegroundColor: Console.muted,
        side: BorderSide(color: Console.border),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        minimumSize: const Size(0, 32),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (syncing)
            SyncSpinIcon(isSyncing: true, size: 12, color: Console.accent)
          else
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: Console.green,
                shape: BoxShape.circle,
              ),
            ),
          const SizedBox(width: 8),
          Text(
            syncing ? 'Syncing…' : 'Sync cloud',
            style: ConsoleText.body.copyWith(fontSize: 12),
          ),
        ],
      ),
    );
  }
}

/// A capture on a phone, full screen: the detail panel, or the editor while
/// editing. Reads through [controller] by id so it follows the capture as it
/// moves, and pops itself once the id stops resolving. A horizontal swipe
/// outside the editor steps to the neighbouring capture: left is the next one
/// down the queue, right the one above.
class _CaptureDetailPage extends StatefulWidget {
  const _CaptureDetailPage({
    required this.controller,
    required this.recordingId,
    required this.neighbour,
    required this.onShown,
    required this.panelBuilder,
    required this.editorBuilder,
    required this.onEditingChanged,
  });

  final RecordingsController controller;
  final String recordingId;

  /// The id [delta] rows away from the given one in the queue, or null past
  /// either end.
  final String? Function(String id, int delta) neighbour;
  final ValueChanged<String> onShown;
  final Widget Function(Recording, VoidCallback onEdit) panelBuilder;
  final Widget Function(Recording, VoidCallback onDone) editorBuilder;

  /// The id being edited, or null when the editor closes.
  final ValueChanged<String?> onEditingChanged;

  @override
  State<_CaptureDetailPage> createState() => _CaptureDetailPageState();
}

class _CaptureDetailPageState extends State<_CaptureDetailPage> {
  late String _id = widget.recordingId;
  bool _editing = false;
  bool _popped = false;

  void _setEditing(bool value) {
    setState(() => _editing = value);
    widget.onEditingChanged(value ? _id : null);
  }

  Offset? _swipeStart;
  Duration _swipeStartTime = Duration.zero;

  void _onPointerDown(PointerDownEvent event) {
    _swipeStart = event.position;
    _swipeStartTime = event.timeStamp;
  }

  /// Read from raw pointers rather than a drag recognizer: the panel's
  /// `SelectionArea` claims every drag in the gesture arena, so a
  /// `GestureDetector` here would never hear one.
  void _onPointerUp(PointerUpEvent event) {
    final Offset? start = _swipeStart;
    _swipeStart = null;
    if (start == null) return;
    final Offset delta = event.position - start;
    final Duration elapsed = event.timeStamp - _swipeStartTime;
    // Mostly sideways, far enough and quick: a page turn, not a scroll, a
    // tap or a hand resting on the screen.
    if (delta.dx.abs() < 60 ||
        delta.dx.abs() < delta.dy.abs() * 2 ||
        elapsed > const Duration(milliseconds: 600)) {
      return;
    }
    final String? next = widget.neighbour(_id, delta.dx < 0 ? 1 : -1);
    if (next == null) return;
    unawaited(HapticFeedback.selectionClick());
    setState(() => _id = next);
    widget.onShown(next);
  }

  Recording? _resolve() {
    for (final Recording item in widget.controller.recordings) {
      if (item.id == _id) return item;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (BuildContext context, Widget? _) {
        final Recording? recording = _resolve();
        if (recording == null) {
          if (!_popped) {
            _popped = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && Navigator.of(context).canPop()) {
                Navigator.of(context).pop();
              }
            });
          }
          return Scaffold(backgroundColor: Console.background);
        }
        return Scaffold(
          backgroundColor: Console.background,
          appBar: AppBar(
            backgroundColor: Console.background,
            foregroundColor: Console.text,
            elevation: 0,
            scrolledUnderElevation: 0,
            titleSpacing: 0,
            title: Text(
              _editing ? 'Edit capture' : 'Queue',
              style: ConsoleText.cardTitle.copyWith(fontSize: 16),
            ),
            shape: Border(bottom: BorderSide(color: Console.border)),
          ),
          body: _editing
              ? SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(10, 12, 10, 32),
                  child: widget.editorBuilder(
                    recording,
                    () => _setEditing(false),
                  ),
                )
              : Listener(
                  onPointerDown: _onPointerDown,
                  onPointerUp: _onPointerUp,
                  onPointerCancel: (_) => _swipeStart = null,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 150),
                    child: KeyedSubtree(
                      key: ValueKey<String>(recording.id),
                      child: widget.panelBuilder(
                        recording,
                        () => _setEditing(true),
                      ),
                    ),
                  ),
                ),
        );
      },
    );
  }
}
