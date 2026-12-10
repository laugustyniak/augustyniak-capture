// `ValueListenable` lives in foundation; material re-exports only a subset.
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../../projects/domain/project.dart';
import '../../settings/domain/audio_config.dart';
import '../../transcription/domain/live_transcription.dart';
import '../../transcription/domain/transcription_limits.dart';
import '../domain/recording.dart';
import 'capture_draft_controller.dart';
import 'capture_draft_panel.dart';
import 'card_parts.dart';
import 'processing_hero.dart';
import 'recordings_controller.dart';

/// The capture screen, shown in place of the Queue while the mic is live.
///
/// It exists because a recording in progress is the one moment where the user
/// needs to know exactly what the app is doing with their audio: the format it
/// is being written in, how far the pipeline has got, and — the line at the
/// bottom — that stopping saves the file no matter what happens afterwards.
///
/// `SAVE` keeps the whole width and the accent colour; `DISCARD` is a narrow
/// outline beside it and asks for confirmation first. The asymmetry is the
/// design: throwing a take away is the only irreversible thing this screen can
/// do, so it must be reachable — a mistimed start otherwise leaves rubbish that
/// can only be cleaned up after it has been transcribed — but it must never be
/// the button a thumb finds by accident while reaching for stop.
class RecordingView extends StatelessWidget {
  const RecordingView({
    super.key,
    required this.controller,
    this.projects = const <Project>[],
    this.draft,
  });

  /// Notes, links and files the user adds beside the take. Null hides the
  /// panel, so a host that wires no draft keeps the screen it had.
  final CaptureDraftController? draft;

  /// Public so the confirmation test asserts on the string that is rendered.
  static const String discardLabel = 'Discard recording without saving';

  final RecordingsController controller;

  /// The capture this recording will be appended to, or null when it will
  /// stand on its own. Resolved from the controller rather than passed in, so
  /// the screen cannot claim a target the pipeline is not using.
  Recording? get appendTarget {
    final String? id = controller.appendTargetId;
    if (id == null) return null;
    for (final Recording item in controller.recordings) {
      if (item.id == id) return item;
    }
    return null;
  }

  /// Confirmed because it is unrecoverable: the partial `.m4a` is deleted and
  /// was never indexed, so unlike every other file in this app there is no
  /// orphan sweep that could bring it back.
  Future<void> _confirmDiscard(BuildContext context) async {
    final bool confirmed = await confirmDestructive(
      context,
      title: 'Discard this recording?',
      message:
          'The audio recorded so far is deleted and nothing is written to '
          'the queue. This cannot be undone. Notes and files added to the '
          'capture stay in the draft.',
      confirmLabel: 'DISCARD',
    );
    if (confirmed) await controller.discardRecording();
  }

  /// Offered as a row of chips so the capture can be re-filed while it runs.
  /// Empty by default — and then the picker is not drawn at all, so an install
  /// with no projects keeps the screen it had.
  final List<Project> projects;

