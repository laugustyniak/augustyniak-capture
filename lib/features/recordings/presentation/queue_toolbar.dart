import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../../projects/domain/project.dart';
import 'queue_priority.dart';
import 'queue_tab.dart';
import 'review_segments.dart';

/// Getters, not top-level variables. A `final`-in-effect module variable is
/// initialised lazily **once**, so the first field ever built would pin that
/// theme's colours into every field for the rest of the process — the same
/// staleness a `const` widget causes, one level up and with no compiler error
/// to announce it. `test/theme_test.dart` scans for both.
OutlineInputBorder get queueFieldBorder => OutlineInputBorder(
  borderRadius: const BorderRadius.all(Radius.circular(10)),
  borderSide: BorderSide(color: Console.border),
);

/// The toolbar's shared field shape. Search and the project selector are
/// different widgets on one line, so the decoration has to come from a single
/// place — two hand-copied `OutlineInputBorder`s is exactly how the tabs drifted
/// before `ConsoleField` existed.
InputDecoration get queueFieldDecoration => InputDecoration(
  isDense: true,
  contentPadding: const EdgeInsets.symmetric(vertical: 11),
  hintStyle: TextStyle(color: Console.dimText, fontSize: 13),
  prefixIconConstraints: const BoxConstraints(minWidth: 38),
  filled: true,
  // `surfaceRaised` (`--muted`), not `surface`: the field is a *well* inside a
  // panel, and with `surface` it would be a white box on a white card in the
  // light theme.
  fillColor: Console.surfaceRaised,
  border: queueFieldBorder,
  enabledBorder: queueFieldBorder,
  disabledBorder: queueFieldBorder,
  focusedBorder: OutlineInputBorder(
    borderRadius: const BorderRadius.all(Radius.circular(10)),
    borderSide: BorderSide(color: Console.accent),
  ),
);

/// Everything above the queue list, on one line.
///
/// It replaces a header block that had grown to four stacked rows — the review
/// progress strip, the search box, the project selector and five status chips —
/// costing roughly 300 px before the first capture was drawn. That stacking was
/// not a choice: the old strip had a single-line branch gated at 860 px while
/// the page is capped at [ConsolePageWidth.maxWidth] (880) minus its padding,
/// i.e. 832. **The branch could never run in the app**, only in a widget test
/// that sized its own window, so every real desktop window got the phone-shaped
/// stack.
///
/// Fitting it honestly meant giving up one thing, and it is the status chips:
/// five pills with counts cannot share a line with a segmented control, a
/// project selector and a field wide enough to type into. They become
/// [QueueStatusMenu], which keeps the active bucket and its count on the bar and
/// puts the other four one click away — still counted, so the menu can still
/// answer "how many failed" without changing the list.
///
/// The handed-off ratio survives as the 2 px hairline under the bar, down from a
/// 4 px bar inside a 72 px panel. Its `n / m` caption does **not**, and that was
/// measured rather than guessed: `OFF DESK 100` and `ANY 116` sit 60 px from a
/// `100 / 116` built out of exactly those two numbers, and the caption was
/// taking 74 px from the one control that genuinely needs width. The phone form
/// dropped the same caption for the same reason a release earlier. The ratio is
/// still spoken — the line carries the sentence in its semantics — and still
/// visible, on the segments the user taps to act on it.
class QueueToolbar extends StatelessWidget {
  QueueToolbar({
    super.key,
    required this.total,
    required this.reviewed,
    required this.reviewFilter,
    required this.onReviewChanged,
    required this.searchController,
    required this.searchFocusNode,
    required this.searchQuery,
    required this.onSearchChanged,
    required this.projects,
    required this.selectedProjectId,
    required this.onProjectChanged,
    required this.typeFilter,
    required this.typeCounts,
    required this.onTypeChanged,
    required this.statusFilter,
    required this.counts,
    required this.onStatusChanged,
    this.priorityFilter = PriorityFilter.all,
    this.priorityCounts = const <PriorityFilter, int>{},
    this.onPriorityChanged,
    this.sort = QueueSort.newest,
    this.onSortChanged,
    this.overdue,
    this.leading,
    this.trailing = const <Widget>[],
  });

  /// Below this the bar splits into two rows. Derived from what the row needs
  /// rather than from a device class: the segments, the status button and the
  /// selector claim a fixed share, and what is left has to stay wide enough to
  /// read a query back in.
  static const double singleLineWidth = 700;

