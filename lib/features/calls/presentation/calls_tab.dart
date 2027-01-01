import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../domain/call_session.dart';
import 'call_session_workspace.dart';
import 'calls_controller.dart';

/// Main Calls tab: library of saved `augustyniak-calls` sessions paired with
/// the unified [CallSessionWorkspace].
class CallsTab extends StatefulWidget {
  CallsTab({
    super.key,
    required this.controller,
    this.onOpenConfig,
  });

  final CallsController controller;
  final VoidCallback? onOpenConfig;

  @override
  State<CallsTab> createState() => _CallsTabState();
}

class _CallsTabState extends State<CallsTab> {
  final TextEditingController _searchController = TextEditingController();
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 220), () {
      if (mounted) unawaited(widget.controller.setSearchQuery(value));
    });
  }

  void _openCompactDetail(CallSessionSummary summary) {
    unawaited(
      widget.controller.selectSession(
        summary.name,
        initialSeekSeconds: summary.matchedTimestampSeconds,
      ),
    );
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (BuildContext routeContext) => AnimatedBuilder(
            animation: widget.controller,
            builder: (BuildContext _, Widget? _) {
              final CallSessionDetail? detail = widget.controller.activeDetail;
              return Scaffold(
                appBar: AppBar(
                  backgroundColor: Console.surfaceDeep,
                  title: Text(
                    summary.displayTitle,
                    overflow: TextOverflow.ellipsis,
                    style: ConsoleText.cardTitle,
                  ),
                ),
                body: widget.controller.isLoadingDetail
                    ? Center(
                        child: CircularProgressIndicator(color: Console.accent),
                      )
                    : (detail == null
                          ? EmptyPanel(
                              icon: Icons.error_outline_rounded,
                              title: 'Session unavailable',
                              blurb: 'Could not load "${summary.name}".',
                            )
                          : CallSessionWorkspace(
                              controller: widget.controller,
                              detail: detail,
                            )),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildLibraryPanel({required bool masterDetail}) {
    final CallsController controller = widget.controller;
    final List<CallSessionSummary> sessions = controller.sessions;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: ConsoleHeader(
            title: 'Calls',
            trailing: '${sessions.length}',
            action: ConsoleIconButton(
              key: const ValueKey<String>('calls-refresh-btn'),
              icon: Icons.refresh_rounded,
              semanticLabel: 'Refresh calls library',
              onTap: () {
                if (!controller.isLoading) unawaited(controller.refresh());
              },
              size: 32,
              iconSize: 18,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(
            key: const ValueKey<String>('calls-search-input'),
            controller: _searchController,
            style: ConsoleText.body,
            onChanged: _onSearchChanged,
            onSubmitted: (String value) {
              _debounce?.cancel();
              unawaited(controller.setSearchQuery(value));
            },
            decoration: InputDecoration(
              hintText: 'Search transcripts & titles…',
              prefixIcon: Icon(
                Icons.search_rounded,
                size: 18,
                color: Console.muted,
              ),
              suffixIcon: _searchController.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close_rounded, size: 16),
                      onPressed: () {
                        _searchController.clear();
                        _debounce?.cancel();
                        unawaited(controller.setSearchQuery(''));
                      },
                    ),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: Console.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: Console.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: Console.accent),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: <Widget>[
              ConsoleChip(
                label: 'ALL',
                selected: controller.sourceFilter == null,
                onSelected: () => unawaited(controller.setSourceFilter(null)),
              ),
              const SizedBox(width: 6),
              ConsoleChip(
                label: 'CALLS',
                selected:
                    controller.sourceFilter ==
                    CallSessionSourceKind.recordedCall,
                onSelected: () => unawaited(
                  controller.setSourceFilter(CallSessionSourceKind.recordedCall),
                ),
              ),
              const SizedBox(width: 6),
              ConsoleChip(
                label: 'LIVE',
                selected:
                    controller.sourceFilter ==
                    CallSessionSourceKind.liveSession,
                onSelected: () => unawaited(
                  controller.setSourceFilter(CallSessionSourceKind.liveSession),
                ),
              ),
              const SizedBox(width: 6),
              ConsoleChip(
                label: 'PENDING',
                selected:
                    controller.sourceFilter ==
                    CallSessionSourceKind.pendingFolder,
                onSelected: () => unawaited(
                  controller.setSourceFilter(
                    CallSessionSourceKind.pendingFolder,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (controller.indexWarning != null &&
            !controller.indexAvailable) ...<Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: ErrorBanner(message: controller.indexWarning!),
          ),
        ],
        if (controller.error != null) ...<Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: ErrorBanner(message: controller.error!),
          ),
        ],
        const SizedBox(height: 8),
        Expanded(
          child: controller.isLoading && sessions.isEmpty
              ? Center(
                  child: CircularProgressIndicator(color: Console.accent),
                )
              : (sessions.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: EmptyPanel(
                          icon: Icons.call_outlined,
                          title: controller.searchQuery.isNotEmpty
                              ? 'No matching calls'
                              : 'No saved calls found',
                          blurb: controller.searchQuery.isNotEmpty
                              ? 'Try another search query or clear the filter.'
                              : 'Check your augustyniak-calls paths in Config.',
                          action: widget.onOpenConfig == null
                              ? null
                              : OutlinedButton.icon(
                                  onPressed: widget.onOpenConfig,
                                  icon: const Icon(
                                    Icons.tune_rounded,
                                    size: 16,
                                  ),
                                  label: const Text('OPEN CONFIG'),
                                ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
                        itemCount: sessions.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 6),
                        itemBuilder: (BuildContext context, int index) {
                          final CallSessionSummary item = sessions[index];
                          final bool selected =
                              masterDetail &&
                              item.name == controller.selectedSessionName;
                          return _SessionRow(
                            summary: item,
                            selected: selected,
                            onTap: () {
                              if (masterDetail) {
                                unawaited(
                                  controller.selectSession(
                                    item.name,
                                    initialSeekSeconds:
                                        item.matchedTimestampSeconds,
                                  ),
                                );
                              } else {
                                _openCompactDetail(item);
                              }
                            },
                          );
                        },
                      )),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool masterDetail = constraints.maxWidth >= 960;
        if (!masterDetail) {
          return _buildLibraryPanel(masterDetail: false);
        }

        final double listWidth = (constraints.maxWidth * 0.34).clamp(
          320.0,
          460.0,
        );
        final CallSessionDetail? detail = widget.controller.activeDetail;

        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(
              width: listWidth,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(right: BorderSide(color: Console.border)),
                ),
                child: _buildLibraryPanel(masterDetail: true),
              ),
            ),
            Expanded(
              child: widget.controller.isLoadingDetail
                  ? Center(
                      child: CircularProgressIndicator(color: Console.accent),
                    )
                  : (detail == null
                        ? Center(
                            child: EmptyPanel(
                              icon: Icons.headphones_outlined,
                              title: 'Select a call',
                              blurb:
                                  'Pick a session from the list to play audio, '
                                  'browse timestamped transcript, read insights, '
                                  'or chat.',
                            ),
                          )
                        : CallSessionWorkspace(
                            controller: widget.controller,
                            detail: detail,
                          )),
            ),
          ],
        );
      },
    );
  }
}

