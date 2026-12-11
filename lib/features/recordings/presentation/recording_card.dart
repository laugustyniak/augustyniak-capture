import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../../app/markdown/simple_markdown.dart';
import '../../../app/ui_kit.dart';
import '../../gamification/presentation/done_burst_animation.dart';
import '../../projects/data/native_agent_jobs.dart';
import '../domain/agent_artifact.dart';
import '../domain/capture_type.dart';
import '../domain/recording.dart';
import '../domain/related_captures.dart';
import '../domain/route_record.dart';
import '../domain/suggested_route.dart';
import 'agent_runs.dart';
import 'card_parts.dart';

/// One queue item, in the design's "console card" form.
///
/// Reads top to bottom as the pipeline does: what was captured (tile, name,
/// facts), where it is now (status pill), what came out of it (excerpt), and
/// the durability guarantee underneath (`file verified · … · persisted`). That
/// last line is the whole point of the app made visible, so it is present on
/// every card including failed ones — a processing failure never costs you the
/// source.
class RecordingCard extends StatelessWidget {
  const RecordingCard({
    super.key,
    required this.recording,
    required this.isPlaying,
    this.isEnriching = false,
    this.isMarkingDone = false,
    this.projectName,
    required this.onTogglePlay,
    required this.onOpen,
    required this.onRetry,
    required this.onEnrich,
    required this.onEdit,
    required this.onToggleProcessed,
    required this.onRoute,
    this.canRoute = false,
    required this.onHandoff,
    this.canHandoff = false,
    this.suggestedRoute,
    this.onConfirmSuggestedRoute,
    this.onDismissSuggestedRoute,
    this.onSelectArtifact,
    this.onOpenOutcome,
    this.canOpenOutcome,
    this.onListenOutcome,
    this.onReplyOutcome,
    this.onAttachSession,
    this.focused = false,
    this.costUsd,
    this.onOpenFocus,
    this.onConfigureModels,
    this.onCancelProcessing,
    this.processingTicker,
    this.relatedCount = 0,
    this.repeatCount = 0,
    this.agentJobs,
  });

  /// Null hides the AGENT pill; set when local agent jobs can be read.
  final NativeAgentJobs? agentJobs;

  /// Said in both places the action is offered — the poster and the button —
  /// so a screen reader announces one action, not two different-sounding ones.
  /// It names the *destination* deliberately: unlike audio, this leaves the
  /// app. Public so a test cannot drift from the string it asserts on.
  static const String openVideoLabel = 'Open video externally';
  static const String openFileLabel = 'Open file externally';

  /// Names the four fields the enrichment pass can fill, so the animation says
  /// *what* is being analysed rather than just that something is. Public for
  /// the same reason as [openVideoLabel].
  static const String analyzingLabel =
      'analyzing text · title, category, summary, tags';

  /// Names the destination, not the gesture: this is the one control that takes
  /// a capture out of the app, and "route" alone says nothing about where.
  ///
  /// "Hand off" also absorbs the old trailing `and close`: the item leaving the
  /// user's desk *is* what closing means here, so stating it twice only invited
  /// the reader to look for a second effect.
  static const String routeLabel = "Hand off to the project's inbox";

  /// The second destination, and the one that does something rather than
  /// filing something. It opens the Send to… sheet, which reaches a terminal
  /// agent (when the project has one) and any assistant, so it names both.
  /// Kept distinct from [routeLabel] in wording as well as icon: two controls
  /// that both said "hand off" would be one control the user has to guess at.
  static const String handoffLabel =
      'Send this capture to an assistant or agent';

  /// Turns the suggested destination down for good: the model never proposes
  /// one for this capture again.
  static const String dismissSuggestionLabel = 'Dismiss suggested destination';

  final Recording recording;
  final bool isPlaying;

  /// The second AI stage is reading this item's text right now. Not a
  /// [RecordingStatus]: the item is already `completed` and on disk, so this
  /// only ever changes what the card *says is happening*, never what the queue
  /// considers finished — a card in this state stays in the READY bucket and
  /// keeps every control it had.
  final bool isEnriching;

  /// The durable review write is in flight. This is deliberately view-only:
  /// the check mark still comes from [recording.isProcessedByUser], so a slow
  /// or failed disk write can never make the card claim it is already done.
  final bool isMarkingDone;

