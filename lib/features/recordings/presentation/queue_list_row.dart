import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../../projects/data/native_agent_jobs.dart';
import '../../settings/domain/queue_density.dart';
import '../../transcription/data/transcription_service.dart';
import '../domain/capture_type.dart';
import '../domain/recording.dart';
import 'agent_runs.dart';
import 'card_parts.dart';

/// One capture in the master list of the wide Queue.
///
/// A row is for *finding* a capture. The one action it carries is the done
/// check at its end — closing captures is what the list is worked through
/// for, and opening each one to reach Mark done made that a two-step chore.
/// Every other action, the transcript, the durability line and the copy
/// buttons live in the detail panel beside the list. What stays is exactly what tells two neighbours
/// apart at a glance — the category dot, the title, up to three tags, one
/// summary line, the project and two mono columns of time.
///
/// Colour appears in one place only, the dot. A tinted title or row
/// background would make the colour of a category louder than the capture
/// itself.
class QueueListRow extends StatelessWidget {
  QueueListRow({
    super.key,
    required this.recording,
    required this.selected,
    required this.isEnriching,
    required this.density,
    required this.onTap,
    this.projectName,
    this.narrow = false,
    this.onToggleDone,
    this.isMarkingDone = false,
    this.agentJobs,
    this.mergeSelected = false,
    this.onToggleMergeSelection,
    this.mergeSelectionEnabled = true,
    this.anyMergeSelected = false,
    this.mergeSelectionMode = false,
    this.onLongPress,
  });

  final Recording recording;
  final bool selected;
  final bool isEnriching;
  final QueueDensity density;
  final VoidCallback onTap;
  final String? projectName;

  /// The phone form: no project, duration or tags, so the title and summary
  /// keep the width a 393 px screen can spare. Both facts are one tap away
  /// in the detail page.
  final bool narrow;

  /// Marks the capture done, or reopens it. Null draws no check, which keeps
  /// the row as it was for a host that offers no such action.
  final VoidCallback? onToggleDone;

  /// The done write is in flight: the check shows a spinner and ignores taps.
  final bool isMarkingDone;

  /// Null hides the AGENT pill.
  final NativeAgentJobs? agentJobs;

  /// Selects this capture for a non-destructive merge. Null keeps the row
  /// usable in hosts that do not offer multi-selection.
  final bool mergeSelected;
  final ValueChanged<bool>? onToggleMergeSelection;
  final bool mergeSelectionEnabled;

  /// Some row is selected: the desktop checkbox stops being muted on every
  /// row, so a selection in progress shows where to extend it.
  final bool anyMergeSelected;

  /// The phone's selection mode (long-press entered): the leading slot shows a
  /// selection mark and the done check gives way to it. Only read when
  /// [narrow]; a phone row has no checkbox at rest.
  final bool mergeSelectionMode;

  /// Long-press, which on a phone starts selecting.
  final VoidCallback? onLongPress;

  /// Rendered instead of the summary while the model reads the capture, so a
  /// row that is about to change says so instead of showing a stale line.
  static const String analyzingLine =
      'Analyzing: title, category, summary, tags';

  static const double _projectWidth = 120;
  static const double _durationWidth = 48;
  static const double _timeWidth = 56;
  static const double _gap = 12;

  @override
  Widget build(BuildContext context) =>
      _RowHover(builder: (BuildContext context, bool active) =>
          _content(context, active));

