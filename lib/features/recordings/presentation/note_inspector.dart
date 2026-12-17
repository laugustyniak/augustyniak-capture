import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../domain/recording.dart';

/// One move on a capture, described once and drawn three ways: as a button in
/// the medium-width action row, as a row of the desktop inspector's list and
/// as a row of the phone's actions sheet (#551). Each carries the callback the
/// panel built from the controller; nothing here knows what it does.
class NoteAction {
  const NoteAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.listLabel,
    this.semanticLabel,
    this.primary = false,
    this.copyText,
  });

  final IconData icon;

  /// The short form, for the medium-width row of buttons.
  final String label;

  /// The spelled-out form a full-width list row has room for ("Copy note"
  /// where the button says "Copy"). Falls back to [label].
  final String? listLabel;

  /// Null draws the action disabled (enrichment already running).
  final VoidCallback? onPressed;
  final String? semanticLabel;

  /// The action the capture is waiting on (Retry after a failure, otherwise
  /// Enrich), drawn in the accent.
  final bool primary;

  /// Set on Copy: the row copies this and answers `Copied` itself instead of
  /// running [onPressed], and the phone sheet stays open to show it.
  final String? copyText;
}

/// Where one step of the capture's life stands.
enum NoteStepState { done, active, failed, todo }

/// One step of the PROGRESS stepper: Saved, then processing, then Done.
class NoteStep {
  const NoteStep(this.label, this.detail, this.state);

  final String label;
  final String detail;
  final NoteStepState state;
}

/// The three steps, read from the capture and nothing else, so the stepper can
/// never claim a state the row does not hold. The middle step names what the
/// pipeline is doing now rather than always saying "Enriched": a queued or
/// failed capture says so.
List<NoteStep> noteStepsFor(Recording recording, {required bool enriching}) {
  final String size = formatBytes(recording.totalSizeBytes) ?? '';
  final NoteStep saved = NoteStep(
    'Saved',
    <String>[
      formatDateTime(recording.createdAt),
      if (size.isNotEmpty) size,
      'verified',
    ].join(' · '),
    NoteStepState.done,
  );

  final NoteStep processed;
  if (enriching) {
    processed = const NoteStep(
      'Enriching',
      'Title, summary and tags on the way',
      NoteStepState.active,
    );
  } else {
    processed = switch (recording.status) {
      RecordingStatus.saved => const NoteStep(
        'Not processed',
        'No text yet',
        NoteStepState.todo,
      ),
      RecordingStatus.pendingTranscription => const NoteStep(
        'Queued',
        'Waiting for the processor',
        NoteStepState.active,
      ),
      RecordingStatus.transcribing => const NoteStep(
        'Transcribing',
        'Turning the source into text',
        NoteStepState.active,
      ),
      RecordingStatus.failed => const NoteStep(
        'Failed',
        'The recording is kept; retry when ready',
        NoteStepState.failed,
      ),
      RecordingStatus.completed =>
        recording.category == null
            ? NoteStep('Transcribed', _wordsLine(recording), NoteStepState.done)
            : NoteStep(
                'Enriched',
                _enrichedLine(recording),
                NoteStepState.done,
              ),
    };
  }

  final NoteStep done = recording.isProcessedByUser
      ? const NoteStep('Done', 'Off the desk', NoteStepState.done)
      : const NoteStep('Done', 'Waiting for you', NoteStepState.todo);
  return <NoteStep>[saved, processed, done];
}

String _wordsLine(Recording recording) {
  final int words = (recording.transcript ?? '')
      .split(RegExp(r'\s+'))
      .where((String s) => s.isNotEmpty)
      .length;
  return '$words ${words == 1 ? 'word' : 'words'}';
}

String _enrichedLine(Recording recording) {
  final List<String> parts = <String>[
    if ((recording.title ?? '').trim().isNotEmpty) 'title',
    if ((recording.summary ?? '').trim().isNotEmpty) 'summary',
    if (recording.tags.isNotEmpty) 'tags',
  ];
  if (parts.isEmpty) return 'Category set';
  final String joined = parts.length == 1
      ? parts.single
      : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
  return '${joined[0].toUpperCase()}${joined.substring(1)} ready';
}

/// The step's dot: filled when done, ringed while active or still to come,
/// red on a failure.
class _StepDot extends StatelessWidget {
  _StepDot({required this.state, this.size = 12});

  final NoteStepState state;
  final double size;

  @override
  Widget build(BuildContext context) {
    final Color ring = switch (state) {
      NoteStepState.failed => Console.red,
      NoteStepState.todo => Console.borderStrong,
      _ => Console.accent,
    };
    final bool filled =
        state == NoteStepState.done || state == NoteStepState.failed;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: filled ? ring : Colors.transparent,
        border: Border.all(color: ring, width: 2),
      ),
    );
  }
}