  /// Resolved name of the item's project, or null when it has none. Resolved by
  /// the caller rather than looked up here: the card never reaches past the
  /// item it was handed, and a dangling id is the queue's problem to name.
  final String? projectName;

  final VoidCallback onTogglePlay;

  /// Hands the source to the platform's own player/viewer. Deliberately not
  /// folded into [onTogglePlay]: audio plays *in* the app and is stateful
  /// ([isPlaying] drives the stop icon), while a video is an external launch
  /// with no state to come back to. One callback would have to lie about one
  /// of the two.
  final VoidCallback onOpen;
  final VoidCallback onRetry;
  final VoidCallback onEnrich;
  final VoidCallback onEdit;
  final VoidCallback onToggleProcessed;

  /// Sends the capture to its project's inbox and closes it in one gesture.
  final VoidCallback onRoute;

  /// Whether the item has a destination at all. False hides the control rather
  /// than disabling it: a permanently greyed button on every capture of an
  /// install with no projects is noise that never becomes an action.
  final bool canRoute;

  /// Opens the handoff sheet — agent, prompt, launch. Unlike [onRoute] this one
  /// deliberately does not act on the tap: it starts a process on the user's
  /// machine, and which agent gets the work is a decision about the task rather
  /// than a setting to be read silently off the project.
  final VoidCallback onHandoff;

  /// Whether any agent can be started for this capture. Hidden when false, for
  /// the same reason as [canRoute] — an install with no repository configured
  /// would otherwise carry a dead button on every row.
  final bool canHandoff;

  /// The enrichment model's proposed destination, already re-checked against
  /// the item as it is now (`RecordingsController.suggestedRouteAction`): null
  /// draws nothing, so the card never shows a control that cannot deliver.
  final SuggestedRouteAction? suggestedRoute;

  /// Confirms the suggestion. The host maps it onto the existing entry point —
  /// `route` for a file or Command kind, the handoff sheet for an agent — so
  /// the card holds no delivery logic of its own.
  final VoidCallback? onConfirmSuggestedRoute;
  final VoidCallback? onDismissSuggestedRoute;
  final void Function(AgentArtifact artifact)? onSelectArtifact;

  /// Opens the delivery's own page on the control plane. Null where nothing can
  /// open a link, which renders the line dimmed rather than hiding it: what
  /// came back is worth reading even where it cannot be followed.
  final void Function(RouteOutcome outcome)? onOpenOutcome;

  /// Whether *this* outcome has somewhere to go — a pull request, or a control
  /// plane whose address is still configured. Asked per outcome rather than
  /// once for the card, because the answer differs row by row.
  final bool Function(RouteOutcome outcome)? canOpenOutcome;

  /// Reads the outcome's summary aloud (#252). Null where there is no speaker,
  /// which hides the control rather than offering one that can only fail.
  final VoidCallback? onListenOutcome;

  /// Starts a spoken reply: a recording appended to this capture through the
  /// one append path. Null hides it — no microphone path, or a take is
  /// already running.
  final VoidCallback? onReplyOutcome;

  /// Opens a terminal on the agent session the latest delivery started — the
  /// way back into a session that ran in the background. Null where no
  /// launcher exists, which hides the action; the session name on the route
  /// line still says where it went.
  final void Function(String sessionName)? onAttachSession;

  /// This row is the one the keyboard is on.
  ///
  /// Drawn on the shell's border, which is the card's single state channel, and
  /// it outranks the others: `failed` and `reviewed` are properties of the item
  /// and stay true while the user looks elsewhere, whereas this answers "where
  /// am I", and a selection the user cannot see is the same as no selection.
  final bool focused;

  /// This capture's summed usage-event cost, resolved by the caller from
  /// `UsageRepository.totalsByCapture()` — one grouped query per queue build
  /// rather than one lookup per row. Null renders `cost —` on the durability
  /// line, the same as a legacy capture that predates this feature; the card
  /// never claims a cost it was not handed.
  final double? costUsd;

  /// Opens the capture's focus view. Null leaves the card inert to a tap, which
  /// is what a host with nowhere to open it should get rather than a gesture
  /// that does nothing.
  ///
  /// The card body used to be deliberately non-tappable, on the reasoning that
  /// "tap anywhere" would make the controls inside it ambiguous. It does not:
  /// every control here is a button that consumes its own tap, so the gesture
  /// only ever fires on the parts of the card that were dead space — the name,
  /// the excerpt, the durability line. What it buys is the thing the phone had
  /// no other route to, now that the row's accordion is gone.
  final VoidCallback? onOpenFocus;
  final VoidCallback? onConfigureModels;
  final VoidCallback? onCancelProcessing;
  final ValueListenable<Duration>? processingTicker;