  @override
  Widget build(BuildContext context) {
    final AudioConfig audio = controller.audioConfig;
    final bool paused = controller.isRecordingPaused;
    final double sceneHeight = (MediaQuery.sizeOf(context).height * 0.32).clamp(
      220.0,
      320.0,
    );
    // Read once: a getter cannot be promoted, and this is used twice below.
    final Recording? target = appendTarget;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Expanded(
                  child: Text(
                    // Named through `displayNameFor` so this screen and the
                    // row it is adding to can never disagree about what the
                    // capture is called.
                    target == null
                        ? 'AUGUSTYNIAK CAPTURE'
                        : 'ADDING TO ${displayNameFor(target).toUpperCase()}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ConsoleText.eyebrow,
                  ),
                ),
                const SizedBox(width: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: (paused ? Console.amber : Console.red).withValues(
                      alpha: .1,
                    ),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: (paused ? Console.amber : Console.red).withValues(
                        alpha: .35,
                      ),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (paused)
                        Icon(
                          Icons.pause_rounded,
                          color: Console.amber,
                          size: 12,
                        )
                      else
                        PulseDot(color: Console.red, size: 7),
                      const SizedBox(width: 7),
                      Text(
                        paused ? 'PAUSED' : 'REC',
                        style: ConsoleText.pill.copyWith(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: paused ? Console.amber : Console.red,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _ElapsedReadout(controller: controller, audio: audio),
                      const SizedBox(height: 26),
                      // Shrinks once something is added beside the take, so
                      // on a phone the draft is on screen rather than below
                      // the animation.
                      ListenableBuilder(
                        listenable: draft ?? controller,
                        builder: (BuildContext context, _) => ProcessingScene(
                          height: (draft?.items.isNotEmpty ?? false)
                              ? 150
                              : sceneHeight,
                          paused: paused,
                          semanticsLabel: paused
                              ? 'Recording paused'
                              : 'Recording in progress',
                        ),
                      ),
                      const SizedBox(height: 16),
                      _LevelMeter(level: controller.levelTicker),
                      _LiveTranscriptPanel(ticker: controller.liveTicker),
                      // Not on an append take: that branch of SAVE attaches
                      // only the new audio, so the panel would promise what
                      // the pipeline does not do.
                      if ((target == null ? draft : null)
                          case final CaptureDraftController draft)
                        Padding(
                          padding: const EdgeInsets.only(top: 18),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 560),
                            child: CaptureDraftPanel(
                              draft: draft,
                              picker: controller.mediaPicker,
                            ),
                          ),
                        ),
                      const SizedBox(height: 26),
                      _PipelineChecklist(
                        paused: paused,
                        live: controller.liveTicker.value != null,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (controller.error != null) ...<Widget>[
              ErrorBanner(message: controller.error!),
              const SizedBox(height: 14),
            ],
            OutlinedButton.icon(
              onPressed: controller.isBusy
                  ? null
                  : controller.toggleRecordingPause,
              icon: Icon(
                paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
              ),
              label: Text(paused ? 'RESUME' : 'PAUSE'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                foregroundColor: Console.text,
                side: BorderSide(color: Console.borderStrong),
              ),
            ),
            const SizedBox(height: 14),
            if (projects.isNotEmpty) ...<Widget>[
              _ProjectPicker(controller: controller, projects: projects),
              const SizedBox(height: 14),
            ],
            Text(
              'saving is the only way out that keeps the audio — a processing '
              'failure never deletes it, only DISCARD does',
              textAlign: TextAlign.center,
              style: ConsoleText.micro,
            ),
            const SizedBox(height: 14),
            Row(
              children: <Widget>[
                _DiscardButton(
                  onTap: () => _confirmDiscard(context),
                  busy: controller.isBusy,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _SaveButton(
                    onTap: controller.stopRecording,
                    busy: controller.isBusy,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Running time plus the exact format being written. Subscribes to the ticker
/// on its own so four repaints a second never reach the rest of the screen.
class _ElapsedReadout extends StatelessWidget {
  const _ElapsedReadout({required this.controller, required this.audio});

  final RecordingsController controller;
  final AudioConfig audio;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Duration>(
      valueListenable: controller.elapsedTicker,
      builder: (BuildContext context, Duration elapsed, Widget? child) {
        // A live take is written as PCM, not AAC: say so, and drop the AAC
        // size estimate that would not describe the file.
        final bool live = controller.liveTicker.value != null;
        // Bytes so far, from the configured bitrate — marked `~` because it is
        // the encoder's target, not a measurement of the file on disk.
        final int approximateBytes =
            (audio.bitRate / 8 * elapsed.inMilliseconds / 1000).round();
        final String? size = formatBytes(approximateBytes);

        return Column(
          children: <Widget>[
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: <Widget>[
                Text(
                  formatDuration(elapsed),
                  style: TextStyle(
                    fontFamily: ConsoleFont.mono,
                    fontSize: 52,
                    height: 1,
                    fontWeight: FontWeight.w700,
                    color: Console.text,
                  ),
                ),
                Text(
                  '.${(elapsed.inMilliseconds ~/ 100) % 10}',
                  style: TextStyle(
                    fontFamily: ConsoleFont.mono,
                    fontSize: 28,
                    height: 1,
                    fontWeight: FontWeight.w700,
                    color: Console.dim,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              <String>[
                if (live) ...<String>['WAV PCM', 'mono', 'live dictation'] else ...<String>[
                  'AAC-LC',
                  '${(audio.sampleRate / 1000).toStringAsFixed(audio.sampleRate % 1000 == 0 ? 0 : 1)} kHz',
                  audio.isMono ? 'mono' : 'stereo',
                  '${audio.bitRate ~/ 1000} kbps',
                  if (size != null) '~$size',
                ],
              ].join(' · '),
              style: ConsoleText.cardMeta.copyWith(fontWeight: FontWeight.w500),
            ),
            if (controller.recordingLimit != null) ...<Widget>[
              const SizedBox(height: 16),
              _LimitReadout(
                limit: controller.recordingLimit!,
                elapsed: elapsed,
              ),
            ],
          ],
        );
      },
    );
  }
}

/// The remaining time before the capture saves itself, and the reason there is
/// a ceiling at all.
///
/// Shown only where one applies — that is, where the audio cannot be split
/// before it is sent, so the whole file has to survive a single request. On a
/// platform that splits, this is absent rather than reading "unlimited": a line
/// that never changes is a line people stop seeing.
///
/// The point of drawing it is that the automatic save must never be a surprise.
/// The failure it replaces was worse than an interrupted recording — it was a
/// twenty-minute dictation coming back as nine minutes of text, with nothing
/// anywhere saying so.
class _LimitReadout extends StatelessWidget {
  const _LimitReadout({required this.limit, required this.elapsed});

  final TranscriptionCeiling limit;
  final Duration elapsed;

  /// When the pill turns amber. A minute is enough to finish the sentence and
  /// stop deliberately, which is the only reason to show a countdown at all.
  static const Duration _warnAt = Duration(minutes: 1);

  @override
  Widget build(BuildContext context) {
    final Duration left = limit.limit - elapsed;
    final Duration remaining = left.isNegative ? Duration.zero : left;
    final bool near = remaining <= _warnAt;
    final Color color = near ? Console.amber : Console.mutedSoft;

    return Column(
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: color.withValues(alpha: near ? .12 : .06),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: color.withValues(alpha: near ? .45 : .25),
            ),
          ),
          child: Text(
            '${_format(remaining)} LEFT · MAX ${_format(limit.limit)}',
            style: ConsoleText.pill.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'saves automatically at the limit — ${limit.reason}',
          textAlign: TextAlign.center,
          style: ConsoleText.micro,
        ),
      ],
    );
  }

  /// `08:00`, `52:00`, `1:44:00`.
  ///
  /// Not [formatDuration]: that one folds hours away with `remainder(60)`,
  /// which is right for a running capture clock and wrong for a ceiling — a low
  /// bitrate puts the 25 MB limit past an hour, and `1:44:00` would have been
  /// drawn as `44:00`.
  static String _format(Duration duration) {
    final String minutes = duration.inMinutes
        .remainder(60)
        .toString()
        .padLeft(2, '0');
    final String seconds = duration.inSeconds
        .remainder(60)
        .toString()
        .padLeft(2, '0');
    if (duration.inHours > 0) return '${duration.inHours}:$minutes:$seconds';
    return '$minutes:$seconds';
  }
}

/// Scrolling input-level meter. Keeps its own short history of the level
/// notifier so the bars read as a moving signal rather than one jumping value.
class _LevelMeter extends StatefulWidget {
  const _LevelMeter({required this.level});

  final ValueListenable<double> level;

  @override
  State<_LevelMeter> createState() => _LevelMeterState();
}

class _LevelMeterState extends State<_LevelMeter> {
  static const int _barCount = 33;

  /// Fixed length on purpose: [build] indexes every slot, so the meter's shape
  /// must never depend on how many samples have arrived yet. The window is
  /// therefore shifted in place — `removeAt`/`add` both throw on a list built
  /// this way, which is how the meter once shipped dead: a fake recorder
  /// reports no amplitude at all, so nothing but a real microphone reaches the
  /// listener that would have raised it.
  final List<double> _history = List<double>.filled(_barCount, 0);

  @override
  void initState() {
    super.initState();
    widget.level.addListener(_onLevel);
  }

  @override
  void dispose() {
    widget.level.removeListener(_onLevel);
    super.dispose();
  }

  void _onLevel() {
    if (!mounted) return;
    setState(() {
      // Drop the oldest sample and append the newest without resizing: every
      // slot moves one place left, and the freed last slot takes the new value.
      _history.setRange(0, _barCount - 1, _history, 1);
      _history[_barCount - 1] = widget.level.value;
    });
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 36,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: List<Widget>.generate(_barCount, (int index) {
          final double level = _history[index];
          // Newest sample on the right; anything still at the resting height
          // is drawn in the dim track colour, like the design's tail.
          final double height = 6 + level * 28;
          return Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2.5),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                height: height,
                decoration: BoxDecoration(
                  color: level <= 0 ? Console.track : Console.accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }
}

/// The live transcript under the meter: text the provider has committed in the
/// normal colour, its current guess greyed, and — when the session died — one
/// line saying the take is still being recorded and will be transcribed after
/// stop. Absent for a take that is not live.
class _LiveTranscriptPanel extends StatelessWidget {
  _LiveTranscriptPanel({required this.ticker});

  final ValueListenable<LiveTranscript?> ticker;

  /// Public text of the failed state, asserted by the widget test.
  static const String failedLabel = 'live off: will transcribe after stop';

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<LiveTranscript?>(
      valueListenable: ticker,
      builder: (BuildContext context, LiveTranscript? live, Widget? child) {
        if (live == null) return const SizedBox.shrink();
        final TextStyle base = ConsoleText.cardMeta.copyWith(
          fontSize: 14,
          height: 1.4,
          color: Console.text,
        );
        final bool empty = live.committed.isEmpty && live.partial.isEmpty;
        return Padding(
          padding: const EdgeInsets.only(top: 16),
          child: ConsoleCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (live.failed) ...<Widget>[
                  Text(
                    failedLabel,
                    style: ConsoleText.micro.copyWith(color: Console.amber),
                  ),
                  if (!empty) const SizedBox(height: 8),
                ],
                if (empty && !live.failed)
                  Text('listening…', style: ConsoleText.micro)
                else if (!empty)
                  // Bounded, and anchored at the end: a long take must not push
                  // the controls off screen, and what the user wants to see is
                  // the words just spoken.
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * 0.25,
                    ),
                    child: SingleChildScrollView(
                      key: const ValueKey<String>('live-transcript'),
                      reverse: true,
                      child: Text.rich(
                        TextSpan(
                          children: <InlineSpan>[
                            TextSpan(text: live.committed, style: base),
                            if (live.committed.isNotEmpty &&
                                live.partial.isNotEmpty)
                              TextSpan(text: ' ', style: base),
                            TextSpan(
                              text: live.partial,
                              style: base.copyWith(color: Console.dim),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The four ordered steps of a capture, with the one in progress lit. Stating
/// the order on screen is the point: persist happens before processing, always.
class _PipelineChecklist extends StatelessWidget {
  _PipelineChecklist({required this.paused, this.live = false});

  final bool paused;

  /// A live take is written as `.wav`, not `.m4a`.
  final bool live;

  static const List<String> _steps = <String>[
    'recording → .m4a',
    'stop · verify file > 0 B',
    'persist recordings.json (atomic)',
    'queue → process',
  ];

  @override
  Widget build(BuildContext context) {
    return ConsoleCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (int index = 0; index < _steps.length; index++)
            Padding(
              padding: EdgeInsets.only(top: index == 0 ? 0 : 10),
              child: Row(
                children: <Widget>[
                  if (index == 0 && !paused)
                    PulseDot(color: Console.accent, size: 7)
                  else
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: Console.track,
                        shape: BoxShape.circle,
                      ),
                    ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      index == 0
                          ? '${paused ? 'paused' : 'recording'} → '
                                '${live ? '.wav (live)' : '.m4a'}'
                          : _steps[index],
                      style: index == 0
                          ? ConsoleText.cardMeta.copyWith(
                              fontWeight: FontWeight.w500,
                              color: Console.text,
                            )
                          : ConsoleText.micro.copyWith(fontSize: 11),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Which project this capture lands in, changeable while the mic is live.
///
/// It sits on the capture screen rather than in front of it because a hotkey
/// recording starts with no UI at all — the window is raised *after* the mic
/// is already running, so any pre-capture picker would be unreachable exactly
/// when capture is fastest. Filing mid-recording also matches how the app is
/// used: you start talking first and work out where it belongs while talking.
///
/// There is no `NONE` chip: every capture files under a project, and the
/// projects controller already keeps one active whenever any exists. A wrong
/// pick is corrected by picking another; the editor can still clear it later.
class _ProjectPicker extends StatelessWidget {
  const _ProjectPicker({required this.controller, required this.projects});

  final RecordingsController controller;
  final List<Project> projects;

  @override
  Widget build(BuildContext context) {
    final String? selected = controller.recordingProjectId;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          'FILE UNDER',
          style: ConsoleText.micro.copyWith(
            color: Console.muted,
            fontWeight: FontWeight.w800,
            letterSpacing: .6,
          ),
        ),
        const SizedBox(height: 7),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final Project project in projects)
              ConsoleChip(
                label: project.name,
                selected: project.id == selected,
                onSelected: () => controller.setRecordingProject(project.id),
              ),
          ],
        ),
      ],
    );
  }
}

/// The escape hatch, deliberately undersized. Matches [_SaveButton]'s height so
/// the pair reads as one control strip, and carries no fill of its own — the
/// red only appears once the confirmation dialog is on screen.
class _DiscardButton extends StatelessWidget {
  const _DiscardButton({required this.onTap, required this.busy});

  final VoidCallback onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: RecordingView.discardLabel,
      child: InkWell(
        onTap: busy ? null : onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: busy ? Console.border : Console.red.withValues(alpha: .45),
            ),
          ),
          child: Icon(
            Icons.delete_outline_rounded,
            size: 19,
            color: busy ? Console.muted : Console.redSoft,
          ),
        ),
      ),
    );
  }
}

class _SaveButton extends StatelessWidget {
  const _SaveButton({required this.onTap, required this.busy});

  final VoidCallback onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Stop recording and save',
      child: InkWell(
        onTap: busy ? null : onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 18),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: busy ? Console.surfaceRaised : Console.accent,
            borderRadius: BorderRadius.circular(14),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: Console.accent.withValues(alpha: busy ? 0 : .35),
                blurRadius: 28,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Text(
            busy ? 'WAIT' : 'SAVE',
            style: TextStyle(
              fontFamily: ConsoleFont.display,
              fontSize: 15,
              fontWeight: FontWeight.w700,
              letterSpacing: 2.4,
              color: busy ? Console.muted : Console.ink,
            ),
          ),
        ),
      ),
    );
  }
}