  /// What the icon-only [QueuePriorityMenu] adds to the single line. The bar
  /// had no slack left at [singleLineWidth] — with a project selector the
  /// search field was down to a few pixels — so the line is only kept when it
  /// can pay for the extra control, and the labelled form goes to the second
  /// row of the stacked layout instead.
  static const double _compactPriorityWidth = 58;
  static const double _projectWidth = 144;

  final int total;
  final int reviewed;
  final ReviewFilter reviewFilter;
  final ValueChanged<ReviewFilter> onReviewChanged;

  final TextEditingController searchController;

  /// Owned by the tab so `Ctrl+F` and `/` have somewhere to send focus.
  final FocusNode searchFocusNode;
  final String searchQuery;
  final ValueChanged<String> onSearchChanged;

  final List<Project> projects;
  final String? selectedProjectId;
  final ValueChanged<String?> onProjectChanged;

  final CaptureTypeFilter typeFilter;
  final Map<CaptureTypeFilter, int> typeCounts;
  final ValueChanged<CaptureTypeFilter> onTypeChanged;

  final RecordingFilter statusFilter;
  final Map<RecordingFilter, int> counts;
  final ValueChanged<RecordingFilter> onStatusChanged;

  /// The priority filter and the sort share one button ([QueuePriorityMenu]).
  /// Both callbacks null hides it, so a host that never wired priority renders
  /// the bar exactly as before.
  final PriorityFilter priorityFilter;
  final Map<PriorityFilter, int> priorityCounts;
  final ValueChanged<PriorityFilter>? onPriorityChanged;
  final QueueSort sort;
  final ValueChanged<QueueSort>? onSortChanged;

  /// The [QueueOverduePill], or null while nothing is overdue.
  final Widget? overdue;

  /// The master–detail Queue's page title, drawn on the bar instead of above
  /// it. Null keeps the bar as it was.
  final Widget? leading;

  /// Controls pushed to the bar's right end (density, sync). When any are
  /// given the search field stops taking all the slack and holds
  /// [_searchMaxWidth] instead — on a 2560 px window an `Expanded` field
  /// would be a metre of empty box.
  final List<Widget> trailing;

  static const double _searchMaxWidth = 480;