  /// Captures close in meaning to this one (#272). Zero draws nothing, which
  /// is also what an install without an embedding model always passes.
  final int relatedCount;

  /// How many times this thought was said within two weeks, itself included.
  /// Badged from [RelatedLimits.repeatBadgeAt].
  final int repeatCount;

  @override
  Widget build(BuildContext context) {
    final bool failed = recording.status == RecordingStatus.failed;
    // Deliberately wider than `failed`, and deliberately not folded into it:
    // `failed` also drives the status pill and the red styling, and a capture
    // that is merely unprocessed has not failed at anything. What it shares
    // with a failure is that RETRY is the only thing that moves it — an
    // orphan-recovered or salvaged row is `saved` with no text, and gating the
    // button on `failed` alone left it with no control at all.
    final bool canRetry = failed || recording.awaitsProcessing;
    final bool isTranscribing = recording.status == RecordingStatus.transcribing;
    final bool isPendingProcessing =
        recording.status == RecordingStatus.pendingTranscription;
    final bool canCancel =
        onCancelProcessing != null && (isTranscribing || isPendingProcessing);
    final bool reviewed = recording.isProcessedByUser;
    // Enrichment cannot move the status — the item is already `completed` — but
    // the pill is the one place the user looks to find out what is going on, so
    // while the model reads the text it says that rather than the resting READY.
    final String baseTranscribing = recording.type == CaptureType.image
        ? 'EXTRACTING'
        : 'TRANSCRIBING';
    final String? transcribingLabel = isTranscribing ? baseTranscribing : null;
    final _StatusVisual? visual = isEnriching
        ? _StatusVisual('ANALYZING', Console.accent, pulse: true)
        : isTranscribing
        ? _StatusVisual(transcribingLabel!, Console.accent, pulse: true)
        : _statusVisual(recording);
    final String filename = File(recording.filePath).uri.pathSegments.last;
    final String displayName = displayNameFor(recording);
    // Generic processor output: a transcription, OCR text or a note body.
    final String transcript = recording.transcript ?? '';
    final bool hasTranscript = transcript.trim().isNotEmpty;
    final bool openable = recording.type == CaptureType.video ||
        recording.type == CaptureType.file;

    final List<Widget> pillWidgets = <Widget>[
      if (projectName != null)
        StatusPill(
          label: projectName!,
          color: Console.mutedSoft,
          outlined: true,
          // A project name is the user's own text and can be any length; the
          // pill ellipsizes it to the card, so the whole name rides a tooltip.
          tooltip: projectName,
        ),
      if (recording.category != null)
        StatusPill(
          label: recording.category!.label,
          color: categoryColorFor(recording.category),
          outlined: true,
        ),
      if (recording.priority != null)
        // The reason is the point of a model-assigned rank — without it a P0
        // is an assertion — so it rides a tooltip rather than costing a line.
        Tooltip(
          message: recording.priorityReason ?? 'Set by hand',
          child: StatusPill(
            label: recording.priority!.label,
            color: priorityColorFor(recording.priority!),
            outlined: true,
          ),
        ),
      if (suggestedRoute != null && onConfirmSuggestedRoute != null)
        _SuggestedRouteChip(
          action: suggestedRoute!,
          projectName: projectName,
          onConfirm: onConfirmSuggestedRoute!,
          onDismiss: onDismissSuggestedRoute,
        ),
      if (repeatCount >= RelatedLimits.repeatBadgeAt)
        // Saying something again is a signal about it, so this one is
        // coloured; the related count below is only a pointer.
        Tooltip(
          message:
              'Said $repeatCount times within '
              '${RelatedLimits.repeatWindow.inDays} days',
          child: StatusPill(
            label: '×$repeatCount',
            color: Console.amber,
            outlined: true,
          ),
        ),
      if (relatedCount > 0)
        Tooltip(
          message:
              '$relatedCount related capture${relatedCount == 1 ? '' : 's'}'
              ' — open the editor to see them',
          child: StatusPill(
            label: '≈ $relatedCount',
            color: Console.mutedSoft,
            outlined: true,
          ),
        ),
      if (agentJobs != null && agentJobHandles(recording).isNotEmpty)
        AgentRunPill(
          jobs: agentJobs!,
          handle: agentJobHandles(recording).first,
        ),
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 260),
        child: visual == null
            ? const SizedBox.shrink()
            : (isTranscribing && !isEnriching && processingTicker != null)
            // Only the `· mm:ss` suffix moves, so only this pill repaints; the
            // key stays on the base label so the switcher does not cross-fade
            // on every tick.
            ? ValueListenableBuilder<Duration>(
                key: ValueKey<String>(visual.label),
                valueListenable: processingTicker!,
                builder: (BuildContext _, Duration elapsed, Widget? _) =>
                    StatusPill(
                      label: '${visual.label} · ${formatDuration(elapsed)}',
                      color: visual.color,
                      pulse: visual.pulse,
                    ),
              )
            : StatusPill(
                key: ValueKey<String>(visual.label),
                label: visual.label,
                color: visual.color,
                pulse: visual.pulse,
              ),
      ),
    ];
    final bool hasPills = pillWidgets.isNotEmpty;
    final bool hasSuggestionChip =
        suggestedRoute != null && onConfirmSuggestedRoute != null;

    final Widget card = RecordingCardShell(
      borderColor: focused
          ? Console.accent
          : failed
          ? Console.red.withValues(alpha: .35)
          : reviewed
          ? Console.accent.withValues(alpha: .35)
          : Console.border,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          // The pills sit under the title, where they wrap to the card's
          // width, whenever the suggestion chip is among them: beside the
          // title a Wrap is laid out on one unbounded line, and the chip names
          // a project. Every other card keeps its layout.
          final bool isNarrow = constraints.maxWidth < 480 || hasSuggestionChip;
          final Widget actionButtons = Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (canCancel) ...<Widget>[
                _GhostButton(
                  icon: Icons.close_rounded,
                  label: 'CANCEL',
                  onTap: onCancelProcessing,
                  semanticLabel: 'Cancel processing',
                ),
                const SizedBox(width: 8),
              ],
              if (canRetry) ...<Widget>[
                if (failed &&
                    onConfigureModels != null &&
                    (recording.error?.toLowerCase().contains('not configured') ?? false)) ...<Widget>[
                  _GhostButton(
                    icon: Icons.tune,
                    label: 'SET UP MODEL',
                    onTap: onConfigureModels,
                    semanticLabel: 'Set up a model in the Models tab',
                  ),
                  const SizedBox(width: 8),
                ],
                _GhostButton(
                  icon: Icons.refresh_rounded,
                  label: 'RETRY',
                  onTap: onRetry,
                ),
                const SizedBox(width: 8),
              ],
              if (hasTranscript) ...<Widget>[
                _GhostButton(
                  icon: Icons.auto_awesome_outlined,
                  label: 'ENRICH',
                  onTap: isEnriching ? null : onEnrich,
                  semanticLabel: isEnriching
                      ? 'LLM enrichment in progress'
                      : 'Run LLM enrichment',
                ),
                const SizedBox(width: 8),
              ],
              // In-app playback is audio-only; text and image items have no
              // track at all.
              if (recording.type.isPlayableAudio) ...<Widget>[
                ConsoleIconButton(
                  icon: isPlaying
                      ? Icons.stop_rounded
                      : Icons.play_arrow_rounded,
                  onTap: onTogglePlay,
                  semanticLabel: isPlaying ? 'Stop playback' : 'Play recording',
                  active: isPlaying,
                  size: 30,
                  iconSize: 18,
                ),
                const SizedBox(width: 7),
              ]
              // Video and attached files open in the system's chosen app.
              else if (openable) ...<Widget>[
                ConsoleIconButton(
                  icon: recording.type == CaptureType.file
                      ? Icons.open_in_new_rounded
                      : Icons.play_arrow_rounded,
                  onTap: onOpen,
                  semanticLabel: recording.type == CaptureType.file
                      ? RecordingCard.openFileLabel
                      : RecordingCard.openVideoLabel,
                  size: 30,
                  iconSize: 18,
                ),
                const SizedBox(width: 7),
              ],
              if (canHandoff && !reviewed) ...<Widget>[
                ConsoleIconButton(
                  icon: Icons.smart_toy_outlined,
                  onTap: onHandoff,
                  semanticLabel: RecordingCard.handoffLabel,
                  size: 30,
                  iconSize: 17,
                ),
                const SizedBox(width: 7),
              ],
              if (canRoute && !reviewed) ...<Widget>[
                ConsoleIconButton(
                  icon: Icons.outbound_outlined,
                  onTap: onRoute,
                  semanticLabel: RecordingCard.routeLabel,
                  size: 30,
                  iconSize: 17,
                ),
                const SizedBox(width: 7),
              ],
              ConsoleIconButton(
                icon: Icons.edit_outlined,
                onTap: onEdit,
                semanticLabel: 'Edit title and text',
                size: 30,
                iconSize: 16,
              ),
              const SizedBox(width: 7),
              _ReviewToggle(
                reviewed: reviewed,
                busy: isMarkingDone,
                onTap: onToggleProcessed,
              ),
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  RecordingLeadingTile(
                    recording: recording,
                    failed: failed,
                    onOpen: openable ? onOpen : null,
                    semanticLabel: recording.type == CaptureType.file
                        ? RecordingCard.openFileLabel
                        : RecordingCard.openVideoLabel,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Flexible(
                              child: Text(
                                displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ConsoleText.cardTitle,
                              ),
                            ),
                            if (reviewed) ...<Widget>[
                              const SizedBox(width: 7),
                              Icon(
                                Icons.check_circle_outline_rounded,
                                size: 14,
                                color: Console.accent,
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          metaLineFor(recording, filename),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ConsoleText.cardMeta,
                        ),
                        if (isNarrow && hasPills) ...<Widget>[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: pillWidgets,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (!isNarrow && hasPills) ...<Widget>[
                    const SizedBox(width: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: pillWidgets,
                    ),
                  ],
                ],
              ),
          // The model's own output, and the second thing worth lifting out of
          // the app after the transcript itself: a summary is what gets pasted
          // into a standup note or a ticket. It copies in full even though the
          // card renders two lines of it — the same rule the transcript's copy
          // button already follows.
          if ((recording.summary ?? '').trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 9),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: Text(
                    recording.summary!.trim(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: ConsoleText.cardMeta.copyWith(
                      color: Console.textSoft,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                CopyButton(
                  text: recording.summary!.trim(),
                  tooltip: 'Copy summary',
                  semanticLabel: 'Copy summary to clipboard',
                  size: 26,
                  iconSize: 13,
                ),
              ],
            ),
          ],
          if (recording.tags.isNotEmpty) ...<Widget>[
            const SizedBox(height: 9),
            Wrap(
              spacing: 6,
              runSpacing: 5,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                for (final String tag in recording.tags) _TagLabel(tag: tag),
                CopyButton(
                  text: tagsClipboardText(recording.tags),
                  tooltip: 'Copy tags',
                  semanticLabel: 'Copy tags to clipboard',
                  size: 24,
                  iconSize: 12,
                ),
              ],
            ),
          ],
          if (recording.status == RecordingStatus.transcribing) ...<Widget>[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.all(Radius.circular(2)),
              child: LinearProgressIndicator(
                minHeight: 3,
                color: Console.accent,
                backgroundColor: Console.track,
              ),
            ),
          ],
          // Sits above the excerpt on purpose: it is a statement about the
          // text underneath it — the model is reading exactly that.
          if (isEnriching) ...<Widget>[
            const SizedBox(height: 12),
            _EnrichingStrip(),
          ],
          if (hasTranscript) ...<Widget>[
            _CardTranscriptSection(
              recording: recording,
              onOpenFocus: onOpenFocus,
            ),
          ],
          if (recording.error != null) ...<Widget>[
            const SizedBox(height: 10),
            Text(
              recording.error!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ConsoleText.micro.copyWith(color: Console.redSoft),
            ),
          ],
          // Where it went, which is the fact `isProcessedByUser` could never
          // carry on its own: the tick said the user was finished with the
          // item, and nothing said what they had done with it. Only the latest
          // delivery is shown — the card is not the audit trail.
          if (recording.routes.isNotEmpty) ...<Widget>[
            const SizedBox(height: 9),
            Row(
              children: <Widget>[
                Icon(
                  Icons.subdirectory_arrow_right_rounded,
                  size: 13,
                  color: Console.green,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    recording.routes.last.target,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ConsoleText.micro.copyWith(color: Console.green),
                  ),
                ),
                // Only a session this app started by name can be attached to;
                // a file or a Command brief has no terminal to open.
                if (recording.routes.last.session case final String session
                    when recording.routes.last.kind == RouteKind.agent &&
                        onAttachSession != null) ...<Widget>[
                  const SizedBox(width: 8),
                  InkWell(
                    key: ValueKey<String>('attach-${recording.id}'),
                    onTap: () => onAttachSession!(session),
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      child: Text(
                        'ATTACH',
                        style: ConsoleText.micro.copyWith(
                          color: Console.accent,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.1,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            // **One line, and a link out — never a fleet view.** Command has a
            // dashboard, it installs on the same phone, and rebuilding it here
            // is the overlap this whole integration exists to avoid.
            if (recording.routes.last.outcome case final RouteOutcome outcome)
              Builder(
                builder: (BuildContext context) {
                  // A Hermes task id is not a brief id: only a Command outcome
                  // has anywhere to open.
                  final bool canOpen =
                      onOpenOutcome != null &&
                      recording.routes.last.kind == RouteKind.command &&
                      (canOpenOutcome?.call(outcome) ?? true);
                  return Padding(
                    padding: const EdgeInsets.only(top: 5, left: 18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: InkWell(
                            onTap: canOpen
                                ? () => onOpenOutcome!(outcome)
                                : null,
                            borderRadius: BorderRadius.circular(6),
                            child: Text(
                              outcomeLineFor(
                                outcome,
                                kind: recording.routes.last.kind,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ConsoleText.micro.copyWith(
                                color: canOpen
                                    ? Console.accent
                                    : Console.mutedSoft,
                              ),
                            ),
                          ),
                        ),
                        if (onListenOutcome case final VoidCallback listen)
                          _OutcomeAction(
                            key: ValueKey<String>(
                              'listen-outcome-${recording.id}',
                            ),
                            label: 'LISTEN',
                            tooltip: 'Read the agent result aloud',
                            onTap: listen,
                          ),
                        if (onReplyOutcome case final VoidCallback reply)
                          _OutcomeAction(
                            key: ValueKey<String>(
                              'reply-outcome-${recording.id}',
                            ),
                            label: 'REPLY',
                            tooltip: 'Record a reply onto this capture',
                            onTap: reply,
                          ),
                      ],
                    ),
                    if (outcome.summary case final String summary)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: OutcomeSummaryLine(summary: summary),
                      ),
                      ],
                    ),
                  );
                },
              ),
          ],
          if (recording.artifacts.isNotEmpty) ...<Widget>[
            const SizedBox(height: 9),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                for (final AgentArtifact artifact in recording.artifacts)
                  InkWell(
                    onTap: () => onSelectArtifact?.call(artifact),
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Console.accent.withValues(alpha: .12),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Console.accent.withValues(alpha: .3),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            artifact.kind == AgentArtifactKind.resultNote
                                ? Icons.auto_awesome
                                : Icons.description_outlined,
                            size: 13,
                            color: Console.accent,
                          ),
                          const SizedBox(width: 5),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 180),
                            child: Text(
                              artifact.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Console.accent,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 11),
          if (constraints.maxWidth < 540)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                VerificationLine(
                  recording: recording,
                  costUsd: costUsd,
                ),
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    const Spacer(),
                    actionButtons,
                  ],
                ),
              ],
            )
          else
            Row(
              children: <Widget>[
                Expanded(
                  child: VerificationLine(
                    recording: recording,
                    costUsd: costUsd,
                  ),
                ),
                const SizedBox(width: 8),
                actionButtons,
              ],
            ),
        ],
      );
    },
  ),
);

    if (onOpenFocus == null) return card;
    // Opaque rather than deferToChild: the padding and the gaps between the
    // card's controls are part of "the note", and a tap that lands in one of
    // them has to open it too. The buttons inside still win, because hit
    // testing reaches them first.
    return Semantics(
      button: true,
      label: 'Open capture',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onOpenFocus,
        child: card,
      ),
    );
  }
}