/// The desktop inspector's PROGRESS card: the steps top to bottom, then the
/// one button the capture is waiting on.
class NoteProgressCard extends StatelessWidget {
  NoteProgressCard({
    super.key,
    required this.steps,
    required this.reviewed,
    required this.onToggleProcessed,
  });

  final List<NoteStep> steps;
  final bool reviewed;

  /// Null while a Mark done is already being written.
  final VoidCallback? onToggleProcessed;

  static const Key cardKey = Key('note-progress-card');

  @override
  Widget build(BuildContext context) {
    return Container(
      key: cardKey,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Console.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Console.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            'Progress',
            style: ConsoleText.body.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: Console.text,
            ),
          ),
          const SizedBox(height: 14),
          for (final NoteStep step in steps)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: _StepDot(state: step.state),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          step.label,
                          style: ConsoleText.body.copyWith(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: step.state == NoteStepState.failed
                                ? Console.red
                                : Console.text,
                          ),
                        ),
                        Text(
                          step.detail,
                          style: ConsoleText.body.copyWith(
                            fontSize: 13,
                            color: Console.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 2),
          NoteDoneButton(
            reviewed: reviewed,
            onPressed: onToggleProcessed,
            height: 44,
          ),
        ],
      ),
    );
  }
}

/// Mark done in the accent, or Reopen outlined once the capture is off the
/// desk. Semantics keep the labels the rest of the app and its tests use.
class NoteDoneButton extends StatelessWidget {
  NoteDoneButton({
    super.key,
    required this.reviewed,
    required this.onPressed,
    this.height = 48,
    this.horizontalPadding = 16,
  });

  final bool reviewed;
  final VoidCallback? onPressed;
  final double height;

  /// Narrower on the phone bar, where it shares 360 px with three others.
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    final ButtonStyle style = TextButton.styleFrom(
      foregroundColor: reviewed ? Console.text : Console.ink,
      backgroundColor: reviewed ? Colors.transparent : Console.accent,
      disabledForegroundColor: Console.muted,
      disabledBackgroundColor: Console.surfaceRaised,
      minimumSize: Size(0, height),
      padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
      textStyle: ConsoleText.body.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w600,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: reviewed ? BorderSide(color: Console.border) : BorderSide.none,
      ),
    );
    return Semantics(
      label: reviewed ? 'Reopen capture' : 'Mark reviewed',
      button: true,
      excludeSemantics: true,
      enabled: onPressed != null,
      onTap: onPressed,
      child: TextButton.icon(
        onPressed: onPressed,
        style: style,
        icon: Icon(
          reviewed ? Icons.undo_rounded : Icons.check_rounded,
          size: 18,
        ),
        // Shrinks rather than wraps or clips when the phone bar is crowded.
        label: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(reviewed ? 'Reopen' : 'Mark done'),
        ),
      ),
    );
  }
}

/// The phone's PROGRESS line: three dots joined by short rules, one word each.
class NoteProgressStrip extends StatelessWidget {
  NoteProgressStrip({super.key, required this.steps});

  final List<NoteStep> steps;

  static const Key stripKey = Key('note-progress-strip');

  @override
  Widget build(BuildContext context) {
    final List<Widget> children = <Widget>[];
    for (int i = 0; i < steps.length; i++) {
      final NoteStep step = steps[i];
      if (i > 0) {
        final bool reached = step.state != NoteStepState.todo;
        children.add(
          Expanded(
            child: Container(
              height: 2,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: reached
                    ? Console.accent.withValues(alpha: 0.5)
                    : Console.border,
                borderRadius: BorderRadius.circular(1),
              ),
            ),
          ),
        );
      }
      children.add(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _StepDot(state: step.state, size: 10),
            const SizedBox(width: 6),
            Text(
              step.label,
              style: ConsoleText.body.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: step.state == NoteStepState.failed
                    ? Console.red
                    : step.state == NoteStepState.todo
                    ? Console.muted
                    : Console.text,
              ),
            ),
          ],
        ),
      );
    }
    return Semantics(
      label:
          'Progress: ${steps.map((NoteStep s) => '${s.label} ${s.state.name}').join(', ')}',
      excludeSemantics: true,
      child: Container(
        key: stripKey,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Console.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Console.border),
        ),
        child: Row(children: children),
      ),
    );
  }
}

