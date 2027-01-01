import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../domain/call_session.dart';
import 'calls_controller.dart';

/// Timestamped transcript viewer with in-transcript filter, clickable seek
/// timestamps, active-utterance highlight, follow-playback scrolling, and a
/// reserved partial line for future live sessions.
class CallTranscriptPane extends StatefulWidget {
  CallTranscriptPane({
    super.key,
    required this.controller,
    required this.detail,
  });

  final CallsController controller;
  final CallSessionDetail detail;

  @override
  State<CallTranscriptPane> createState() => _CallTranscriptPaneState();
}

class _CallTranscriptPaneState extends State<CallTranscriptPane> {
  final TextEditingController _filterController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _activeKey = GlobalKey();
  int _lastScrolledActiveIndex = -1;

  @override
  void dispose() {
    _filterController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant CallTranscriptPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.detail.summary.name != widget.detail.summary.name) {
      _filterController.clear();
      _lastScrolledActiveIndex = -1;
    }
    _maybeFollowActive();
  }

  void _maybeFollowActive() {
    if (!widget.controller.followPlayback) return;
    final int active = widget.controller.activeSegmentIndex;
    if (active < 0 || active == _lastScrolledActiveIndex) return;
    _lastScrolledActiveIndex = active;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final BuildContext? ctx = _activeKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.25,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Color _speakerColor(String speaker) {
    final String lower = speaker.toLowerCase();
    if (lower == 'me') return Console.accent;
    if (lower == 'them') return Console.amber;
    const List<int> slots = <int>[0, 1, 2];
    final int pick = slots[speaker.hashCode.abs() % slots.length];
    return switch (pick) {
      0 => Console.accent,
      1 => Console.violet,
      _ => Console.green,
    };
  }

  @override
  Widget build(BuildContext context) {
    final CallSessionDetail detail = widget.detail;
    final List<CallSegment> allSegments = detail.segments;
    final String plain = (detail.plainTranscript ?? '').trim();
    final String query = _filterController.text.trim().toLowerCase();

    if (allSegments.isEmpty && plain.isEmpty && detail.partialTranscript == null) {
      return EmptyPanel(
        icon: Icons.notes_rounded,
        title: 'No transcript yet',
        blurb:
            'This session has no indexed or local transcript.json text yet.',
      );
    }

    if (allSegments.isEmpty) {
      return SelectionArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Text(
            plain,
            style: ConsoleText.body.copyWith(height: 1.55),
          ),
        ),
      );
    }

    final List<int> visibleIndices = <int>[];
    for (int i = 0; i < allSegments.length; i++) {
      if (query.isEmpty) {
        visibleIndices.add(i);
      } else {
        final CallSegment seg = allSegments[i];
        final String hay = '${seg.speaker ?? ''} ${seg.text}'.toLowerCase();
        if (hay.contains(query)) visibleIndices.add(i);
      }
    }

    final int activeIndex = widget.controller.activeSegmentIndex;
    final bool hasAudio = detail.audioTracks.isNotEmpty;
    final String? partial = detail.partialTranscript?.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 10, 0, 8),
          child: Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  key: const ValueKey<String>('call-transcript-filter'),
                  controller: _filterController,
                  style: ConsoleText.body,
                  decoration: InputDecoration(
                    hintText: 'Filter transcript…',
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      size: 18,
                      color: Console.muted,
                    ),
                    suffixIcon: query.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close_rounded, size: 16),
                            onPressed: () =>
                                setState(() => _filterController.clear()),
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
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '${visibleIndices.length}/${allSegments.length}',
                style: ConsoleText.micro,
              ),
            ],
          ),
        ),
        Expanded(
          child: visibleIndices.isEmpty
              ? Center(
                  child: Text(
                    'No utterances match "$query".',
                    style: ConsoleText.cardMeta,
                  ),
                )
              : SelectionArea(
                  child: ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.only(bottom: 24),
                    itemCount:
                        visibleIndices.length +
                        ((partial != null && partial.isNotEmpty) ? 1 : 0),
                    itemBuilder: (BuildContext context, int listIdx) {
                      if (listIdx >= visibleIndices.length) {
                        return Container(
                          margin: const EdgeInsets.only(top: 6),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Console.surfaceRaised,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: Console.accent.withValues(alpha: 0.4),
                            ),
                          ),
                          child: Text(
                            '… $partial',
                            style: ConsoleText.body.copyWith(
                              color: Console.mutedSoft,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        );
                      }

                      final int segIdx = visibleIndices[listIdx];
                      final CallSegment seg = allSegments[segIdx];
                      final bool isActive = segIdx == activeIndex;
                      final String speaker = (seg.speaker ?? '').trim();
                      final String ts = formatCallTimestamp(seg.startSeconds);

                      return Container(
                        key: isActive ? _activeKey : null,
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: isActive
                              ? Console.accent.withValues(alpha: 0.12)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isActive
                                ? Console.accent.withValues(alpha: 0.5)
                                : Colors.transparent,
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            InkWell(
                              key: ValueKey<String>('call-ts-${seg.id}'),
                              borderRadius: BorderRadius.circular(6),
                              onTap: hasAudio
                                  ? () => unawaited(
                                      widget.controller.playFromSeconds(
                                        seg.startSeconds,
                                      ),
                                    )
                                  : null,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: isActive
                                      ? Console.accent.withValues(alpha: 0.2)
                                      : Console.surfaceRaised,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: isActive
                                        ? Console.accent
                                        : Console.border,
                                  ),
                                ),
                                child: Text(
                                  ts,
                                  style: ConsoleText.micro.copyWith(
                                    color: isActive
                                        ? Console.accent
                                        : (hasAudio
                                              ? Console.textSoft
                                              : Console.dimText),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  if (speaker.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 3),
                                      child: Text(
                                        speaker,
                                        style: ConsoleText.micro.copyWith(
                                          color: _speakerColor(speaker),
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  Text(
                                    seg.text,
                                    style: ConsoleText.body.copyWith(
                                      height: 1.48,
                                      color: Console.text,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}