/// What the enrichment pass is doing, while it does it: a label naming the four
/// fields it can fill, over a band of light sweeping the text below.
///
/// The label is what carries the meaning — the sweep alone would only say
/// "busy", and this stage is easy to mistake for the transcription that just
/// finished. Public through [RecordingCard.analyzingLabel] so a test cannot
/// drift from the string that is actually rendered.
class _EnrichingStrip extends StatelessWidget {
  const _EnrichingStrip();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(Icons.auto_awesome_outlined, size: 12, color: Console.accent),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                RecordingCard.analyzingLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ConsoleText.micro.copyWith(color: Console.accent),
              ),
            ),
          ],
        ),
        const SizedBox(height: 7),
        ScanLine(),
      ],
    );
  }
}

/// Outlined text button used for the one recovery action a card can offer.
class _GhostButton extends StatelessWidget {
  const _GhostButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.semanticLabel,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: semanticLabel,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Console.borderStrong),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                icon,
                size: 12,
                color: onTap == null ? Console.dim : Console.text,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: ConsoleText.chip.copyWith(
                  color: onTap == null ? Console.dim : Console.text,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The model's one-tap proposal for where this capture goes next.
///
/// It names the destination and the project, and carries the model's reason as
/// a tooltip. The label is the same words as the control it stands in for, so
/// the user knows what the tap will do before doing it. Not `const`: it paints
/// palette colours.
class _SuggestedRouteChip extends StatelessWidget {
  _SuggestedRouteChip({
    required this.action,
    required this.projectName,
    required this.onConfirm,
    required this.onDismiss,
  });

  final SuggestedRouteAction action;
  final String? projectName;
  final VoidCallback onConfirm;
  final VoidCallback? onDismiss;

  /// What the tap will do, in the words of the control it stands in for.
  String get label {
    final String verb = switch (action.kind) {
      SuggestedRouteKind.command when action.delivers == RouteKind.hermes =>
        'SEND TO HERMES',
      SuggestedRouteKind.command => 'SEND TO COMMAND',
      SuggestedRouteKind.file => 'SEND TO INBOX',
      SuggestedRouteKind.agent when action.ruleId != null =>
        'SWITCHBOARD → ${(action.agentLabel ?? 'AGENT').toUpperCase()} '
            '(${action.ruleId})',
      SuggestedRouteKind.agent =>
        'HAND OFF TO ${(action.agentLabel ?? 'AGENT').toUpperCase()}',
      SuggestedRouteKind.none => '',
    };
    return projectName == null ? verb : '$verb \u00b7 $projectName';
  }

  @override
  Widget build(BuildContext context) {
    final Widget body = Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: InkWell(
        onTap: onConfirm,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: EdgeInsets.fromLTRB(10, 5, onDismiss == null ? 10 : 6, 5),
          decoration: BoxDecoration(
            color: Console.accent.withValues(alpha: .1),
            border: Border.all(color: Console.accent.withValues(alpha: .55)),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.outbound_outlined, size: 12, color: Console.accent),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ConsoleText.pill.copyWith(color: Console.accent),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final String? reason = action.reason;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Flexible(
          child: reason == null
              ? body
              : Tooltip(message: reason, child: body),
        ),
        if (onDismiss != null)
          Semantics(
            button: true,
            label: RecordingCard.dismissSuggestionLabel,
            excludeSemantics: true,
            child: Tooltip(
              message: RecordingCard.dismissSuggestionLabel,
              child: InkWell(
                onTap: onDismiss,
                borderRadius: BorderRadius.circular(999),
                // A 32 px target around a 13 px glyph: small to look at, not
                // to hit.
                child: SizedBox(
                  width: 32,
                  height: 32,
                  child: Icon(
                    Icons.close_rounded,
                    size: 13,
                    color: Console.mutedSoft,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The done flag. Deliberately the last control on the row and the only one
/// that is never gated on status: completion is a user-owned axis, independent
/// of whatever the processing pipeline is doing to the item.
class _ReviewToggle extends StatelessWidget {
  const _ReviewToggle({
    required this.reviewed,
    required this.busy,
    required this.onTap,
  });

  final bool reviewed;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      checked: reviewed,
      label: busy
          ? 'Moving capture to Done'
          : reviewed
          ? 'Mark as not done'
          : 'Mark as done',
      child: InkResponse(
        onTap: busy
            ? null
            : () {
                if (!reviewed) {
                  HapticFeedback.mediumImpact();
                }
                onTap();
              },
        radius: 22,
        child: DoneBurstAnimation(
          reviewed: reviewed,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 320),
            transitionBuilder: (Widget child, Animation<double> animation) {
              return ScaleTransition(
                scale: CurvedAnimation(
                  parent: animation,
                  curve: Curves.easeOutBack,
                ),
                child: FadeTransition(opacity: animation, child: child),
              );
            },
            child: busy
                ? SizedBox.square(
                    key: const ValueKey<String>('marking-done'),
                    dimension: 28,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Console.green,
                      backgroundColor: Console.green.withValues(alpha: .16),
                    ),
                  )
                : Icon(
                    reviewed
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    key: ValueKey<bool>(reviewed),
                    color: reviewed ? Console.green : Console.dimText,
                    size: 39,
                  ),
          ),
        ),
      ),
    );
  }
}

/// One tag, as the card shows it. There is only one kind: a tag proposed by
/// enrichment and a tag typed by hand are the same object, so they render the
/// same way. Two colours here used to mean two owners, which made the reader
/// answer "who typed this?" before they could read the word.
class _TagLabel extends StatelessWidget {
  const _TagLabel({required this.tag});

  final String tag;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Console.accent.withValues(alpha: .07),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Console.accent.withValues(alpha: .22)),
      ),
      child: Text(
        '#$tag',
        style: ConsoleText.micro.copyWith(color: Console.accent),
      ),
    );
  }
}