class _SessionRow extends StatelessWidget {
  _SessionRow({
    required this.summary,
    required this.selected,
    required this.onTap,
  });

  final CallSessionSummary summary;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color kindColor = switch (summary.sourceKind) {
      CallSessionSourceKind.liveSession => Console.violet,
      CallSessionSourceKind.pendingFolder => Console.amber,
      CallSessionSourceKind.otherMedia => Console.green,
      CallSessionSourceKind.recordedCall => Console.accent,
    };

    return InkWell(
      key: ValueKey<String>('call-row-${summary.name}'),
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? Console.accent.withValues(alpha: 0.12)
              : Console.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? Console.accent : Console.border,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    summary.displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ConsoleText.cardTitle.copyWith(fontSize: 14.5),
                  ),
                ),
                const SizedBox(width: 6),
                if (summary.hasAudio)
                  Icon(
                    Icons.graphic_eq_rounded,
                    size: 14,
                    color: Console.mutedSoft,
                  ),
              ],
            ),
            const SizedBox(height: 5),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: kindColor),
                  ),
                  child: Text(
                    summary.sourceKind.label,
                    style: ConsoleText.micro.copyWith(
                      fontSize: 10,
                      color: kindColor,
                    ),
                  ),
                ),
                if (summary.startedAtRaw != null)
                  Text(
                    summary.startedAtRaw!.length >= 10
                        ? summary.startedAtRaw!.substring(0, 10)
                        : summary.startedAtRaw!,
                    style: ConsoleText.micro,
                  ),
                if (summary.durationSeconds != null &&
                    summary.durationSeconds! > 0)
                  Text(
                    formatCallTimestamp(summary.durationSeconds!),
                    style: ConsoleText.micro,
                  ),
              ],
            ),
            if ((summary.snippet ?? '').trim().isNotEmpty) ...<Widget>[
              const SizedBox(height: 5),
              Text(
                summary.matchedTimestampSeconds != null
                    ? '[${formatCallTimestamp(summary.matchedTimestampSeconds!)}] '
                          '${summary.snippet!.trim()}'
                    : summary.snippet!.trim(),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ConsoleText.cardMeta.copyWith(fontSize: 12),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