  @override
  Widget build(BuildContext context) {
    final double progress = total == 0 ? 0 : reviewed / total;
    final bool allHandedOff = total > 0 && reviewed == total;

    return Container(
      decoration: BoxDecoration(
        color: Console.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Console.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                final Widget search = QueueSearchField(
                  controller: searchController,
                  focusNode: searchFocusNode,
                  value: searchQuery,
                  onChanged: onSearchChanged,
                );
                final Widget segments = ReviewSegments(
                  total: total,
                  reviewed: reviewed,
                  filter: reviewFilter,
                  onChanged: onReviewChanged,
                );
                final Widget type = QueueTypeMenu(
                  selected: typeFilter,
                  counts: typeCounts,
                  onSelected: onTypeChanged,
                );
                final Widget status = QueueStatusMenu(
                  selected: statusFilter,
                  counts: counts,
                  onSelected: onStatusChanged,
                );
                final bool hasPriority =
                    onPriorityChanged != null && onSortChanged != null;
                Widget priorityMenu({bool compact = false}) =>
                    QueuePriorityMenu(
                      selected: priorityFilter,
                      counts: priorityCounts,
                      onSelected: onPriorityChanged!,
                      sort: sort,
                      onSortChanged: onSortChanged!,
                      compact: compact,
                    );
                final Widget? priority = hasPriority ? priorityMenu() : null;
                final Widget? project = projects.isEmpty
                    ? null
                    : QueueProjectFilter(
                        projects: projects,
                        selectedId: selectedProjectId,
                        onChanged: onProjectChanged,
                        compact: true,
                      );
                if (leading != null || trailing.isNotEmpty) {
                  return Row(
                    children: <Widget>[
                      if (leading != null) ...<Widget>[
                        leading!,
                        const SizedBox(width: 16),
                      ],
                      Flexible(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxWidth: _searchMaxWidth,
                          ),
                          child: search,
                        ),
                      ),
                      const SizedBox(width: 8),
                      segments,
                      const SizedBox(width: 8),
                      type,
                      const SizedBox(width: 8),
                      status,
                      if (priority != null) ...<Widget>[
                        const SizedBox(width: 8),
                        priority,
                      ],
                      if (overdue != null) ...<Widget>[
                        const SizedBox(width: 8),
                        overdue!,
                      ],
                      if (project != null) ...<Widget>[
                        const SizedBox(width: 8),
                        SizedBox(width: _projectWidth, child: project),
                      ],
                      const Spacer(),
                      for (final Widget widget in trailing) ...<Widget>[
                        const SizedBox(width: 8),
                        widget,
                      ],
                    ],
                  );
                }
                if (constraints.maxWidth >=
                    singleLineWidth +
                        (hasPriority ? _compactPriorityWidth : 0)) {
                  return Row(
                    children: <Widget>[
                      // The only flex child: everything beside it is a control
                      // at its natural width, and the query field takes what is
                      // left rather than squeezing a count off the bar.
                      Expanded(child: search),
                      const SizedBox(width: 8),
                      segments,
                      const SizedBox(width: 8),
                      type,
                      const SizedBox(width: 8),
                      status,
                      if (hasPriority) ...<Widget>[
                        const SizedBox(width: 8),
                        priorityMenu(compact: true),
                      ],
                      if (overdue != null) ...<Widget>[
                        const SizedBox(width: 8),
                        overdue!,
                      ],
                      if (project != null) ...<Widget>[
                        const SizedBox(width: 8),
                        SizedBox(width: _projectWidth, child: project),
                      ],
                    ],
                  );
                }

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(child: search),
                        const SizedBox(width: 8),
                        type,
                        const SizedBox(width: 8),
                        status,
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: <Widget>[
                        // Scrolls rather than wraps: a segmented control that
                        // reflows onto two lines stops reading as one control.
                        Flexible(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: segments,
                          ),
                        ),
                        // Second row, beside the segments: the first one
                        // already spends its width on search, type and status.
                        if (priority != null) ...<Widget>[
                          const SizedBox(width: 8),
                          priority,
                        ],
                        if (overdue != null) ...<Widget>[
                          const SizedBox(width: 8),
                          overdue!,
                        ],
                        if (project != null) ...<Widget>[
                          const SizedBox(width: 8),
                          SizedBox(width: _projectWidth, child: project),
                        ],
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
          // Full-bleed under the bar rather than inset inside it, so the line
          // reads as the bar's own edge filling up rather than as a widget
          // parked at the bottom of it.
          Semantics(
            label: 'Handed off $reviewed of $total captures',
            excludeSemantics: true,
            child: Tooltip(
              message: 'Handed off $reviewed of $total',
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(end: progress),
                duration: const Duration(milliseconds: 550),
                curve: Curves.easeOutCubic,
                builder: (BuildContext context, double value, Widget? child) {
                  return LinearProgressIndicator(
                    value: value,
                    minHeight: 2,
                    color: allHandedOff ? Console.green : Console.accent,
                    backgroundColor: Console.track,
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The capture type buckets, as one button that names the active one.
class QueueTypeMenu extends StatelessWidget {
  QueueTypeMenu({
    super.key,
    required this.selected,
    required this.counts,
    required this.onSelected,
  });

  final CaptureTypeFilter selected;
  final Map<CaptureTypeFilter, int> counts;
  final ValueChanged<CaptureTypeFilter> onSelected;

  static String labelFor(CaptureTypeFilter value) => switch (value) {
    CaptureTypeFilter.all => 'TYPE',
    CaptureTypeFilter.audio => 'AUDIO',
    CaptureTypeFilter.image => 'IMAGES',
    CaptureTypeFilter.text => 'NOTES',
    CaptureTypeFilter.video => 'VIDEOS',
    CaptureTypeFilter.file => 'FILES',
  };

  @override
  Widget build(BuildContext context) {
    final bool narrowed = selected != CaptureTypeFilter.all;
    final Color foreground = narrowed ? Console.accent : Console.chipLabel;

    return PopupMenuButton<CaptureTypeFilter>(
      tooltip: 'Filter by media type',
      color: Console.surfaceRaised,
      position: PopupMenuPosition.under,
      onSelected: onSelected,
      itemBuilder: (BuildContext context) => CaptureTypeFilter.values
          .map(
            (CaptureTypeFilter value) => PopupMenuItem<CaptureTypeFilter>(
              value: value,
              height: 38,
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 22,
                    child: value == selected
                        ? Icon(
                            Icons.check_rounded,
                            size: 15,
                            color: Console.accent,
                          )
                        : null,
                  ),
                  Text(
                    '${labelFor(value)} ${counts[value] ?? 0}',
                    style: ConsoleText.chip.copyWith(
                      color: value == selected
                          ? Console.accent
                          : Console.textSoft,
                    ),
                  ),
                ],
              ),
            ),
          )
          .toList(),
      child: Container(
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: 11),
        decoration: BoxDecoration(
          color: narrowed
              ? Console.accent.withValues(alpha: .12)
              : Console.surfaceRaised,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: narrowed ? Console.accent.withValues(alpha: .4) : Console.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '${labelFor(selected)} ${counts[selected] ?? 0}',
              style: ConsoleText.chip.copyWith(color: foreground),
            ),
            const SizedBox(width: 4),
            Icon(Icons.arrow_drop_down_rounded, size: 18, color: foreground),
          ],
        ),
      ),
    );
  }
}