class _StatusVisual {
  const _StatusVisual(this.label, this.color, {this.pulse = false});
  final String label;
  final Color color;
  final bool pulse;
}

/// Null for the resting state, which draws no badge at all — see the card.
_StatusVisual? _statusVisual(Recording recording) => switch (recording.status) {
  // Persisted but not yet handed to a processor — the design calls it RAW.
  RecordingStatus.saved => _StatusVisual('RAW', Console.muted),
  RecordingStatus.pendingTranscription => _StatusVisual(
    'QUEUED',
    Console.amber,
  ),
  RecordingStatus.transcribing => _StatusVisual(
    recording.type == CaptureType.image ? 'EXTRACTING' : 'TRANSCRIBING',
    Console.accent,
    pulse: true,
  ),
  RecordingStatus.completed => null,
  RecordingStatus.failed => _StatusVisual('FAILED', Console.red),
};

/// Renders the transcript excerpt on the card, supporting inline expand/collapse
/// and a focus view modal for reading longer captures.
class _CardTranscriptSection extends StatefulWidget {
  const _CardTranscriptSection({
    required this.recording,
    required this.onOpenFocus,
  });

  final Recording recording;

  /// Same callback the whole card body carries. The button stays even though
  /// the body is tappable now: it is the one affordance that *says* a focus
  /// view exists, and it sits next to the expand chevron it is contrasted with.
  final VoidCallback? onOpenFocus;

