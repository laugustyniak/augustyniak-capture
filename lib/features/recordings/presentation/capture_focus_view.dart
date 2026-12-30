import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../../app/markdown_view.dart';
import '../../../app/ui_kit.dart';
import '../../projects/domain/project.dart';
import '../../settings/domain/app_settings.dart';
import '../domain/capture_category.dart';
import '../domain/capture_priority.dart';
import '../domain/capture_stage.dart';
import '../domain/capture_type.dart';
import '../domain/agent_artifact.dart';
import '../domain/note_vault.dart';
import '../domain/recording.dart';
import '../domain/route_record.dart';
import '../domain/recording_revision.dart';
import 'audio_waveform_visualizer.dart';
import 'agent_artifact_viewer_modal.dart';
import 'capture_text_tabs.dart';
import 'capture_result_header.dart';
import 'capture_thread.dart';
import 'card_parts.dart';
import 'processing_hero.dart';
import 'handoff_sheet.dart';
import 'inline_edit.dart';
import 'inline_video_player.dart';
import 'note_inspector.dart';
import 'recording_card.dart';
import 'recording_editor.dart';
import 'recordings_controller.dart';
import 'schedule_dialog.dart';
import 'tag_editor.dart';

/// Opens the capture in a dedicated reading view.
///
/// This is the queue's detail surface, reached by tapping the capture itself
/// on every form factor — the desktop card's body and the compact row both
/// lead here. On a phone it is the *only* place the item's summary, tags,
/// durability line and actions are drawn, which is why the accordion the row
/// used to open is gone: two ways to reveal the same content on one screen is
/// two things to keep in agreement.
///
/// It reads through [controller] rather than off a snapshot. A capture is a
/// moving object — a transcription lands, enrichment names it, playback starts
/// and stops — and a modal that froze the item at the moment it was opened
/// would show a play button that never becomes a stop button. Resolving by id
/// on every notification also answers the delete case: the item stops existing
/// and the view closes itself rather than acting on a row that is gone.
Future<void> showCaptureFocusView(
  BuildContext context, {
  required RecordingsController controller,
  required String recordingId,
  String? projectName,
  VoidCallback? onEdit,
  VoidCallback? onConfigureModels,
  double? costUsd,
  bool showStages = false,
}) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (BuildContext dialogContext) => _CaptureFocusDialog(
      controller: controller,
      recordingId: recordingId,
      projectName: projectName,
      onEdit: onEdit,
      onConfigureModels: onConfigureModels,
      costUsd: costUsd,
      showStages: showStages,
    ),
  );
}

class _CaptureFocusDialog extends StatelessWidget {
  _CaptureFocusDialog({
    required this.controller,
    required this.recordingId,
    required this.projectName,
    required this.onEdit,
    this.onConfigureModels,
    required this.costUsd,
    required this.showStages,
  });

  final RecordingsController controller;
  final String recordingId;
  final String? projectName;
  final VoidCallback? onEdit;
  final VoidCallback? onConfigureModels;
  final double? costUsd;

  /// Set after a quick record: draws the stage line, and closes the view when
  /// the next take starts so it does not cover the recording screen.
  final bool showStages;

  Recording? _resolve() {
    for (final Recording item in controller.recordings) {
      if (item.id == recordingId) return item;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final Size screen = MediaQuery.of(context).size;
    final bool compact = screen.width < Console.compactBreakpoint;
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, Widget? _) {
        final Recording? recording = _resolve();
        // Deleted while it was open. Closing is the honest answer: every
        // control below acts on an id the controller would now no-op on, and a
        // view of a capture that no longer exists is a view of nothing.
        // The take being stopped is still the active one when this opens, so
        // only a different id means a new take.
        final String? active = controller.activeCaptureId;
        final bool superseded =
            showStages && active != null && active != recordingId;
        if (recording == null || superseded) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!context.mounted) return;
            // Never pop a sheet stacked above: it may hold unsaved text.
            if (superseded && ModalRoute.of(context)?.isCurrent != true) return;
            if (Navigator.of(context).canPop()) Navigator.of(context).pop();
          });
          return const SizedBox.shrink();
        }
        return Dialog(
          backgroundColor: Console.surface,
          insetPadding: compact
              ? const EdgeInsets.symmetric(horizontal: 10, vertical: 20)
              : const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: Console.borderStrong),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 720,
              maxHeight: screen.height * (compact ? 0.92 : 0.85),
            ),
            child: _FocusBody(
              controller: controller,
              recording: recording,
              projectName: projectName,
              onEdit: onEdit,
              onConfigureModels: onConfigureModels,
              costUsd: costUsd,
              compact: compact,
              showStages: showStages,
            ),
          ),
        );
      },
    );
  }
}

class _FocusBody extends StatelessWidget {
  _FocusBody({
    required this.controller,
    required this.recording,
    required this.projectName,
    required this.onEdit,
    this.onConfigureModels,
    required this.costUsd,
    required this.compact,
    required this.showStages,
  });

  final RecordingsController controller;
  final Recording recording;
  final String? projectName;
  final VoidCallback? onEdit;
  final VoidCallback? onConfigureModels;
  final double? costUsd;
  final bool compact;
  final bool showStages;