/// The ACTIONS list: one full-width row per action, icon then label. Used by
/// the desktop inspector and by the phone's sheet, where [onAfterTap] closes
/// the sheet before the action runs.
class NoteActionList extends StatelessWidget {
  NoteActionList({
    super.key,
    required this.actions,
    this.rowHeight = 40,
    this.fontSize = 14,
    this.onAfterTap,
  });

  final List<NoteAction> actions;
  final double rowHeight;
  final double fontSize;
  final VoidCallback? onAfterTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final NoteAction action in actions)
          action.copyText != null
              ? _CopyRow(
                  action: action,
                  rowHeight: rowHeight,
                  fontSize: fontSize,
                )
              : _ActionRow(
                  icon: action.icon,
                  label: action.listLabel ?? action.label,
                  semanticLabel: action.semanticLabel,
                  primary: action.primary,
                  rowHeight: rowHeight,
                  fontSize: fontSize,
                  onPressed: action.onPressed == null
                      ? null
                      : () {
                          onAfterTap?.call();
                          action.onPressed!();
                        },
                ),
      ],
    );
  }
}

class _ActionRow extends StatelessWidget {
  _ActionRow({
    required this.icon,
    required this.label,
    required this.onPressed,
    required this.rowHeight,
    required this.fontSize,
    this.semanticLabel,
    this.primary = false,
  });

  final IconData icon;
  final String label;
  final String? semanticLabel;
  final VoidCallback? onPressed;
  final bool primary;
  final double rowHeight;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final Color color = onPressed == null
        ? Console.muted
        : primary
        ? Console.accent
        : Console.text;
    return Semantics(
      label: semanticLabel ?? label,
      button: true,
      enabled: onPressed != null,
      excludeSemantics: true,
      onTap: onPressed,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: rowHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: <Widget>[
                Icon(icon, size: fontSize + 3, color: color),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ConsoleText.body.copyWith(
                      fontSize: fontSize,
                      fontWeight: primary ? FontWeight.w600 : FontWeight.w400,
                      color: color,
                    ),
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

/// Copy, answering with `Copied` for a moment like the panel's Copy button.
class _CopyRow extends StatefulWidget {
  _CopyRow({
    required this.action,
    required this.rowHeight,
    required this.fontSize,
  });

  final NoteAction action;
  final double rowHeight;
  final double fontSize;

  @override
  State<_CopyRow> createState() => _CopyRowState();
}

class _CopyRowState extends State<_CopyRow> {
  bool _copied = false;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.action.copyText!));
    if (!mounted) return;
    setState(() => _copied = true);
    _reset?.cancel();
    _reset = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return _ActionRow(
      icon: _copied ? Icons.check_rounded : widget.action.icon,
      label: _copied
          ? 'Copied'
          : widget.action.listLabel ?? widget.action.label,
      semanticLabel: widget.action.semanticLabel,
      rowHeight: widget.rowHeight,
      fontSize: widget.fontSize,
      onPressed: _copy,
    );
  }
}

/// The phone's actions sheet: the same list the desktop inspector shows, at a
/// touch size, and the file facts in one line under it.
Future<void> showNoteActionsSheet(
  BuildContext context, {
  required List<NoteAction> actions,
  required String factsLine,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Console.surface,
    barrierColor: Console.scrim,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (BuildContext sheetContext) => SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.85,
        ),
        child: SingleChildScrollView(
          key: NoteActionsSheet.sheetKey,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
          child: NoteActionsSheet(
            actions: actions,
            factsLine: factsLine,
            onClose: () => Navigator.of(sheetContext).pop(),
          ),
        ),
      ),
    ),
  );
}

class NoteActionsSheet extends StatelessWidget {
  NoteActionsSheet({
    super.key,
    required this.actions,
    required this.factsLine,
    required this.onClose,
  });

  final List<NoteAction> actions;
  final String factsLine;
  final VoidCallback onClose;

  static const Key sheetKey = Key('note-actions-sheet');

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Center(
          child: Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Console.border,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Actions',
                style: ConsoleText.body.copyWith(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: Console.text,
                ),
              ),
            ),
            ConsoleIconButton(
              icon: Icons.close_rounded,
              onTap: onClose,
              semanticLabel: 'Close actions',
              size: 44,
              iconSize: 20,
            ),
          ],
        ),
        NoteActionList(
          actions: actions,
          rowHeight: 48,
          fontSize: 16,
          onAfterTap: onClose,
        ),
        Container(
          height: 1,
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          color: Console.border,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
          child: Text(
            factsLine,
            style: ConsoleText.body.copyWith(
              fontSize: 13,
              height: 1.5,
              color: Console.muted,
            ),
          ),
        ),
      ],
    );
  }
}