/// Desk captures past their rank's allowance (see `isOverdue`). Tapping it
/// narrows the list to exactly those; tapping again clears.
class QueueOverduePill extends StatelessWidget {
  QueueOverduePill({
    super.key,
    required this.count,
    required this.active,
    required this.onTap,
  });

  final int count;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: active
          ? 'Showing overdue captures · tap to show all'
          : 'P0 older than a day, P1 older than a week',
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 36),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Console.red.withValues(alpha: active ? .22 : .12),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: Console.red.withValues(alpha: active ? .7 : .4),
            ),
          ),
          child: Text(
            'OVERDUE $count',
            style: ConsoleText.chip.copyWith(color: Console.red),
          ),
        ),
      ),
    );
  }
}

/// The priority buckets and the list order, as one button.
///
/// One button rather than two because the bar has no width left for a second
/// (see [QueueToolbar]), and because the two answer the same question — "what
/// matters now". The sort is the menu's last entry, a toggle under a divider;
/// the button shows a sort glyph while it is on, since an ordering nobody can
/// see is an ordering nobody can explain.
class QueuePriorityMenu extends StatelessWidget {
  QueuePriorityMenu({
    super.key,
    required this.selected,
    required this.counts,
    required this.onSelected,
    required this.sort,
    required this.onSortChanged,
    this.compact = false,
  });

  /// Icon only, with the label moved into the tooltip — for the single-line
  /// bar, which has no width for another labelled button. The accent still
  /// marks a narrowed or re-sorted list, so the state is never invisible.
  final bool compact;

  final PriorityFilter selected;
  final Map<PriorityFilter, int> counts;
  final ValueChanged<PriorityFilter> onSelected;
  final QueueSort sort;
  final ValueChanged<QueueSort> onSortChanged;

  /// Public so a test taps the same string the menu renders.
  static const String sortLabel = 'SORT BY PRIORITY';