  @override
  Widget build(BuildContext context) {
    final bool failed = recording.status == RecordingStatus.failed;
    final String filename = File(recording.filePath).uri.pathSegments.last;
    final String transcript = (recording.transcript ?? '').trim();
    final String summary = (recording.summary ?? '').trim();
    final AgentArtifact? connections = controller.connectionArtifactFor(recording);
    final int wordCount = transcript.isEmpty
        ? 0
        : transcript
              .split(RegExp(r'\s+'))
              .where((String s) => s.isNotEmpty)
              .length;
    final EdgeInsets pad = compact
        ? const EdgeInsets.fromLTRB(14, 14, 14, 12)
        : const EdgeInsets.all(20);

    return Padding(
      padding: pad,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _Header(
            controller: controller,
            recording: recording,
            filename: filename,
            failed: failed,
            projectName: projectName,
            compact: compact,
            processingTicker:
                controller.processingElapsedFor(recording.id) != null
                ? controller.processingTicker
                : null,
            isEnriching: controller.isEnriching(recording.id),
          ),
          if (showStages) ...<Widget>[
            const SizedBox(height: 10),
            _StageLine(stage: controller.stageOf(recording)),
          ],
          const SizedBox(height: 14),
          Divider(height: 1, color: Console.border),
          // One selection region over the whole document, so a drag can lift a
          // heading and the paragraph under it in one go. It is also why the
          // renderer below draws `Text.rich` rather than `SelectableText`: a
          // selectable inside a SelectionArea throws.
          Expanded(
            child: SelectionArea(
              child: ListView(
                padding: const EdgeInsets.only(top: 14),
                children: <Widget>[
                  // The text leads (#451); sources, summary and tags follow.
                  if (recording.error != null) ...<Widget>[
                    _ErrorBox(
                      error: recording.error!,
                      // Leaves first: the Models tab is behind this dialog.
                      onConfigureModels: onConfigureModels == null
                          ? null
                          : () {
                              Navigator.of(context).pop();
                              onConfigureModels!();
                            },
                    ),
                    const SizedBox(height: 14),
                  ],
                  _SectionLabel(
                    label: transcript.isEmpty
                        ? 'NO TEXT YET'
                        : '$wordCount words · ${transcript.length} characters',
                    trailing: transcript.isEmpty
                        ? null
                        : CopyButton(
                            text: recording.displayText.trim(),
                            tooltip: 'Copy full text',
                            semanticLabel: 'Copy full text to clipboard',
                          ),
                  ),
                  const SizedBox(height: 8),
                  CaptureTextTabs(
                    key: ValueKey<String>('text-tabs-${recording.id}'),
                    recording: recording,
                    writing: controller.isWritingInstruction(recording.id),
                    error: controller.instructionError(recording.id),
                    onRewrite: RecordingsController.canWriteInstruction(recording)
                        ? () => controller.writeInstruction(recording.id)
                        : null,
                    instructionBody: (String text) => Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Console.surfaceRaised,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Console.border),
                      ),
                      child: SimpleMarkdown(
                        text: text,
                        baseStyle: ConsoleText.body.copyWith(
                          fontSize: 14,
                          height: 1.55,
                          color: Console.text,
                        ),
                        accentColor: Console.accent,
                        mutedColor: Console.muted,
                        borderColor: Console.border,
                      ),
                    ),
                    raw: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Console.surfaceRaised,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Console.border),
                    ),
                    child: transcript.isEmpty
                        ? Text(
                            _emptyTextFor(recording),
                            style: ConsoleText.cardMeta.copyWith(
                              color: Console.muted,
                            ),
                          )
                        : SimpleMarkdown(
                            text: transcript,
                            baseStyle: ConsoleText.body.copyWith(
                              fontSize: 14,
                              height: 1.55,
                              color: Console.text,
                            ),
                            accentColor: Console.accent,
                            mutedColor: Console.muted,
                            borderColor: Console.border,
                          ),
                  ),
                  ),
                  const SizedBox(height: 14),
                  if (recording.type == CaptureType.file &&
                      recording.filePath.isNotEmpty) ...<Widget>[
                    _SectionLabel(
                      label: 'SOURCE FILE',
                      trailing: CopyButton(
                        text: recording.filePath,
                        tooltip: 'Copy file path',
                        semanticLabel: 'Copy file path to clipboard',
                        size: 26,
                        iconSize: 13,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(recording.title ?? filename),
                    const SizedBox(height: 14),
                  ],
                  if (recording.type == CaptureType.image &&
                      recording.filePath.isNotEmpty) ...<Widget>[
                    _SectionLabel(
                      label: 'SOURCE IMAGE',
                      trailing: CopyButton(
                        text: recording.filePath,
                        tooltip: 'Copy image path',
                        semanticLabel: 'Copy image path to clipboard',
                        size: 26,
                        iconSize: 13,
                      ),
                    ),
                    const SizedBox(height: 6),
                    _SourceImagePreview(file: File(recording.filePath)),
                    const SizedBox(height: 14),
                  ],
                  if (recording.type == CaptureType.video &&
                      recording.filePath.isNotEmpty) ...<Widget>[
                    _SectionLabel(
                      label: 'VIDEO PLAYBACK',
                      trailing: CopyButton(
                        text: recording.filePath,
                        tooltip: 'Copy video path',
                        semanticLabel: 'Copy video path to clipboard',
                        size: 26,
                        iconSize: 13,
                      ),
                    ),
                    const SizedBox(height: 6),
                    InlineVideoPlayer.forRecording(
                      recording: recording,
                      onOpenExternal: () => controller.openSource(recording.id),
                      compact: compact,
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (recording.hasPlayableAudio &&
                      recording.filePath.isNotEmpty) ...<Widget>[
                    _SectionLabel(
                      label: 'AUDIO PLAYBACK',
                      trailing: CopyButton(
                        text: recording.filePath,
                        tooltip: 'Copy audio path',
                        semanticLabel: 'Copy audio path to clipboard',
                        size: 26,
                        iconSize: 13,
                      ),
                    ),
                    const SizedBox(height: 6),
                    _AudioPlaybackBar(
                      controller: controller,
                      recording: recording,
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (summary.isNotEmpty) ...<Widget>[
                    _SectionLabel(
                      label: 'SUMMARY',
                      trailing: CopyButton(
                        text: summary,
                        tooltip: 'Copy summary',
                        semanticLabel: 'Copy summary to clipboard',
                        size: 26,
                        iconSize: 13,
                      ),
                    ),
                    const SizedBox(height: 6),
                    SimpleMarkdown(
                      text: summary,
                      baseStyle: ConsoleText.cardMeta.copyWith(
                        color: Console.textSoft,
                        height: 1.45,
                      ),
                      accentColor: Console.accent,
                      mutedColor: Console.muted,
                      borderColor: Console.border,
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (recording.tags.isNotEmpty) ...<Widget>[
                    Wrap(
                      spacing: 6,
                      runSpacing: 5,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        for (final String tag in recording.tags)
                          StatusPill(
                            label: '#$tag',
                            color: Console.accent,
                            outlined: true,
                          ),
                        CopyButton(
                          text: tagsClipboardText(recording.tags),
                          tooltip: 'Copy tags',
                          semanticLabel: 'Copy tags to clipboard',
                          size: 24,
                          iconSize: 12,
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (controller.mirrorsToVault && transcript.isNotEmpty) ...<Widget>[
                    _SectionLabel(label: 'CONNECTIONS & NEXT STEP'),
                    const SizedBox(height: 6),
                    if (controller.isAnalyzingConnections(recording.id))
                      const Text('Analyzing related notes…')
                    else if (controller.connectionAnalysisError(recording.id) != null)
                      Text('Analysis failed: ${controller.connectionAnalysisError(recording.id)}')
                    else if (connections != null)
                      Text(connections.snippet ?? 'Analysis saved in your vault.')
                    else
                      const Text('No analysis yet.'),
                    Wrap(children: <Widget>[
                      if (connections != null)
                        TextButton(
                          onPressed: () => showAgentArtifactViewer(
                            context,
                            controller: controller,
                            recording: recording,
                            artifact: connections,
                          ),
                          child: const Text('READ ANALYSIS'),
                        ),
                      TextButton(
                        onPressed: controller.isAnalyzingConnections(recording.id)
                            ? null
                            : () => controller.retryConnectionAnalysis(recording.id),
                        child: const Text('REFRESH CONNECTIONS'),
                      ),
                    ]),
                    const SizedBox(height: 14),
                  ],
                  if (recording.routes.isNotEmpty) ...<Widget>[
                    Row(
                      children: <Widget>[
                        Icon(
                          Icons.subdirectory_arrow_right_rounded,
                          size: 14,
                          color: Console.green,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            recording.routes.last.target,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: ConsoleText.micro.copyWith(
                              color: Console.green,
                            ),
                          ),
                        ),
                      ],
                    ),
                    _RouteOutcomeBlock(route: recording.routes.last),
                    const SizedBox(height: 10),
                  ],
                  VerificationLine(recording: recording, costUsd: costUsd),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Divider(height: 1, color: Console.border),
          const SizedBox(height: 12),
          _Actions(
            controller: controller,
            recording: recording,
            projectName: projectName,
            onEdit: onEdit,
          ),
        ],
      ),
    );
  }
}

/// Says why there is nothing to read, which is never the same reason twice: a
/// queued capture is going to have text, a failed one is not until it is
/// retried, and a raw one has not been offered to a processor at all.
String _emptyTextFor(Recording recording) => switch (recording.status) {
  RecordingStatus.saved => 'Saved and verified. Not handed to a processor yet.',
  RecordingStatus.pendingTranscription => 'Queued for processing.',
  RecordingStatus.transcribing => recording.type == CaptureType.image
      ? 'Extracting text from image…'
      : 'Transcribing speech to text…',
  RecordingStatus.failed =>
    'Processing failed. The source file is intact — retry below.',
  RecordingStatus.completed => 'This capture produced no text.',
};

class _StageLine extends StatelessWidget {
  _StageLine({required this.stage});

  final CaptureStage stage;

  @override
  Widget build(BuildContext context) {
    final Color color = switch (stage) {
      CaptureStage.copied => Console.green,
      CaptureStage.failed => Console.red,
      _ => Console.accent,
    };
    return Semantics(
      liveRegion: true,
      child: Text(
        stage.label,
        style: ConsoleText.body.copyWith(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// Why processing failed, with the one fix the app can offer in place when
/// the cause is a missing model.
class _ErrorBox extends StatelessWidget {
  _ErrorBox({required this.error, this.onConfigureModels});

  final String error;
  final VoidCallback? onConfigureModels;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Console.red.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Console.red.withValues(alpha: .35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            error,
            style: ConsoleText.micro.copyWith(color: Console.redSoft),
          ),
          if (onConfigureModels != null &&
              error.toLowerCase().contains('not configured')) ...<Widget>[
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: onConfigureModels,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const Icon(Icons.tune, size: 15),
              label: const Text(
                'SET UP A MODEL',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  _Header({
    required this.controller,
    required this.recording,
    required this.filename,
    required this.failed,
    required this.projectName,
    required this.compact,
    this.processingTicker,
    this.isEnriching = false,
  });

  final RecordingsController controller;
  final Recording recording;
  final String filename;
  final bool failed;
  final String? projectName;
  final bool compact;
  final ValueListenable<Duration>? processingTicker;
  final bool isEnriching;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        RecordingLeadingTile(recording: recording, failed: failed),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                displayNameFor(recording),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ConsoleText.cardTitle.copyWith(fontSize: 16),
              ),
              const SizedBox(height: 3),
              Text(
                metaLineFor(recording, filename),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ConsoleText.cardMeta,
              ),
              // Wrapped under the title on a phone rather than beside it: the
              // pills and the close button cannot share 393 px with a name.
              if (projectName != null ||
                  recording.category != null ||
                  isEnriching ||
                  recording.status != RecordingStatus.completed ||
                  controller.mirrorsToVault) ...<Widget>[
                const SizedBox(height: 7),
                Wrap(
                  spacing: 6,
                  runSpacing: 5,
                  children: <Widget>[
                    if (projectName != null)
                      StatusPill(
                        label: projectName!,
                        color: Console.mutedSoft,
                        outlined: true,
                        tooltip: projectName,
                      ),
                    if (recording.category != null)
                      StatusPill(
                        label: recording.category!.label,
                        color: categoryColorFor(recording.category),
                        outlined: true,
                      ),
                    if (isEnriching)
                      StatusPill(
                        label: 'ANALYZING',
                        color: Console.accent,
                        pulse: true,
                      )
                    else if (recording.status == RecordingStatus.transcribing)
                      (processingTicker == null
                          ? StatusPill(
                              label: 'TRANSCRIBING',
                              color: Console.accent,
                              pulse: true,
                            )
                          : ValueListenableBuilder<Duration>(
                              valueListenable: processingTicker!,
                              builder:
                                  (BuildContext _, Duration elapsed, Widget? _) =>
                                      StatusPill(
                                        label:
                                            'TRANSCRIBING · ${formatDuration(elapsed)}',
                                        color: Console.accent,
                                        pulse: true,
                                      ),
                            ))
                    else if (recording.status ==
                        RecordingStatus.pendingTranscription)
                      StatusPill(
                        label: 'QUEUED',
                        color: Console.amber,
                      )
                    else if (failed)
                      StatusPill(
                        label: 'FAILED',
                        color: Console.red,
                      ),
                    if (controller.mirrorsToVault &&
                        (recording.transcript ?? '').trim().isNotEmpty)
                      _VaultSyncBadge(
                        controller: controller,
                        recordingId: recording.id,
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 10),
        ConsoleIconButton(
          icon: Icons.close_rounded,
          onTap: () => Navigator.of(context).pop(),
          semanticLabel: 'Close focus view',
          size: 32,
          iconSize: 18,
        ),
      ],
    );
  }
}

class _VaultSyncBadge extends StatefulWidget {
  const _VaultSyncBadge({
    required this.controller,
    required this.recordingId,
  });

  final RecordingsController controller;
  final String recordingId;

  @override
  State<_VaultSyncBadge> createState() => _VaultSyncBadgeState();
}

class _VaultSyncBadgeState extends State<_VaultSyncBadge> {
  late Future<bool> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.controller.isCaptureMirrored(widget.recordingId);
  }

  @override
  void didUpdateWidget(covariant _VaultSyncBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    _future = widget.controller.isCaptureMirrored(widget.recordingId);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.controller.mirrorsToVault) return const SizedBox.shrink();

    return FutureBuilder<bool>(
      future: _future,
      builder: (BuildContext context, AsyncSnapshot<bool> snapshot) {
        final bool isMirrored = snapshot.data ?? false;
        return StatusPill(
          label: isMirrored ? 'VAULT SYNCED' : 'VAULT PENDING',
          color: isMirrored ? Console.green : Console.mutedSoft,
          outlined: true,
        );
      },
    );
  }
}

class _SectionLabel extends StatelessWidget {
  _SectionLabel({required this.label, this.trailing});

  final String label;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Text(label, style: ConsoleText.micro.copyWith(color: Console.dimText)),
        const Spacer(),
        ?trailing,
      ],
    );
  }
}

/// Every action the queue offers on a capture, in one place.
///
/// The compact row used to carry these behind its accordion; they live here
/// now, so the phone and the desktop offer one action surface rather than two
/// that have to be kept in agreement. Each fires straight at the controller —
/// this view adds no capture logic of its own, exactly as the card does not.
class _Actions extends StatelessWidget {
  _Actions({
    required this.controller,
    required this.recording,
    required this.projectName,
    required this.onEdit,
  });

  final RecordingsController controller;
  final Recording recording;
  final String? projectName;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    // Same rule as the card's: a capture with a source and no text has RETRY
    // as its only move, whether the processor lost or never ran.
    final bool canRetry =
        recording.status == RecordingStatus.failed ||
        recording.awaitsProcessing;
    final bool canCancel =
        recording.status == RecordingStatus.transcribing ||
        recording.status == RecordingStatus.pendingTranscription;
    final bool reviewed = recording.isProcessedByUser;
    final bool hasTranscript = (recording.transcript ?? '').trim().isNotEmpty;
    final bool isEnriching = controller.isEnriching(recording.id);
    final bool isPlaying = controller.playingId == recording.id;
    final bool openable = recording.type == CaptureType.video ||
        recording.type == CaptureType.file;

    return Row(
      children: <Widget>[
        Expanded(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              if (canCancel)
                ConsoleIconButton(
                  icon: Icons.close_rounded,
                  onTap: () => controller.cancelProcessing(recording.id),
                  semanticLabel: 'Cancel processing',
                ),
              if (canRetry)
                ConsoleIconButton(
                  icon: Icons.refresh_rounded,
                  onTap: () => controller.retryTranscription(recording.id),
                  semanticLabel: 'Retry processing',
                ),
              if (hasTranscript && !isEnriching)
                ConsoleIconButton(
                  icon: Icons.auto_awesome_outlined,
                  onTap: () => controller.retryEnrichment(recording.id),
                  semanticLabel: 'Run LLM enrichment',
                ),
              if (controller.mirrorsToVault && hasTranscript)
                ConsoleIconButton(
                  icon: Icons.folder_shared_outlined,
                  onTap: () async {
                    final VaultOutcome? outcome =
                        await controller.retryVaultMirror(recording.id);
                    if (context.mounted && outcome != null) {
                      final String message = switch (outcome) {
                        VaultOutcome.created => 'Mirrored note to vault',
                        VaultOutcome.updated => 'Updated note in vault',
                        VaultOutcome.unchanged => 'Vault note already up to date',
                        VaultOutcome.foreign =>
                          'Vault note left alone (edited externally)',
                      };
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(message),
                          duration: const Duration(seconds: 2),
                        ),
                      );
                    }
                  },
                  semanticLabel: 'Sync to Obsidian vault',
                ),
              if (recording.hasPlayableAudio)
                ConsoleIconButton(
                  icon: isPlaying
                      ? Icons.stop_rounded
                      : Icons.play_arrow_rounded,
                  onTap: () => controller.togglePlayback(recording.id),
                  semanticLabel: isPlaying ? 'Stop playback' : 'Play recording',
                  active: isPlaying,
                )
              else if (openable)
                ConsoleIconButton(
                  icon: recording.type == CaptureType.file
                      ? Icons.open_in_new_rounded
                      : Icons.play_arrow_rounded,
                  onTap: () => controller.openSource(recording.id),
                  semanticLabel: recording.type == CaptureType.file
                      ? RecordingCard.openFileLabel
                      : RecordingCard.openVideoLabel,
                ),
              if ((controller.canHandoff(recording) ||
                      controller.canSend(recording)) &&
                  !reviewed)
                ConsoleIconButton(
                  icon: Icons.smart_toy_outlined,
                  onTap: () => showHandoffSheet(
                    context,
                    controller: controller,
                    recording: recording,
                    projectName: projectName,
                  ),
                  semanticLabel: RecordingCard.handoffLabel,
                ),
              if (controller.canRoute(recording) && !reviewed)
                ConsoleIconButton(
                  icon: Icons.outbound_outlined,
                  onTap: () => controller.route(recording.id),
                  semanticLabel: RecordingCard.routeLabel,
                ),
              if (onEdit != null)
                ConsoleIconButton(
                  icon: Icons.edit_outlined,
                  // Leaves first: the editor takes over the row underneath this
                  // dialog, and two edit surfaces open on one capture is the state
                  // the queue's single `editingId` exists to prevent.
                  onTap: () {
                    Navigator.of(context).pop();
                    onEdit!();
                  },
                  semanticLabel: 'Edit title and text',
                ),
              ConsoleIconButton(
                icon: reviewed
                    ? Icons.check_circle_rounded
                    : Icons.check_circle_outline_rounded,
                onTap: () => controller.toggleProcessed(recording.id),
                semanticLabel: reviewed ? 'Reopen capture' : 'Mark reviewed',
                active: reviewed,
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(foregroundColor: Console.muted),
          child: const Text('CLOSE'),
        ),
      ],
    );
  }
}

class _SourceImagePreview extends StatelessWidget {
  const _SourceImagePreview({required this.file});

  final File file;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxHeight: 320),
      decoration: BoxDecoration(
        color: Console.surfaceRaised,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Console.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.file(
        file,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        errorBuilder: (
          BuildContext context,
          Object error,
          StackTrace? stackTrace,
        ) {
          return Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(
                  Icons.broken_image_outlined,
                  size: 20,
                  color: Console.muted,
                ),
                const SizedBox(width: 8),
                Text(
                  'Source image not available',
                  style: ConsoleText.cardMeta.copyWith(color: Console.muted),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _AudioPlaybackBar extends StatefulWidget {
  const _AudioPlaybackBar({
    required this.controller,
    required this.recording,
  });

  final RecordingsController controller;
  final Recording recording;

  @override
  State<_AudioPlaybackBar> createState() => _AudioPlaybackBarState();
}

class _AudioPlaybackBarState extends State<_AudioPlaybackBar> {
  static const List<double> _speeds = <double>[1.0, 1.25, 1.5, 2.0];
  late List<double> _samples;

  @override
  void initState() {
    super.initState();
    _samples = generateWaveformSamples(widget.recording.id);
  }

  @override
  void didUpdateWidget(covariant _AudioPlaybackBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recording.id != widget.recording.id) {
      _samples = generateWaveformSamples(widget.recording.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final RecordingsController controller = widget.controller;
    final Recording recording = widget.recording;
    final bool isPlaying = controller.playingId == recording.id;
    final Duration totalDuration = recording.totalDurationMs > 0
        ? Duration(milliseconds: recording.totalDurationMs)
        : (controller.playbackDuration > Duration.zero
            ? controller.playbackDuration
            : Duration.zero);
    final Duration currentPosition =
        isPlaying ? controller.playbackPosition : Duration.zero;

    final double maxSeconds = totalDuration.inMilliseconds > 0
        ? totalDuration.inMilliseconds / 1000.0
        : 1.0;
    final double currentSeconds =
        (currentPosition.inMilliseconds / 1000.0).clamp(0.0, maxSeconds);

    final double currentSpeed = controller.playbackSpeed;

    final double progress = maxSeconds > 0
        ? (currentSeconds / maxSeconds).clamp(0.0, 1.0)
        : 0.0;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Console.surfaceRaised,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Console.border),
      ),
      child: Row(
        children: <Widget>[
          ConsoleIconButton(
            icon: isPlaying ? Icons.stop_rounded : Icons.play_arrow_rounded,
            onTap: () => controller.togglePlayback(recording.id),
            semanticLabel: isPlaying ? 'Stop playback' : 'Play audio',
            active: isPlaying,
            size: 30,
            iconSize: 18,
          ),
          const SizedBox(width: 8),
          Text(
            '${formatDuration(currentPosition)} / ${formatDuration(totalDuration)}',
            style: ConsoleText.micro.copyWith(color: Console.textSoft),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Semantics(
              slider: true,
              label: 'Audio playback scrub bar',
              value:
                  '${formatDuration(currentPosition)} of ${formatDuration(totalDuration)}',
              increasedValue:
                  '${formatDuration(Duration(milliseconds: ((currentSeconds + 5.0).clamp(0.0, maxSeconds) * 1000).round()))} of ${formatDuration(totalDuration)}',
              decreasedValue:
                  '${formatDuration(Duration(milliseconds: ((currentSeconds - 5.0).clamp(0.0, maxSeconds) * 1000).round()))} of ${formatDuration(totalDuration)}',
              onIncrease: () {
                final double target = (currentSeconds + 5.0).clamp(0.0, maxSeconds);
                controller.seekPlayback(Duration(milliseconds: (target * 1000).round()));
              },
              onDecrease: () {
                final double target = (currentSeconds - 5.0).clamp(0.0, maxSeconds);
                controller.seekPlayback(Duration(milliseconds: (target * 1000).round()));
              },
              child: AudioWaveformVisualizer(
                progress: progress,
                samples: _samples,
                onSeek: (double ratio) {
                  final double targetSec = ratio * maxSeconds;
                  controller.seekPlayback(
                    Duration(milliseconds: (targetSec * 1000).round()),
                  );
                },
              ),
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              final int currentIndex = _speeds.indexOf(currentSpeed);
              final double nextSpeed =
                  _speeds[(currentIndex + 1) % _speeds.length];
              controller.setPlaybackSpeed(nextSpeed);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Console.surface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Console.border),
              ),
              child: Text(
                '${currentSpeed == 1.0 ? '1' : currentSpeed.toString()}x',
                style: ConsoleText.micro.copyWith(
                  color: currentSpeed > 1.0 ? Console.accent : Console.textSoft,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

}

/// The selected capture, drawn whole beside the master list of the wide Queue.
///
/// The same surface as the focus dialog, laid out for a column that is always
/// on screen: no close control, a labelled action bar instead of a row of
/// icons, the text held to a reading measure, and the file facts in a column
/// of their own when there is width for one. It reads through [controller]
/// for the reason the dialog does — the item keeps moving while it is shown —
/// and adds no capture logic: every control calls the controller entry point
/// the card calls.
class CaptureDetailPanel extends StatefulWidget {
  CaptureDetailPanel({
    super.key,
    required this.controller,
    required this.recording,
    required this.projectName,
    required this.showMetaColumn,
    required this.onEdit,
    required this.onToggleProcessed,
    this.onAppendRecording,
    this.onAppendNote,
    this.onAppendUpload,
    this.onRecordNew,
    this.onConfirmSuggestedRoute,
    this.isMarkingDone = false,
    this.onConfigureModels,
    this.costUsd,
    this.scrollController,
    this.compact = false,
    this.projects = const <Project>[],
    this.tagSuggestions = const <String>[],
    this.readingMaxWidth = CaptureDetailPanel.readingWidth,
    this.onReadingMaxWidthChanged,
    this.detailMetaWidth = AppSettings.defaultDetailMetaWidth,
    this.onDetailMetaWidthChanged,
  });

  final RecordingsController controller;
  final Recording recording;
  final String? projectName;

  /// What the project badge offers when clicked. Empty hides the picker.
  final List<Project> projects;

  /// Tags used on other captures, offered by the inline tag editor.
  final List<String> tagSuggestions;

  /// True at [Console.detailMetaBreakpoint] and above: the facts move out of
  /// the reading column into a fixed one beside it.
  final bool showMetaColumn;
  final VoidCallback onEdit;
  final VoidCallback? onAppendRecording;
  final VoidCallback? onAppendNote;
  final ValueChanged<CaptureType>? onAppendUpload;

  /// Starts a new recording that has nothing to do with this capture — the
  /// next thought, right after correcting this one (#452). Unlike
  /// [onAppendRecording] it adds no fragment here. Null hides the button.
  final VoidCallback? onRecordNew;

  /// Semantics label of the RECORD button, for tests and screen readers.
  static const String recordNewLabel = 'Record a new capture';

  /// Runs the queue's suggested-route handler; null hides the result header's
  /// primary action.
  final Future<void> Function()? onConfirmSuggestedRoute;

  /// Routed through the queue rather than straight to the controller, so the
  /// panel's Mark done gets the same saving/done feedback the card's does.
  final VoidCallback onToggleProcessed;
  final bool isMarkingDone;
  final VoidCallback? onConfigureModels;
  final double? costUsd;
  final ScrollController? scrollController;

  /// The phone's full-screen page: the text first, everything else folded
  /// behind a DETAILS toggle, and the main moves in a bottom bar.
  final bool compact;

  /// Maximum width of the reading column.
  final double readingMaxWidth;

  /// Called when the reading column is resized via drag.
  final ValueChanged<double>? onReadingMaxWidthChanged;

  /// Width of the metadata column in wide layout.
  final double detailMetaWidth;

  /// Called when the metadata column is resized via drag.
  final ValueChanged<double>? onDetailMetaWidthChanged;

  /// The phone's bottom bar of quick actions.
  static const Key barKey = Key('detail-phone-bar');

  /// Semantics label of the phone bar's button that opens the actions sheet.
  static const String actionsLabel = 'Open actions';

  /// The desktop inspector column beside the text (#551).
  static const Key inspectorKey = Key('detail-inspector');

  /// The phone's DETAILS toggle under the text.
  static const Key detailsToggleKey = Key('detail-details-toggle');

  /// The reading measure: about 72 characters of 15 px text.
  static const double readingWidth = 680;

  @override
  State<CaptureDetailPanel> createState() => _CaptureDetailPanelState();
}

class _CaptureDetailPanelState extends State<CaptureDetailPanel> {
  /// Phone only: whether the folded section under the text is open. Per panel
  /// state, and the page keys the panel by capture id, so every capture opens
  /// folded again.
  bool _detailsOpen = false;
  final GlobalKey _detailsAnchor = GlobalKey();

  /// Opening scrolls the fold to the top of the page: tapped from the bottom
  /// bar under a long transcript, it would otherwise open off screen.
  void _toggleDetails() {
    setState(() => _detailsOpen = !_detailsOpen);
    if (!_detailsOpen) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final BuildContext? anchor = _detailsAnchor.currentContext;
      if (anchor == null || !anchor.mounted) return;
      Scrollable.ensureVisible(
        anchor,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );
    });
  }

  double? _localReadingMaxWidth;
  double? _localMetaWidth;

  double get effectiveReadingWidth =>
      _localReadingMaxWidth ?? widget.readingMaxWidth;

  double get effectiveMetaWidth => _localMetaWidth ?? widget.detailMetaWidth;

  void _handleReadingWidthDelta(double delta) {
    final double target = AppSettings.clampDetailReadingWidth(
      effectiveReadingWidth + delta,
    );
    if (widget.onReadingMaxWidthChanged != null) {
      widget.onReadingMaxWidthChanged!(target);
    } else {
      setState(() => _localReadingMaxWidth = target);
    }
  }

  void _handleReadingWidthReset() {
    if (widget.onReadingMaxWidthChanged != null) {
      widget.onReadingMaxWidthChanged!(AppSettings.defaultDetailReadingWidth);
    } else {
      setState(() => _localReadingMaxWidth = null);
    }
  }

  void _handleMetaWidthDelta(double delta) {
    final double target = AppSettings.clampDetailMetaWidth(
      effectiveMetaWidth - delta,
    );
    if (widget.onDetailMetaWidthChanged != null) {
      widget.onDetailMetaWidthChanged!(target);
    } else {
      setState(() => _localMetaWidth = target);
    }
  }

  void _handleMetaWidthReset() {
    if (widget.onDetailMetaWidthChanged != null) {
      widget.onDetailMetaWidthChanged!(AppSettings.defaultDetailMetaWidth);
    } else {
      setState(() => _localMetaWidth = null);
    }
  }

  @override
  void didUpdateWidget(CaptureDetailPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.readingMaxWidth != widget.readingMaxWidth) {
      _localReadingMaxWidth = null;
    }
    if (oldWidget.detailMetaWidth != widget.detailMetaWidth) {
      _localMetaWidth = null;
    }
  }

  /// Below this panel width the inspector would squeeze the text under a
  /// readable measure, so the actions go back to a row above it.
  static const double _inspectorMinPanelWidth = 720;

  /// What the text keeps beside the inspector however wide the stored
  /// inspector width is: the reading measure the threshold above exists for.
  static const double _readingMinWidth = 420;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) => _build(
        context,
        inspector:
            !widget.compact &&
            (widget.showMetaColumn ||
                constraints.maxWidth >= _inspectorMinPanelWidth),
        panelWidth: constraints.maxWidth,
      ),
    );
  }

  Widget _build(
    BuildContext context, {
    required bool inspector,
    required double panelWidth,
  }) {
    final Recording recording = widget.recording;
    final RecordingsController controller = widget.controller;
    final List<RecordingRevision> revisions = controller.revisionsFor(
      recording.id,
    );
    final String? projectName = widget.projectName;
    final List<Project> projects = widget.projects;
    final List<String> tagSuggestions = widget.tagSuggestions;
    final VoidCallback onEdit = widget.onEdit;
    final VoidCallback onToggleProcessed = widget.onToggleProcessed;
    final VoidCallback? onAppendRecording = widget.onAppendRecording;
    final VoidCallback? onAppendNote = widget.onAppendNote;
    final ValueChanged<CaptureType>? onAppendUpload = widget.onAppendUpload;
    final bool isMarkingDone = widget.isMarkingDone;
    final VoidCallback? onConfigureModels = widget.onConfigureModels;
    final double? costUsd = widget.costUsd;
    final ScrollController? scrollController = widget.scrollController;
    final bool compact = widget.compact;

    final String transcript = (recording.transcript ?? '').trim();
    final String summary = (recording.summary ?? '').trim();
    final int wordCount = transcript.isEmpty
        ? 0
        : transcript
              .split(RegExp(r'\s+'))
              .where((String s) => s.isNotEmpty)
              .length;

    final bool enriching = controller.isEnriching(recording.id);
    final bool showsHero = ProcessingHero.appliesTo(
      recording,
      enriching: enriching,
    );

    // Every field below is edited where it is read: a click turns it into a
    // field, and leaving the field writes it through the same controller
    // method the editor uses.
    final Widget title = InlineEditText(
      value: recording.title ?? '',
      semanticLabel: 'Edit title',
      hintText: File(recording.filePath).uri.pathSegments.last,
      fontSize: compact ? 18 : 22,
      onCommit: (String value) => controller.setTitle(recording.id, value),
      display: Text(
        displayNameFor(recording),
        style: ConsoleText.cardTitle.copyWith(
          fontSize: compact ? 19 : 26,
          height: 1.2,
        ),
      ),
    );
    final Widget metaLine = Text(
      metaLineFor(recording, File(recording.filePath).uri.pathSegments.last),
      style: ConsoleText.cardMeta.copyWith(fontSize: compact ? 12 : 13),
    );
    final List<Widget> resultHeader = <Widget>[
      if (CaptureResultHeader.appliesTo(recording)) ...<Widget>[
        CaptureResultHeader(
          controller: controller,
          recording: recording,
          onConfirmSuggestedRoute: widget.onConfirmSuggestedRoute,
          onAppendRecording: onAppendRecording,
          onAppendNote: onAppendNote,
          onAppendUpload: onAppendUpload,
        ),
        const SizedBox(height: 16),
      ],
    ];
    final Widget badges = _PanelBadges(
      controller: controller,
      recording: recording,
      projectName: projectName,
      projects: projects,
    );
    final List<Widget> media = <Widget>[
      if (recording.hasPlayableAudio &&
          recording.filePath.isNotEmpty) ...<Widget>[
        _AudioPlaybackBar(controller: controller, recording: recording),
        const SizedBox(height: 16),
      ],
      if (recording.type == CaptureType.video &&
          recording.filePath.isNotEmpty) ...<Widget>[
        InlineVideoPlayer.forRecording(
          recording: recording,
          onOpenExternal: () => controller.openSource(recording.id),
        ),
        const SizedBox(height: 16),
      ],
      if (recording.type == CaptureType.image &&
          recording.filePath.isNotEmpty) ...<Widget>[
        _SourceImagePreview(file: File(recording.filePath)),
        const SizedBox(height: 16),
      ],
    ];
    final List<NoteAction> noteActions = _panelActionsFor(
      context,
      controller: controller,
      recording: recording,
      projectName: projectName,
      onEdit: onEdit,
      onAppendRecording: onAppendRecording,
      onAppendNote: onAppendNote,
      onAppendUpload: onAppendUpload,
      onRecordNew: widget.onRecordNew,
    );
    final List<NoteStep> steps = noteStepsFor(recording, enriching: enriching);
    final Widget actions = _PanelActions(
      actions: noteActions,
      reviewed: recording.isProcessedByUser,
      onToggleProcessed: onToggleProcessed,
      isMarkingDone: isMarkingDone,
    );
    // Why there is no text yet stays above the text on every form factor: a
    // failed capture with its reason folded away reads as an empty one.
    final List<Widget> status = <Widget>[
      if (recording.error != null) ...<Widget>[
        _ErrorBox(error: recording.error!, onConfigureModels: onConfigureModels),
        const SizedBox(height: 22),
      ],
      if (showsHero)
        const SizedBox.shrink()
      else if (controller.isEnriching(recording.id)) ...<Widget>[
        ProcessingStrip(enriching: true, type: recording.type),
        const SizedBox(height: 22),
      ] else if (recording.status == RecordingStatus.transcribing) ...<Widget>[
        ProcessingStrip(
          enriching: false,
          type: recording.type,
          processingTicker:
              controller.processingElapsedFor(recording.id) != null
              ? controller.processingTicker
              : null,
        ),
        const SizedBox(height: 22),
      ],
    ];
    final List<Widget> summarySection = <Widget>[
      _PanelSectionLabel(label: 'Summary'),
      const SizedBox(height: 8),
      InlineEditText(
        value: summary,
        semanticLabel: 'Edit summary',
        hintText: 'Summary / paraphrase',
        multiline: true,
        fontSize: 16,
        onCommit: (String value) => controller.setSummary(recording.id, value),
        display: summary.isEmpty
            ? Text(
                'Add a summary',
                style: ConsoleText.body.copyWith(
                  fontSize: 15,
                  color: Console.muted,
                ),
              )
            : SimpleMarkdown(
                text: summary,
                baseStyle: ConsoleText.body.copyWith(
                  fontSize: 16,
                  height: 1.6,
                  color: Console.text,
                ),
                accentColor: Console.accent,
                mutedColor: Console.muted,
                borderColor: Console.border,
              ),
      ),
    ];
    // The capture's text is what the view is for, so it is drawn at the
    // primary colour and the largest body size on the page.
    final TextStyle textStyle = ConsoleText.body.copyWith(
      fontSize: 16,
      height: 1.65,
      color: Console.text,
    );
    final List<Widget> textSection = <Widget>[
      _PanelSectionLabel(
        label: transcript.isEmpty ? 'Transcript' : 'Transcript · $wordCount words',
      ),
      const SizedBox(height: 8),
      CaptureTextTabs(
        key: ValueKey<String>('text-tabs-${recording.id}'),
        recording: recording,
        writing: controller.isWritingInstruction(recording.id),
        error: controller.instructionError(recording.id),
        onRewrite: RecordingsController.canWriteInstruction(recording)
            ? () => controller.writeInstruction(recording.id)
            : null,
        instructionBody: (String text) => SimpleMarkdown(
          text: text,
          baseStyle: textStyle,
          accentColor: Console.accent,
          mutedColor: Console.muted,
          borderColor: Console.border,
        ),
        raw: InlineEditText(
          value: transcript,
          semanticLabel: 'Edit transcript',
          hintText: 'Transcript / OCR text / note',
          multiline: true,
          allowEmpty: false,
          onCommit: (String value) =>
              controller.editTranscript(recording.id, value),
          display: transcript.isEmpty
              ? Text(
                  _emptyTextFor(recording),
                  style: ConsoleText.body.copyWith(
                    fontSize: 15,
                    color: Console.muted,
                  ),
                )
              : SimpleMarkdown(
                  text: transcript,
                  baseStyle: textStyle,
                  accentColor: Console.accent,
                  mutedColor: Console.muted,
                  borderColor: Console.border,
                ),
        ),
      ),
    ];
    final Widget tags = InlineEditTags(
      editor: TagEditor(
        tags: recording.tags,
        suggestions: tagSuggestions,
        onChanged: (List<String> values) =>
            controller.setTags(recording.id, values),
      ),
      display: Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          for (final String tag in recording.tags)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(
                color: Console.surfaceRaised,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '#$tag',
                style: ConsoleText.body.copyWith(
                  fontSize: 12,
                  color: Console.muted,
                ),
              ),
            ),
          if (recording.tags.isEmpty)
            Text(
              'Add tags',
              style: ConsoleText.body.copyWith(
                fontSize: 13,
                color: Console.muted,
              ),
            )
          else
            CopyButton(
              text: tagsClipboardText(recording.tags),
              tooltip: 'Copy tags',
              semanticLabel: 'Copy tags to clipboard',
              size: 26,
              iconSize: 13,
            ),
        ],
      ),
    );
    final List<Widget> trail = <Widget>[
      if (recording.routes.isNotEmpty) ...<Widget>[
        const SizedBox(height: 18),
        Row(
          children: <Widget>[
            Icon(
              Icons.subdirectory_arrow_right_rounded,
              size: 14,
              color: Console.green,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                recording.routes.last.target,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ConsoleText.micro.copyWith(color: Console.green),
              ),
            ),
          ],
        ),
        _RouteOutcomeBlock(route: recording.routes.last),
      ],
      if (CaptureThread.appliesTo(
        CaptureThread.entriesFor(recording, revisions),
      )) ...<Widget>[
        const SizedBox(height: 24),
        CaptureThread(recording: recording, revisions: revisions),
      ],
    ];

    // Text first on every form factor. On a desktop the rest stays open, as
    // there is room for it beside the list; on a phone it folds behind one
    // DETAILS toggle and the moves that matter most ride the bottom bar, so
    // the first screen is the capture's text rather than its controls (#451).
    final List<Widget> articleChildren = compact
        ? <Widget>[
            title,
            const SizedBox(height: 6),
            metaLine,
            const SizedBox(height: 14),
            NoteProgressStrip(steps: steps),
            const SizedBox(height: 16),
            ...status,
            ...media,
            ...textSection,
            const SizedBox(height: 20),
            KeyedSubtree(
              key: _detailsAnchor,
              child: _DetailsToggle(
                key: CaptureDetailPanel.detailsToggleKey,
                open: _detailsOpen,
                hint: _detailsHint(recording),
                onTap: _toggleDetails,
              ),
            ),
            if (_detailsOpen) ...<Widget>[
              const SizedBox(height: 16),
              ...resultHeader,
              badges,
              const SizedBox(height: 24),
              ...summarySection,
              const SizedBox(height: 24),
              tags,
              ...trail,
            ],
          ]
        : <Widget>[
            ...resultHeader,
            badges,
            const SizedBox(height: 14),
            title,
            const SizedBox(height: 8),
            metaLine,
            const SizedBox(height: 20),
            ...media,
            if (!inspector) ...<Widget>[
              actions,
              const SizedBox(height: 24),
            ],
            ...status,
            ...textSection,
            const SizedBox(height: 24),
            ...summarySection,
            const SizedBox(height: 24),
            tags,
            ...trail,
          ];

    final Widget article = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: effectiveReadingWidth),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: articleChildren,
      ),
    );

    final Widget meta = _PanelMeta(
      controller: controller,
      recording: recording,
      costUsd: costUsd,
      showKeys: !compact,
    );

    final Widget hero = ProcessingHero(
      enriching: enriching,
      type: recording.type,
      processingTicker:
          !enriching && controller.processingElapsedFor(recording.id) != null
          ? controller.processingTicker
          : null,
    );

    if (inspector) {
      // Direction B (#551): the text on the left, and an inspector on the
      // right that holds where the capture stands, every move on it and the
      // file facts. Each scrolls on its own, so Mark done never leaves the
      // screen under a long transcript.
      final Widget reading = SelectionArea(
        child: ListView(
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(32, 28, 20, 48),
          children: <Widget>[
            if (showsHero) ...<Widget>[hero, const SizedBox(height: 24)],
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Flexible(child: article),
                  Padding(
                    padding: const EdgeInsets.only(left: 12),
                    child: PaneResizeHandle(
                      semanticLabel: 'Resize detail reading pane',
                      onDragDelta: _handleReadingWidthDelta,
                      onReset: _handleReadingWidthReset,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(child: reading),
          PaneResizeHandle(
            semanticLabel: 'Resize metadata column',
            onDragDelta: _handleMetaWidthDelta,
            onReset: _handleMetaWidthReset,
          ),
          Container(
            key: CaptureDetailPanel.inspectorKey,
            width: math.max(
              AppSettings.minDetailMetaWidth,
              math.min(effectiveMetaWidth, panelWidth - _readingMinWidth),
            ),
            decoration: BoxDecoration(
              color: Console.surfaceDeep,
              border: Border(left: BorderSide(color: Console.border)),
            ),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
              children: <Widget>[
                NoteProgressCard(
                  steps: steps,
                  reviewed: recording.isProcessedByUser,
                  onToggleProcessed: isMarkingDone ? null : onToggleProcessed,
                ),
                const SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.only(left: 10, bottom: 6),
                  child: _PanelSectionLabel(label: 'Actions'),
                ),
                NoteActionList(actions: noteActions),
                const SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.only(left: 10, bottom: 6),
                  child: _PanelSectionLabel(label: 'File'),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: meta,
                ),
              ],
            ),
          ),
        ],
      );
    }

    final Widget body = SelectionArea(
      child: ListView(
        controller: scrollController,
        padding: compact
            ? const EdgeInsets.fromLTRB(16, 16, 16, 32)
            : const EdgeInsets.fromLTRB(48, 36, 48, 48),
        children: <Widget>[
          if (showsHero) ...<Widget>[hero, const SizedBox(height: 24)],
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Flexible(child: article),
                if (!compact)
                  Padding(
                    padding: const EdgeInsets.only(left: 12),
                    child: PaneResizeHandle(
                      semanticLabel: 'Resize detail reading pane',
                      onDragDelta: _handleReadingWidthDelta,
                      onReset: _handleReadingWidthReset,
                    ),
                  ),
              ],
            ),
          ),
          if (!compact || _detailsOpen) ...<Widget>[
            const SizedBox(height: 32),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: effectiveReadingWidth),
              child: meta,
            ),
          ],
        ],
      ),
    );
    if (!compact) return body;
    return Column(
      children: <Widget>[
        Expanded(child: body),
        _PhoneBar(
          key: CaptureDetailPanel.barKey,
          recording: recording,
          actions: noteActions,
          factsLine: _factsLineFor(controller, recording, costUsd),
          onToggleProcessed: onToggleProcessed,
          isMarkingDone: isMarkingDone,
          onRecordNew: widget.onRecordNew,
          onCancel: () => controller.cancelProcessing(recording.id),
          onRetry: () => controller.retryTranscription(recording.id),
        ),
      ],
    );
  }
}

