import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../domain/call_session.dart';
import 'call_audio_bar.dart';
import 'call_chat_pane.dart';
import 'call_insights_pane.dart';
import 'call_transcript_pane.dart';
import 'calls_controller.dart';

/// Unified workspace for one call session.
///
/// Renders `saved` sessions today and keeps a mode banner slot for future
/// `live` (real-time copilot) and `transcribing` (watch-folder) sessions.
class CallSessionWorkspace extends StatefulWidget {
  CallSessionWorkspace({
    super.key,
    required this.controller,
    required this.detail,
    this.initialTab = 0,
  });

  final CallsController controller;
  final CallSessionDetail detail;
  final int initialTab;

  @override
  State<CallSessionWorkspace> createState() => _CallSessionWorkspaceState();
}

class _CallSessionWorkspaceState extends State<CallSessionWorkspace> {
  late int _tabIndex = widget.initialTab;

  @override
  Widget build(BuildContext context) {
    final CallSessionSummary s = widget.detail.summary;
    final String modeLabel = switch (s.mode) {
      CallSessionMode.saved => s.sourceKind.label,
      CallSessionMode.live => 'LIVE',
      CallSessionMode.transcribing => 'TRANSCRIBING',
    };
    final Color modeColor = switch (s.mode) {
      CallSessionMode.live => Console.redSoft,
      CallSessionMode.transcribing => Console.amber,
      CallSessionMode.saved =>
        s.sourceKind == CallSessionSourceKind.liveSession
            ? Console.violet
            : (s.sourceKind == CallSessionSourceKind.pendingFolder
                  ? Console.amber
                  : Console.accent),
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // Header
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      s.displayTitle,
                      style: ConsoleText.cardTitle.copyWith(fontSize: 20),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: modeColor),
                          ),
                          child: Text(
                            modeLabel,
                            style: ConsoleText.micro.copyWith(
                              color: modeColor,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (s.startedAtRaw != null)
                          Text(
                            s.startedAtRaw!.replaceFirst('T', ' · '),
                            style: ConsoleText.micro,
                          ),
                        if (s.durationSeconds != null && s.durationSeconds! > 0)
                          Text(
                            formatCallTimestamp(s.durationSeconds!),
                            style: ConsoleText.micro,
                          ),
                        if ((s.language ?? '').isNotEmpty)
                          Text(
                            s.language!.toUpperCase(),
                            style: ConsoleText.micro,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              CopyButton(
                text: s.folderPath,
                tooltip: 'Copy session folder path',
                semanticLabel: 'Copy session folder path',
              ),
            ],
          ),
          // Reserved banner slot for future live / watch-folder modes.
          if (widget.detail.progressLabel != null &&
              widget.detail.progressLabel!.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Console.surfaceRaised,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Console.amber),
              ),
              child: Text(
                widget.detail.progressLabel!,
                style: ConsoleText.micro.copyWith(color: Console.amber),
              ),
            ),
          ],
          const SizedBox(height: 12),
          CallAudioBar(controller: widget.controller, detail: widget.detail),
          const SizedBox(height: 12),
          // Workspace sub-tabs
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              ConsoleChip(
                label: 'TRANSCRIPT',
                selected: _tabIndex == 0,
                count: widget.detail.segments.isNotEmpty
                    ? widget.detail.segments.length
                    : null,
                onSelected: () => setState(() => _tabIndex = 0),
              ),
              ConsoleChip(
                label: 'INSIGHTS',
                selected: _tabIndex == 1,
                onSelected: () => setState(() => _tabIndex = 1),
              ),
              ConsoleChip(
                label: 'CHAT',
                selected: _tabIndex == 2,
                count: widget.controller.messages.isNotEmpty
                    ? widget.controller.messages.length
                    : null,
                onSelected: () => setState(() => _tabIndex = 2),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Expanded(
            child: IndexedStack(
              index: _tabIndex,
              children: <Widget>[
                CallTranscriptPane(
                  controller: widget.controller,
                  detail: widget.detail,
                ),
                CallInsightsPane(
                  controller: widget.controller,
                  detail: widget.detail,
                ),
                CallChatPane(controller: widget.controller),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