  Widget _content(BuildContext context, bool active) {
    final bool comfortable = density == QueueDensity.comfortable;
    // Silence is a failed capture (retryable) but not an error to look at.
    final bool failed =
        recording.status == RecordingStatus.failed &&
        recording.error?.trim() != noSpeechMessage;
    final bool processing =
        isEnriching || recording.status == RecordingStatus.transcribing;
    final TextStyle monoStyle = ConsoleText.cardMeta.copyWith(
      color: Console.muted,
    );

    return Material(
      color: selected
          ? Console.accent.withValues(alpha: .10)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        hoverColor: Console.surfaceRaised,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: narrow ? 12 : 16,
            // 10 px on a phone, not 8: two lines plus this clears the 44 px
            // touch target the row has to be.
            vertical: comfortable ? 14 : (narrow ? 10 : 8),
          ),
          decoration: BoxDecoration(
            border: selected
                ? Border.all(color: Console.accent.withValues(alpha: .30))
                : Border(
                    bottom: BorderSide(
                      color: Console.border.withValues(alpha: .6),
                    ),
                  ),
          ),
          child: Row(
            children: <Widget>[
              if (onToggleMergeSelection != null && !narrow) ...<Widget>[
                // Muted at rest, never absent: it is the only way to start a
                // selection with a pointer that has no modifier key.
                AnimatedOpacity(
                  duration: const Duration(milliseconds: 120),
                  opacity:
                      active || selected || mergeSelected || anyMergeSelected
                      ? 1
                      : .35,
                  child: Semantics(
                    container: true,
                    label: 'Select ${displayNameFor(recording)} to merge',
                    checked: mergeSelected,
                    excludeSemantics: true,
                    child: Checkbox(
                      value: mergeSelected,
                      onChanged: mergeSelectionEnabled
                          ? (bool? value) =>
                              onToggleMergeSelection!(value ?? false)
                          : null,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ] else if (narrow && mergeSelectionMode) ...<Widget>[
                Semantics(
                  container: true,
                  label: 'Select ${displayNameFor(recording)} to merge',
                  checked: mergeSelected,
                  excludeSemantics: true,
                  child: Icon(
                    mergeSelected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 24,
                    color: mergeSelected ? Console.accent : Console.dimText,
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                // The row's own semantics cover its content only, so the
                // check beside it stays a separate control for a screen
                // reader rather than being swallowed into the row's label.
                child: Semantics(
                  button: true,
                  selected: selected,
                  label: displayNameFor(recording),
                  excludeSemantics: true,
                  onTap: onTap,
                  onLongPress: onLongPress,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      _Dot(
                        // State outranks label, as on the phone row: a failure or a
                        // job still running is the thing that changes, so it takes
                        // the one colour this row spends.
                        color: failed
                            ? Console.red
                            : processing ||
                                  recording.status != RecordingStatus.completed
                            ? Console.accent
                            : categoryColorFor(recording.category),
                        pulse: processing,
                      ),
                      const SizedBox(width: _gap),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            // No tags on a phone: at 393 px they can only be
                            // bought with the title, which is what tells rows apart.
                            _TitleLine(recording: recording, showTags: !narrow),
                            const SizedBox(height: 3),
                            Text(
                              _secondLine(),
                              maxLines: comfortable ? 2 : 1,
                              overflow: TextOverflow.ellipsis,
                              style: ConsoleText.body.copyWith(
                                fontSize: 13,
                                height: 1.45,
                                color: failed ? Console.redSoft : Console.muted,
                              ),
                            ),
                            // The one running stage a row can show without
                            // opening the capture: the pulse dot says it is
                            // moving, this says it is the row to watch.
                            if (processing) ...<Widget>[
                              const SizedBox(height: 6),
                              ScanLine(height: 2),
                            ],
                          ],
                        ),
                      ),
                      if (agentJobs != null &&
                          agentJobHandles(recording).isNotEmpty) ...<Widget>[
                        const SizedBox(width: _gap),
                        AgentRunPill(
                          jobs: agentJobs!,
                          handle: agentJobHandles(recording).first,
                        ),
                      ],
                      if (!narrow) ...<Widget>[
                        const SizedBox(width: _gap),
                        SizedBox(
                          width: _projectWidth,
                          child: Text(
                            projectName ?? '—',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ConsoleText.body.copyWith(
                              fontSize: 12,
                              color: Console.muted,
                            ),
                          ),
                        ),
                        const SizedBox(width: _gap),
                        SizedBox(
                          width: _durationWidth,
                          child: Text(
                            _duration(),
                            textAlign: TextAlign.right,
                            maxLines: 1,
                            style: monoStyle,
                          ),
                        ),
                      ],
                      const SizedBox(width: _gap),
                      SizedBox(
                        width: _timeWidth,
                        child: Text(
                          formatTimeOfDay(recording.createdAt),
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          style: monoStyle,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (onToggleDone != null && !mergeSelectionMode) ...<Widget>[
                SizedBox(width: narrow ? 4 : 8),
                _DoneCheck(
                  done: recording.isProcessedByUser,
                  busy: isMarkingDone,
                  // 44 px on a phone, the touch-target floor; the desktop row is denser.
                  size: narrow ? 44 : 34,
                  onTap: onToggleDone!,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// The summary when there is one; otherwise the stage the capture is in, so
  /// an un-enriched row still says something a neighbour does not.
  String _secondLine() {
    final String line = _stageOrText();
    final String? schedule = scheduleLabelFor(recording, DateTime.now());
    return schedule == null ? line : '$schedule · $line';
  }

  String _stageOrText() {
    if (isEnriching) return analyzingLine;
    switch (recording.status) {
      case RecordingStatus.saved:
        return 'Saved and verified · not handed to a processor yet';
      case RecordingStatus.pendingTranscription:
        return 'Queued for processing';
      case RecordingStatus.transcribing:
        return recording.type == CaptureType.image
            ? 'Extracting text from image…'
            : 'Transcribing speech to text…';
      case RecordingStatus.failed:
        return recording.error?.trim().isNotEmpty == true
            ? recording.error!.trim()
            : 'Processing failed · the source file is intact';
      case RecordingStatus.completed:
        break;
    }
    final String summary = (recording.summary ?? '').trim();
    if (summary.isNotEmpty) return summary;
    final String transcript = (recording.transcript ?? '').trim();
    if (transcript.isNotEmpty) return transcript.replaceAll('\n', ' ');
    return 'No text';
  }

  String _duration() {
    if (!recording.type.hasDuration || recording.totalDurationMs <= 0) {
      return '';
    }
    return formatDuration(Duration(milliseconds: recording.totalDurationMs));
  }
}

/// Tracks whether the pointer is over the row or focus sits inside it, for the
/// merge checkbox that is muted until one of the two.
class _RowHover extends StatefulWidget {
  _RowHover({required this.builder});

  final Widget Function(BuildContext context, bool active) builder;

  @override
  State<_RowHover> createState() => _RowHoverState();
}

class _RowHoverState extends State<_RowHover> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (bool value) => setState(() => _focused = value),
        child: widget.builder(context, _hovered || _focused),
      ),
    );
  }
}

/// The row's done toggle. Its own tap target: the gesture arena gives the tap
/// to this, the deepest recogniser, so checking a row never also selects or
/// opens it.
class _DoneCheck extends StatelessWidget {
  _DoneCheck({
    required this.done,
    required this.busy,
    required this.size,
    required this.onTap,
  });

  final bool done;
  final bool busy;
  final double size;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: done ? 'Reopen' : 'Mark done',
      waitDuration: const Duration(milliseconds: 400),
      child: Semantics(
        button: true,
        checked: done,
        label: done ? 'Reopen capture' : 'Mark capture done',
        excludeSemantics: true,
        child: SizedBox.square(
          dimension: size,
          child: InkResponse(
            onTap: busy ? null : onTap,
            radius: size / 2,
            child: Center(
              child: busy
                  ? SizedBox.square(
                      dimension: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Console.green,
                      ),
                    )
                  : Icon(
                      done
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 30,
                      // dimText, not dim: an empty circle is the control, and
                      // it has to be findable at rest.
                      color: done ? Console.green : Console.dimText,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TitleLine extends StatelessWidget {
  _TitleLine({required this.recording, this.showTags = true});

  final Recording recording;
  final bool showTags;

  @override
  Widget build(BuildContext context) {
    final List<String> tags = showTags ? recording.tags : const <String>[];
    final String tagLine = <String>[
      for (final String tag in tags.take(3)) '#$tag',
      if (tags.length > 3) '+${tags.length - 3}',
    ].join('  ');
    // Tags give way to the title, never the reverse: they get at most 40% of
    // the line, so a narrow list keeps the title legible and drops tags into
    // the ellipsis first.
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) => Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: <Widget>[
          Flexible(
            child: Text(
              displayNameFor(recording),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ConsoleText.cardTitle.copyWith(fontSize: 14),
            ),
          ),
          if (tagLine.isNotEmpty) ...<Widget>[
            const SizedBox(width: 10),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: (constraints.maxWidth * .4).clamp(0, 260),
              ),
              child: Text(
                tagLine,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ConsoleText.body.copyWith(
                  fontSize: 12,
                  color: Console.muted,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  _Dot({required this.color, required this.pulse});

  final Color color;
  final bool pulse;

  @override
  Widget build(BuildContext context) {
    if (pulse) return PulseDot(color: color, size: 8);
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

/// The sticky day label above a run of rows: `TODAY`, `YESTERDAY`, `29 SEP`.
class QueueDayHeader extends StatelessWidget {
  QueueDayHeader({super.key, required this.label});

  static const double height = 28;

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: Console.background,
        border: Border(
          bottom: BorderSide(color: Console.border.withValues(alpha: .6)),
        ),
      ),
      child: Text(
        label.toUpperCase(),
        style: ConsoleText.micro.copyWith(
          fontSize: 11,
          letterSpacing: 1.3,
          color: Console.muted,
        ),
      ),
    );
  }
}

const List<String> _months = <String>[
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// `Today`, `Yesterday`, `29 Sep`, or `29 Sep 2025` outside the current year.
/// Compared on local calendar days, never on a 24-hour difference, so a
/// capture from 23:50 is "yesterday" ten minutes later.
String queueDayLabel(DateTime value, DateTime now) {
  final DateTime day = DateUtils.dateOnly(value.toLocal());
  final DateTime today = DateUtils.dateOnly(now.toLocal());
  if (day == today) return 'Today';
  // Calendar arithmetic, not `subtract(Duration(days: 1))`: across a DST
  // change a 24-hour step lands at 23:00 or 01:00 and never equals a date.
  if (day == DateTime(today.year, today.month, today.day - 1)) {
    return 'Yesterday';
  }
  final String base = '${day.day} ${_months[day.month - 1]}';
  return day.year == today.year ? base : '$base ${day.year}';
}

/// A run of consecutive captures from one local day, in list order.
class QueueDayGroup {
  QueueDayGroup(this.label, this.items);

  final String label;
  final List<Recording> items;
}

/// Splits [items] into runs of the same local day **without re-sorting**:
/// the list order is the controller's, and the master list must agree with
/// the order the keyboard moves through.
List<QueueDayGroup> groupByDay(List<Recording> items, DateTime now) {
  final List<QueueDayGroup> groups = <QueueDayGroup>[];
  for (final Recording item in items) {
    final String label = queueDayLabel(item.createdAt, now);
    if (groups.isEmpty || groups.last.label != label) {
      groups.add(QueueDayGroup(label, <Recording>[item]));
    } else {
      groups.last.items.add(item);
    }
  }
  return groups;
}