  @override
  Widget build(BuildContext context) {
    final bool sorted = sort == QueueSort.priority;
    final bool narrowed = selected != PriorityFilter.all || sorted;
    final Color foreground = narrowed ? Console.accent : Console.chipLabel;

    Widget entry(String label, {required bool checked}) => Row(
      children: <Widget>[
        SizedBox(
          width: 22,
          child: checked
              ? Icon(Icons.check_rounded, size: 15, color: Console.accent)
              : null,
        ),
        Text(
          label,
          style: ConsoleText.chip.copyWith(
            color: checked ? Console.accent : Console.textSoft,
          ),
        ),
      ],
    );

    return PopupMenuButton<Object>(
      tooltip: compact
          ? '${selected.label} ${counts[selected] ?? 0}'
                '${sorted ? ' · sorted by priority' : ''}'
          : 'Filter and sort by priority',
      color: Console.surfaceRaised,
      position: PopupMenuPosition.under,
      onSelected: (Object value) {
        if (value is PriorityFilter) onSelected(value);
        if (value is QueueSort) onSortChanged(value);
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<Object>>[
        for (final PriorityFilter value in PriorityFilter.values)
          PopupMenuItem<Object>(
            value: value,
            height: 38,
            child: entry(
              '${value.label} ${counts[value] ?? 0}',
              checked: value == selected,
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem<Object>(
          value: sorted ? QueueSort.newest : QueueSort.priority,
          height: 38,
          child: entry(sortLabel, checked: sorted),
        ),
      ],
      child: Container(
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: 11),
        decoration: BoxDecoration(
          color: narrowed
              ? Console.accent.withValues(alpha: .12)
              : Console.surfaceRaised,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: narrowed ? Console.accent.withValues(alpha: .4) : Console.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (compact)
              Icon(
                sorted ? Icons.sort_rounded : Icons.flag_outlined,
                size: 16,
                color: foreground,
              )
            else ...<Widget>[
              if (sorted) ...<Widget>[
                Icon(Icons.sort_rounded, size: 15, color: foreground),
                const SizedBox(width: 5),
              ],
              Text(
                '${selected.label} ${counts[selected] ?? 0}',
                style: ConsoleText.chip.copyWith(color: foreground),
              ),
            ],
            const SizedBox(width: 4),
            Icon(Icons.arrow_drop_down_rounded, size: 18, color: foreground),
          ],
        ),
      ),
    );
  }
}

/// The five status buckets, as one button that names the active one.
///
/// A menu rather than the row of chips it replaces, and the trade is explicit:
/// four counts leave the bar. They are not lost — every item in the menu carries
/// its own — but the answer to "is anything failing" now costs a click where it
/// used to cost a glance. That is what buys the whole toolbar a single line, and
/// the failure case has a louder signal anyway: a failed capture renders a red
/// card with a RETRY button on it.
class QueueStatusMenu extends StatelessWidget {
  QueueStatusMenu({
    super.key,
    required this.selected,
    required this.counts,
    required this.onSelected,
  });

  final RecordingFilter selected;
  final Map<RecordingFilter, int> counts;
  final ValueChanged<RecordingFilter> onSelected;

  static String labelFor(RecordingFilter value) => value.name.toUpperCase();

  @override
  Widget build(BuildContext context) {
    final bool narrowed = selected != RecordingFilter.all;
    final Color foreground = narrowed ? Console.accent : Console.chipLabel;

    return PopupMenuButton<RecordingFilter>(
      tooltip: 'Filter by processing status',
      color: Console.surfaceRaised,
      position: PopupMenuPosition.under,
      onSelected: onSelected,
      itemBuilder: (BuildContext context) => RecordingFilter.values
          .map(
            (RecordingFilter value) => PopupMenuItem<RecordingFilter>(
              value: value,
              height: 38,
              child: Row(
                children: <Widget>[
                  // A tick rather than a highlighted row: the menu opens over a
                  // dark surface where a selected-row fill is easy to read as a
                  // hover state.
                  SizedBox(
                    width: 22,
                    child: value == selected
                        ? Icon(
                            Icons.check_rounded,
                            size: 15,
                            color: Console.accent,
                          )
                        : null,
                  ),
                  Text(
                    '${labelFor(value)} ${counts[value] ?? 0}',
                    style: ConsoleText.chip.copyWith(
                      color: value == selected
                          ? Console.accent
                          : Console.textSoft,
                    ),
                  ),
                ],
              ),
            ),
          )
          .toList(),
      child: Container(
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: 11),
        decoration: BoxDecoration(
          color: narrowed
              ? Console.accent.withValues(alpha: .12)
              : Console.surfaceRaised,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: narrowed ? Console.accent.withValues(alpha: .4) : Console.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '${labelFor(selected)} ${counts[selected] ?? 0}',
              style: ConsoleText.chip.copyWith(color: foreground),
            ),
            const SizedBox(width: 4),
            Icon(Icons.arrow_drop_down_rounded, size: 18, color: foreground),
          ],
        ),
      ),
    );
  }
}

class QueueSearchField extends StatelessWidget {
  QueueSearchField({
    super.key,
    required this.controller,
    required this.value,
    required this.onChanged,
    this.focusNode,
  });

  final TextEditingController controller;
  final String value;
  final ValueChanged<String> onChanged;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      focusNode: focusNode,
      onChanged: onChanged,
      style: TextStyle(color: Console.text, fontSize: 13),
      decoration: queueFieldDecoration.copyWith(
        hintText: 'Search captures',
        prefixIcon: Icon(Icons.search, color: Console.dimText, size: 18),
        suffixIcon: value.isEmpty
            ? null
            : IconButton(
                tooltip: 'Clear search',
                // Constrained so the clear button cannot make the search box
                // taller than the controls beside it on the single-line strip:
                // an IconButton's default 48 px minimum would do exactly that,
                // and the row would jump the moment the user types.
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                padding: EdgeInsets.zero,
                icon: Icon(Icons.close, color: Console.dimText, size: 18),
                onPressed: () {
                  controller.clear();
                  onChanged('');
                },
              ),
      ),
    );
  }
}