/// The file facts in one sentence, for the phone's actions sheet.
String _factsLineFor(
  RecordingsController controller,
  Recording recording,
  double? costUsd,
) {
  final String? size = formatBytes(recording.totalSizeBytes);
  final int segments = recording.segments.isEmpty
      ? 1
      : recording.segments.length;
  return <String>[
    'File verified${size == null ? '' : ', $size'}',
    'index persisted, $segments ${segments == 1 ? 'segment' : 'segments'}',
    if (costUsd != null) 'cost ${formatUsd(costUsd)}',
    'saved ${formatDateTime(recording.createdAt)}',
  ].join(' · ');
}

class _PanelSectionLabel extends StatelessWidget {
  _PanelSectionLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label.toUpperCase(),
      style: ConsoleText.micro.copyWith(
        fontSize: 11,
        letterSpacing: 1.3,
        color: Console.muted,
      ),
    );
  }
}

/// What the folded DETAILS section holds, in a few words, so a phone knows
/// whether it is worth opening: `TASK · summary · 3 tags`.
String _detailsHint(Recording recording) => <String>[
  if (recording.category != null) recording.category!.label,
  if ((recording.summary ?? '').trim().isNotEmpty) 'summary',
  if (recording.tags.isNotEmpty)
    '${recording.tags.length} ${recording.tags.length == 1 ? 'tag' : 'tags'}',
].join(' · ');