  @override
  State<_CardTranscriptSection> createState() => _CardTranscriptSectionState();
}

class _CardTranscriptSectionState extends State<_CardTranscriptSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final String raw = widget.recording.displayText.trim();
    // Markers off, markup not rendered: see `markdownPreviewText`. The copy
    // button below still carries the *source*, because what gets pasted into
    // an editor should keep its formatting.
    final String transcript = markdownPreviewText(raw);
    final bool isLong = raw.length > 120 || raw.contains('\n');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const SizedBox(height: 11),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: AnimatedSize(
                duration: const Duration(milliseconds: 200),
                alignment: Alignment.topLeft,
                child: Text(
                  transcript,
                  maxLines: _expanded ? null : 3,
                  overflow: _expanded
                      ? TextOverflow.clip
                      : TextOverflow.ellipsis,
                  style: ConsoleText.body,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (isLong) ...<Widget>[
                  ConsoleIconButton(
                    icon: _expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    onTap: () => setState(() => _expanded = !_expanded),
                    semanticLabel: _expanded ? 'Collapse text' : 'Expand text',
                    size: 34,
                    iconSize: 18,
                  ),
                  const SizedBox(width: 4),
                  if (widget.onOpenFocus != null) ...<Widget>[
                    ConsoleIconButton(
                      icon: Icons.open_in_full_rounded,
                      onTap: widget.onOpenFocus!,
                      semanticLabel: 'Focus view',
                      size: 34,
                      iconSize: 16,
                    ),
                    const SizedBox(width: 4),
                  ],
                ],
                CopyButton(
                  text: raw,
                  tooltip: 'Copy text',
                  semanticLabel: 'Copy text to clipboard',
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

/// One of the outcome line's text actions, drawn like `ATTACH`.
class _OutcomeAction extends StatelessWidget {
  // Not `const`: it paints a palette colour (see the theme rule in CLAUDE.md).
  _OutcomeAction({
    super.key,
    required this.label,
    required this.tooltip,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Text(
              label,
              style: ConsoleText.micro.copyWith(
                color: Console.accent,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.1,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