class QueueProjectFilter extends StatelessWidget {
  QueueProjectFilter({
    super.key,
    required this.projects,
    required this.selectedId,
    required this.onChanged,
    this.compact = false,
  });

  final List<Project> projects;
  final String? selectedId;
  final ValueChanged<String?> onChanged;

  /// Drops the floating label and adopts the search box's filled outline, so
  /// the two read as one control beside each other on the toolbar. The stacked
  /// layout on a phone keeps the label — there it has a row to itself and
  /// nothing else names the field.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return DropdownButtonFormField<String?>(
      // FormField owns its selected value internally. Recreate that state when
      // the controlled selection or project vocabulary changes; otherwise a
      // deleted project can remain as a dangling Dropdown value for one frame.
      key: ValueKey<String>(
        'project-filter:${selectedId ?? 'all'}:'
        '${projects.map((Project project) => project.id).join(',')}',
      ),
      initialValue: selectedId,
      dropdownColor: Console.surfaceRaised,
      isDense: compact,
      // A project name is free text and the selector has a fixed width on the
      // toolbar, so the label has to be allowed to ellipsize. Without this the
      // dropdown's own row overflows — and it overflows while laying out the
      // *menu* items offstage, so the visible control looks correct and only the
      // debug stripes say otherwise.
      isExpanded: true,
      // Matched to the search box's 18 px prefix icon: the default 24 would
      // make the dropdown the taller of the two and break the line.
      iconSize: compact ? 18 : 24,
      style: compact ? TextStyle(color: Console.text, fontSize: 13) : null,
      decoration: compact
          ? queueFieldDecoration.copyWith(
              hintText: 'All projects',
              prefixIcon: Icon(
                Icons.account_tree_outlined,
                color: Console.dim,
                size: 18,
              ),
            )
          : const InputDecoration(
              prefixIcon: Icon(Icons.account_tree_outlined, size: 18),
              labelText: 'Project',
            ),
      items: <DropdownMenuItem<String?>>[
        const DropdownMenuItem<String?>(
          value: null,
          child: Text('All projects'),
        ),
        for (final Project project in projects)
          DropdownMenuItem<String?>(
            value: project.id,
            child: Text(project.name),
          ),
      ],
      onChanged: onChanged,
    );
  }
}

/// The five status buckets as chips — the phone's filter panel, where the
/// toolbar's [QueueStatusMenu] would put a menu inside a disclosure the user
/// already opened to see filters.
class QueueStatusChips extends StatelessWidget {
  QueueStatusChips({
    super.key,
    required this.selected,
    required this.counts,
    required this.onSelected,
  });

  final RecordingFilter selected;
  final Map<RecordingFilter, int> counts;
  final ValueChanged<RecordingFilter> onSelected;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: RecordingFilter.values.map((RecordingFilter item) {
          return Padding(
            padding: const EdgeInsets.only(right: 7),
            child: ConsoleChip(
              label: QueueStatusMenu.labelFor(item),
              count: counts[item] ?? 0,
              selected: item == selected,
              onSelected: () => onSelected(item),
            ),
          );
        }).toList(),
      ),
    );
  }
}

/// The capture type buckets as chips — the phone's filter panel.
class QueueTypeChips extends StatelessWidget {
  QueueTypeChips({
    super.key,
    required this.selected,
    required this.counts,
    required this.onSelected,
  });

  final CaptureTypeFilter selected;
  final Map<CaptureTypeFilter, int> counts;
  final ValueChanged<CaptureTypeFilter> onSelected;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: CaptureTypeFilter.values.map((CaptureTypeFilter item) {
          return Padding(
            padding: const EdgeInsets.only(right: 7),
            child: ConsoleChip(
              label: QueueTypeMenu.labelFor(item),
              count: counts[item] ?? 0,
              selected: item == selected,
              onSelected: () => onSelected(item),
            ),
          );
        }).toList(),
      ),
    );
  }
}