/// The phone's single fold under the text: badges, actions, summary, tags,
/// thread and file facts open and close together.
class _DetailsToggle extends StatelessWidget {
  _DetailsToggle({
    super.key,
    required this.open,
    required this.hint,
    required this.onTap,
  });

  final bool open;
  final String hint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      expanded: open,
      label: open ? 'Hide details' : 'Show details',
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: Console.border)),
          ),
          child: Row(
            children: <Widget>[
              Text(
                'DETAILS',
                style: ConsoleText.micro.copyWith(
                  fontSize: 11,
                  color: Console.dimText,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  hint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ConsoleText.cardMeta.copyWith(fontSize: 12),
                ),
              ),
              Icon(
                open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                size: 20,
                color: Console.muted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The phone's bottom bar (#551): Actions, which opens the sheet holding every
/// move on the capture, and Mark done. Retry or Cancel stays one tap while it
/// applies, and so does Record, the next thought right after this one (#452).
/// Each fires the same entry point the desktop inspector does.
class _PhoneBar extends StatelessWidget {
  _PhoneBar({
    super.key,
    required this.recording,
    required this.actions,
    required this.factsLine,
    required this.onToggleProcessed,
    required this.isMarkingDone,
    required this.onCancel,
    required this.onRetry,
    this.onRecordNew,
  });

  final Recording recording;
  final List<NoteAction> actions;
  final String factsLine;
  final VoidCallback? onRecordNew;
  final VoidCallback onToggleProcessed;
  final bool isMarkingDone;
  final VoidCallback onCancel;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final bool canRetry =
        recording.status == RecordingStatus.failed ||
        recording.awaitsProcessing;
    final bool canCancel =
        recording.status == RecordingStatus.transcribing ||
        recording.status == RecordingStatus.pendingTranscription;

    // Out of the way while the keyboard is up for an inline edit: buttons
    // pinned above it would cost the field it is editing.
    if (MediaQuery.viewInsetsOf(context).bottom > 0) {
      return const SizedBox.shrink();
    }
    return Container(
      decoration: BoxDecoration(
        color: Console.surface,
        border: Border(top: BorderSide(color: Console.border)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Row(
            children: <Widget>[
              if (canCancel)
                _BarButton(
                  icon: Icons.close_rounded,
                  label: 'Cancel',
                  semanticLabel: 'Cancel processing',
                  onPressed: onCancel,
                )
              else if (canRetry)
                _BarButton(
                  icon: Icons.refresh_rounded,
                  label: 'Retry',
                  semanticLabel: 'Retry processing',
                  onPressed: onRetry,
                ),
              if (onRecordNew != null)
                _BarButton(
                  icon: Icons.mic_rounded,
                  label: 'Record',
                  semanticLabel: CaptureDetailPanel.recordNewLabel,
                  onPressed: onRecordNew,
                ),
              if (canCancel || canRetry || onRecordNew != null)
                const SizedBox(width: 8),
              Expanded(
                flex: 10,
                child: Semantics(
                  button: true,
                  label: CaptureDetailPanel.actionsLabel,
                  excludeSemantics: true,
                  onTap: () => _openSheet(context),
                  child: OutlinedButton(
                    onPressed: () => _openSheet(context),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Console.accent,
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      side: BorderSide(color: Console.accent),
                      textStyle: ConsoleText.body.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('Actions'),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 14,
                child: NoteDoneButton(
                  reviewed: recording.isProcessedByUser,
                  onPressed: isMarkingDone ? null : onToggleProcessed,
                  horizontalPadding: 8,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openSheet(BuildContext context) => showNoteActionsSheet(
    context,
    actions: actions,
    factsLine: factsLine,
  );
}

/// Icon over a short label, for the one-tap moves beside Actions.
class _BarButton extends StatelessWidget {
  _BarButton({
    required this.icon,
    required this.label,
    required this.semanticLabel,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final String semanticLabel;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final Color color = onPressed == null ? Console.muted : Console.text;
    return SizedBox(
      width: 56,
      child: Semantics(
        button: true,
        label: semanticLabel,
        enabled: onPressed != null,
        excludeSemantics: true,
        onTap: onPressed,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(icon, size: 20, color: color),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ConsoleText.body.copyWith(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Category first — it is the one coloured label, and the only place besides
/// the list's dot that the category colour is spent — then the project, then
/// whatever the pipeline is doing.
class _PanelBadges extends StatelessWidget {
  _PanelBadges({
    required this.controller,
    required this.recording,
    required this.projectName,
    required this.projects,
  });

  final RecordingsController controller;
  final Recording recording;
  final String? projectName;
  final List<Project> projects;

  /// Menu value for "none": a null item would read as a dismissed menu.
  static const String _none = '';

  @override
  Widget build(BuildContext context) {
    final bool enriching = controller.isEnriching(recording.id);
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        _BadgeMenu(
          tooltip: 'Set category',
          selected: recording.category?.name ?? _none,
          options: <(String, String)>[
            (_none, '—'),
            for (final CaptureCategory value in CaptureCategory.values)
              (value.name, value.label),
          ],
          onSelected: (String name) => controller.setCategory(
            recording.id,
            name == _none ? null : CaptureCategory.fromName(name),
          ),
          child: recording.category != null
              ? StatusPill(
                  label: recording.category!.label,
                  color: categoryColorFor(recording.category),
                  outlined: true,
                )
              : StatusPill(
                  label: '+ CATEGORY',
                  color: Console.muted,
                  outlined: true,
                ),
        ),
        _BadgeMenu(
          tooltip: recording.priorityReason ?? 'Set priority',
          selected: recording.priority?.name ?? _none,
          options: <(String, String)>[
            (_none, '—'),
            for (final CapturePriority value in CapturePriority.values)
              (value.name, value.label),
          ],
          onSelected: (String name) => controller.setPriority(
            recording.id,
            CapturePriority.tryName(name),
          ),
          child: recording.priority != null
              ? StatusPill(
                  label: recording.priority!.label,
                  color: priorityColorFor(recording.priority!),
                  outlined: true,
                )
              : StatusPill(
                  label: '+ PRIORITY',
                  color: Console.muted,
                  outlined: true,
                ),
        ),
        if (enriching)
          StatusPill(label: 'ANALYZING', color: Console.accent, pulse: true)
        else
          switch (recording.status) {
            RecordingStatus.saved => StatusPill(
              label: 'RAW',
              color: Console.muted,
            ),
            RecordingStatus.pendingTranscription => StatusPill(
              label: 'QUEUED',
              color: Console.amber,
            ),
            RecordingStatus.transcribing => StatusPill(
              label: recording.type == CaptureType.image
                  ? 'EXTRACTING'
                  : 'TRANSCRIBING',
              color: Console.accent,
              pulse: true,
            ),
            RecordingStatus.failed => StatusPill(
              label: 'FAILED',
              color: Console.red,
            ),
            RecordingStatus.completed => const SizedBox.shrink(),
          },
        if (projects.isNotEmpty)
          _BadgeMenu(
            tooltip: 'Set project',
            selected: recording.projectId ?? _none,
            options: <(String, String)>[
              (_none, '—'),
              for (final Project project in projects)
                (project.id, project.name),
            ],
            onSelected: (String id) =>
                controller.setProject(recording.id, id == _none ? null : id),
            child: Text(
              projectName ?? '+ project',
              style: ConsoleText.body.copyWith(
                fontSize: 13,
                color: Console.muted,
              ),
            ),
          )
        else if (projectName != null)
          Text(
            projectName!,
            style: ConsoleText.body.copyWith(
              fontSize: 13,
              color: Console.muted,
            ),
          ),
      ],
    );
  }
}

/// A badge that opens a pick-one menu. The choice writes on the tap, like a
/// chip in the editor.
class _BadgeMenu extends StatelessWidget {
  _BadgeMenu({
    required this.tooltip,
    required this.selected,
    required this.options,
    required this.onSelected,
    required this.child,
  });

  final String tooltip;
  final String selected;

  /// `(value, label)` pairs, in display order.
  final List<(String, String)> options;
  final ValueChanged<String> onSelected;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: tooltip,
      initialValue: selected,
      color: Console.surface,
      onSelected: (String value) {
        if (value != selected) onSelected(value);
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
        for (final (String value, String label) in options)
          PopupMenuItem<String>(
            value: value,
            height: 36,
            child: Text(
              label,
              style: ConsoleText.body.copyWith(
                fontSize: 13,
                color: value == selected ? Console.accent : Console.text,
              ),
            ),
          ),
      ],
      child: MouseRegion(cursor: SystemMouseCursors.click, child: child),
    );
  }
}

/// Every move the open capture offers except Mark done, in the order the
/// action row, the desktop inspector and the phone's sheet all show them
/// (#551). Each calls the controller entry point the card calls.
List<NoteAction> _panelActionsFor(
  BuildContext context, {
  required RecordingsController controller,
  required Recording recording,
  required String? projectName,
  required VoidCallback onEdit,
  VoidCallback? onAppendRecording,
  VoidCallback? onAppendNote,
  ValueChanged<CaptureType>? onAppendUpload,
  VoidCallback? onRecordNew,
}) {
  final bool canRetry =
      recording.status == RecordingStatus.failed || recording.awaitsProcessing;
  final bool canCancel =
      recording.status == RecordingStatus.transcribing ||
      recording.status == RecordingStatus.pendingTranscription;
  final bool reviewed = recording.isProcessedByUser;
  final String transcript = (recording.transcript ?? '').trim();
  final bool hasTranscript = transcript.isNotEmpty;
  final bool isEnriching = controller.isEnriching(recording.id);
  final bool isPlaying = controller.playingId == recording.id;

  return <NoteAction>[
    if (onRecordNew != null)
      NoteAction(
        icon: Icons.mic_rounded,
        label: 'Record',
        listLabel: 'Record a new capture',
        semanticLabel: CaptureDetailPanel.recordNewLabel,
        onPressed: onRecordNew,
      ),
    if (canCancel)
      NoteAction(
        icon: Icons.close_rounded,
        label: 'Cancel',
        listLabel: 'Cancel processing',
        onPressed: () => controller.cancelProcessing(recording.id),
      ),
    if (canRetry)
      NoteAction(
        icon: Icons.refresh_rounded,
        label: 'Retry',
        listLabel: 'Retry processing',
        primary: true,
        onPressed: () => controller.retryTranscription(recording.id),
      ),
    if (hasTranscript)
      NoteAction(
        icon: Icons.auto_awesome_outlined,
        label: 'Enrich',
        listLabel: recording.category == null ? 'Enrich' : 'Enrich again',
        primary: !canRetry,
        semanticLabel: 'Run LLM enrichment',
        onPressed: isEnriching
            ? null
            : () => controller.retryEnrichment(recording.id),
      ),
    if (recording.hasPlayableAudio)
      NoteAction(
        icon: isPlaying ? Icons.stop_rounded : Icons.play_arrow_rounded,
        label: isPlaying ? 'Stop' : 'Play',
        listLabel: isPlaying ? 'Stop playback' : 'Play recording',
        semanticLabel: isPlaying ? 'Stop playback' : 'Play recording',
        onPressed: () => controller.togglePlayback(recording.id),
      )
    else if (recording.type == CaptureType.video ||
        recording.type == CaptureType.file)
      NoteAction(
        icon: Icons.open_in_new_rounded,
        label: 'Open',
        listLabel: 'Open source',
        semanticLabel: recording.type == CaptureType.file
            ? RecordingCard.openFileLabel
            : RecordingCard.openVideoLabel,
        onPressed: () => controller.openSource(recording.id),
      ),
    if ((controller.canHandoff(recording) || controller.canSend(recording)) &&
        !reviewed)
      NoteAction(
        icon: Icons.smart_toy_outlined,
        label: 'Send',
        listLabel: 'Send to agent',
        semanticLabel: RecordingCard.handoffLabel,
        onPressed: () => showHandoffSheet(
          context,
          controller: controller,
          recording: recording,
          projectName: projectName,
        ),
      ),
    if (controller.canRoute(recording) && !reviewed)
      NoteAction(
        icon: Icons.outbound_outlined,
        label: 'Route',
        semanticLabel: RecordingCard.routeLabel,
        onPressed: () => controller.route(recording.id),
      ),
    if (controller.mirrorsToVault && hasTranscript)
      NoteAction(
        icon: Icons.folder_shared_outlined,
        label: 'Vault',
        listLabel: 'Sync to vault',
        semanticLabel: 'Sync to Obsidian vault',
        onPressed: () => controller.retryVaultMirror(recording.id),
      ),
    // The result header carries this action while the capture is open.
    if (!CaptureResultHeader.appliesTo(recording) &&
        (onAppendRecording != null ||
            onAppendNote != null ||
            onAppendUpload != null))
      NoteAction(
        icon: Icons.add_rounded,
        label: '+ Fragment',
        listLabel: 'Add a fragment',
        onPressed: () => showAppendFragmentMenu(
          context,
          onAppendRecording: onAppendRecording,
          onAppendNote: onAppendNote,
          onAppendUpload: onAppendUpload,
        ),
      ),
    NoteAction(
      icon: Icons.edit_outlined,
      label: 'Edit',
      listLabel: 'Edit note',
      semanticLabel: 'Edit title and text',
      onPressed: onEdit,
    ),
    if (hasTranscript)
      NoteAction(
        icon: Icons.copy_rounded,
        label: 'Copy',
        listLabel: 'Copy note',
        semanticLabel: 'Copy full text to clipboard',
        copyText: recording.displayText.trim(),
        onPressed: null,
      ),
    // Last, so it sits beside Mark done: it is the third way off the desk
    // (#383) — done, delegated, or back on a date.
    NoteAction(
      icon: recording.repeatEveryDays != null
          ? Icons.event_repeat_rounded
          : Icons.event_outlined,
      label: 'Schedule',
      semanticLabel: 'Schedule capture',
      onPressed: () => _scheduleCapture(context, controller, recording),
    ),
  ];
}

Future<void> _scheduleCapture(
  BuildContext context,
  RecordingsController controller,
  Recording recording,
) async {
  final ScheduleChoice? choice = await showScheduleDialog(context, recording);
  if (choice == null) return;
  if (choice.clear) {
    await controller.unschedule(recording.id);
  } else if (choice.at != null) {
    await controller.schedule(
      recording.id,
      choice.at!,
      repeatEveryDays: choice.repeatEveryDays,
    );
  }
}

/// The medium-width action row: the shared actions as buttons that wrap, and
/// Mark done beside them.
class _PanelActions extends StatelessWidget {
  _PanelActions({
    required this.actions,
    required this.reviewed,
    required this.onToggleProcessed,
    required this.isMarkingDone,
  });

  final List<NoteAction> actions;
  final bool reviewed;
  final VoidCallback onToggleProcessed;
  final bool isMarkingDone;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              for (final NoteAction action in actions)
                action.copyText != null
                    ? _PanelCopyButton(text: action.copyText!)
                    : _PanelButton(
                        icon: action.icon,
                        label: action.label,
                        semanticLabel: action.semanticLabel,
                        primary: action.primary,
                        onPressed: action.onPressed,
                      ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        _PanelButton(
          icon: reviewed
              ? Icons.check_circle_rounded
              : Icons.check_circle_outline_rounded,
          label: reviewed ? 'Reopen' : 'Mark done',
          semanticLabel: reviewed ? 'Reopen capture' : 'Mark reviewed',
          outlined: true,
          onPressed: isMarkingDone ? null : onToggleProcessed,
        ),
      ],
    );
  }
}

class _PanelButton extends StatelessWidget {
  _PanelButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.semanticLabel,
    this.primary = false,
    this.outlined = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final String? semanticLabel;
  final bool primary;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final Color foreground = primary ? Console.ink : Console.text;
    final ButtonStyle style = TextButton.styleFrom(
      foregroundColor: foreground,
      backgroundColor: primary ? Console.accent : Colors.transparent,
      disabledForegroundColor: Console.muted,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      minimumSize: const Size(0, 34),
      textStyle: ConsoleText.body.copyWith(
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: outlined || !primary
            ? BorderSide(color: Console.border)
            : BorderSide.none,
      ),
    );
    final Widget button = TextButton.icon(
      onPressed: onPressed,
      style: style,
      icon: Icon(icon, size: 16),
      label: Text(label),
    );
    if (semanticLabel == null) return button;
    return Semantics(
      label: semanticLabel,
      button: true,
      excludeSemantics: true,
      enabled: onPressed != null,
      onTap: onPressed,
      child: button,
    );
  }
}

/// Copy with a label that answers. The app uses no snackbars, so the button
/// itself says `Copied` for a moment, the way [CopyButton] morphs its icon.
class _PanelCopyButton extends StatefulWidget {
  const _PanelCopyButton({required this.text});

  final String text;

  @override
  State<_PanelCopyButton> createState() => _PanelCopyButtonState();
}

class _PanelCopyButtonState extends State<_PanelCopyButton> {
  bool _copied = false;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    setState(() => _copied = true);
    _reset?.cancel();
    _reset = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return _PanelButton(
      icon: _copied ? Icons.check_rounded : Icons.copy_rounded,
      label: _copied ? 'Copied' : 'Copy',
      semanticLabel: 'Copy full text to clipboard',
      onPressed: _copy,
    );
  }
}

/// The facts the card used to print in its footer, one per line.
class _PanelMeta extends StatelessWidget {
  _PanelMeta({
    required this.controller,
    required this.recording,
    required this.costUsd,
    required this.showKeys,
  });

  final RecordingsController controller;
  final Recording recording;
  final double? costUsd;

  /// The shortcut legend, which means nothing on a phone.
  final bool showKeys;

  @override
  Widget build(BuildContext context) {
    final List<(String, Widget)> rows = <(String, Widget)>[
      ('File', _value('verified')),
      ('Size', _value(formatBytes(recording.totalSizeBytes) ?? '—')),
      ('Cost', _value(costUsd == null ? '—' : formatUsd(costUsd!))),
      ('Saved', _value(formatDateTime(recording.createdAt))),
      ('Index', _value('persisted')),
      ('Status', _value(_statusLabel())),
      if (recording.segments.isNotEmpty)
        ('Segments', _value('${recording.segments.length}')),
      if (controller.mirrorsToVault &&
          (recording.transcript ?? '').trim().isNotEmpty)
        (
          'Vault',
          _VaultSyncBadge(controller: controller, recordingId: recording.id),
        ),
    ];
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Console.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final (String key, Widget value) in rows)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: Console.border)),
              ),
              child: Row(
                children: <Widget>[
                  Text(
                    key,
                    style: ConsoleText.body.copyWith(
                      fontSize: 13,
                      color: Console.muted,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: value,
                    ),
                  ),
                ],
              ),
            ),
          if (showKeys) ...<Widget>[
          const SizedBox(height: 16),
          Text(
            '↑ / ↓  move · enter  open\n'
            'Ctrl+F  search',
            style: ConsoleText.micro.copyWith(
              height: 1.7,
              color: Console.muted,
            ),
          ),
          ],
        ],
      ),
    );
  }

  Widget _value(String text) => Text(
    text,
    overflow: TextOverflow.ellipsis,
    maxLines: 1,
    style: ConsoleText.cardMeta.copyWith(fontSize: 13, color: Console.text),
  );

  String _statusLabel() {
    if (controller.isEnriching(recording.id)) return 'analyzing';
    return switch (recording.status) {
      RecordingStatus.saved => 'raw',
      RecordingStatus.pendingTranscription => 'queued',
      RecordingStatus.transcribing => 'transcribing',
      RecordingStatus.failed => 'failed',
      RecordingStatus.completed =>
        recording.category == null ? 'ready' : 'enriched',
    };
  }
}

/// The latest delivery's outcome line and the agent's summary, under its
/// target in the detail panel. Nothing when the destination reports nothing.
class _RouteOutcomeBlock extends StatelessWidget {
  _RouteOutcomeBlock({required this.route});

  final RouteRecord route;

  @override
  Widget build(BuildContext context) {
    final RouteOutcome? outcome = route.outcome;
    if (outcome == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 5, left: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            outcomeLineFor(outcome, kind: route.kind),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: ConsoleText.micro.copyWith(color: Console.mutedSoft),
          ),
          if (outcome.summary case final String summary)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: OutcomeSummaryLine(summary: summary),
            ),
        ],
      ),
    );
  }
}
