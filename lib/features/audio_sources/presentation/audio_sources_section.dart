import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../domain/audio_source.dart';
import 'audio_sources_controller.dart';

/// Device-local audio input selection and a deliberately explicit signal
/// check. Building this section never enumerates devices or opens a source:
/// both operations require a button press because Config lives in an
/// [IndexedStack] and is built while it is off-screen.
class AudioSourcesSection extends StatefulWidget {
  AudioSourcesSection({
    super.key,
    required this.controller,
    required this.recordingLocked,
    this.active = true,
  });

  final AudioSourcesController controller;
  final bool recordingLocked;
  final bool active;

  @override
  State<AudioSourcesSection> createState() => _AudioSourcesSectionState();
}

class _AudioSourcesSectionState extends State<AudioSourcesSection>
    with WidgetsBindingObserver {
  String? _actionError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(AudioSourcesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _stopAfterBuild(oldWidget.controller, reportFailure: false);
    }
    final bool becameInactive = oldWidget.active && !widget.active;
    final bool becameLocked =
        !oldWidget.recordingLocked && widget.recordingLocked;
    if (becameInactive || becameLocked) {
      _stopAfterBuild(widget.controller);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(_stopSafely(widget.controller));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_stopSafely(widget.controller, reportFailure: false));
    super.dispose();
  }

  void _stopAfterBuild(
    AudioSourcesController controller, {
    bool reportFailure = true,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      unawaited(_stopSafely(controller, reportFailure: reportFailure));
    });
  }

  Future<void> _stopSafely(
    AudioSourcesController controller, {
    bool reportFailure = true,
  }) async {
    try {
      await controller.stopCheck();
    } catch (failure) {
      if (!reportFailure || !mounted) return;
      setState(
        () => _actionError = 'Could not stop the audio signal check: $failure',
      );
    }
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (mounted) setState(() => _actionError = null);
    try {
      await operation();
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _actionError = widget.controller.error ?? failure.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (BuildContext context, Widget? _) => _buildSection(context),
    );
  }

  Widget _buildSection(BuildContext context) {
    final AudioSourcesController controller = widget.controller;
    final AudioSourceSnapshot? inventory = controller.inventory;
    final bool interactionLocked =
        widget.recordingLocked ||
        !widget.active ||
        controller.loading ||
        controller.checking ||
        !controller.supported;
    final bool canChoose = !interactionLocked && inventory != null;
    final String? failure = controller.error ?? _actionError;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionHeader(
          title: 'AUDIO SOURCES',
          trailing: controller.checking
              ? 'SIGNAL TEST ACTIVE'
              : inventory == null
              ? 'NOT LOADED'
              : '${inventory.microphones.length + inventory.outputs.length} FOUND',
        ),
        const SizedBox(height: 12),
        if (!controller.supported) ...<Widget>[
          ErrorBanner(
            message:
                controller.unavailableReason ??
                'Audio source selection is not available on this platform.',
          ),
          const SizedBox(height: 10),
        ],
        if (widget.recordingLocked) ...<Widget>[
          ConsoleCard(
            accent: Console.amber,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(Icons.lock_outline, size: 17, color: Console.amber),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    'Stop the current recording before changing or testing '
                    'audio sources.',
                    style: ConsoleText.micro.copyWith(color: Console.amber),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
        if (failure != null) ...<Widget>[
          ErrorBanner(message: failure),
          const SizedBox(height: 10),
        ],
        if (controller.loading) ...<Widget>[
          LinearProgressIndicator(
            color: Console.accent,
            backgroundColor: Console.border,
          ),
          const SizedBox(height: 6),
          Text('Refreshing audio devices…', style: ConsoleText.micro),
          const SizedBox(height: 10),
        ],
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Widget microphone = _sourceCard(
              title: 'MICROPHONE',
              icon: Icons.mic_none,
              picker: _microphonePicker(inventory, canChoose: canChoose),
              level: controller.microphoneLevel,
              levelLabel: 'Microphone signal',
              hint: _microphoneHint(inventory),
            );
            final Widget output = _sourceCard(
              title: 'SYSTEM AUDIO OUTPUT',
              icon: Icons.speaker_outlined,
              picker: _outputPicker(inventory, canChoose: canChoose),
              level: controller.systemAudioLevel,
              levelLabel: 'System audio signal',
              hint: 'Test only — system audio is not recorded yet',
              warning: true,
            );
            if (constraints.maxWidth >= 720) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(child: microphone),
                  const SizedBox(width: 12),
                  Expanded(child: output),
                ],
              );
            }
            return Column(
              children: <Widget>[
                microphone,
                const SizedBox(height: 12),
                output,
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: <Widget>[
            OutlinedButton.icon(
              onPressed: interactionLocked
                  ? null
                  : () => unawaited(_run(controller.refresh)),
              icon: const Icon(Icons.refresh, size: 17),
              label: const Text('REFRESH DEVICES'),
            ),
            if (controller.checking)
              FilledButton.icon(
                onPressed: () => unawaited(_run(controller.stopCheck)),
                icon: const Icon(Icons.stop, size: 17),
                label: const Text('STOP TEST'),
              )
            else
              FilledButton.icon(
                onPressed:
                    widget.recordingLocked ||
                        !widget.active ||
                        controller.loading ||
                        !controller.supported ||
                        inventory == null
                    ? null
                    : () => unawaited(_run(controller.startCheck)),
                icon: const Icon(Icons.graphic_eq, size: 17),
                label: const Text('TEST SOURCES'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'Refresh only lists devices. Test sources opens the selected inputs '
          'for up to 30 seconds and records nothing.',
          style: ConsoleText.hint,
        ),
      ],
    );
  }

  Widget _sourceCard({
    required String title,
    required IconData icon,
    required Widget picker,
    required double level,
    required String levelLabel,
    required String hint,
    bool warning = false,
  }) {
    return ConsoleCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 17, color: Console.muted),
              const SizedBox(width: 8),
              Expanded(child: Text(title, style: ConsoleText.fieldLabel)),
            ],
          ),
          const SizedBox(height: 10),
          picker,
          const SizedBox(height: 12),
          _SignalLevel(label: levelLabel, value: level),
          const SizedBox(height: 8),
          Text(
            hint,
            style: ConsoleText.hint.copyWith(
              color: warning ? Console.amber : Console.mutedSoft,
              fontWeight: warning ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }

  Widget _microphonePicker(
    AudioSourceSnapshot? inventory, {
    required bool canChoose,
  }) {
    final String? selected = widget.controller.selection.microphoneId;
    final List<AudioSource> sources = inventory?.microphones ?? <AudioSource>[];
    final bool missing =
        selected != null &&
        !sources.any((AudioSource source) => source.id == selected);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        KeyedSubtree(
          key: const ValueKey<String>('microphone-picker'),
          child: _SourceDropdown(
            label: 'Input device',
            value: selected,
            items: <DropdownMenuItem<String?>>[
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('System default microphone'),
              ),
              for (final AudioSource source in sources)
                DropdownMenuItem<String?>(
                  value: source.id,
                  child: Text(source.label, overflow: TextOverflow.ellipsis),
                ),
              if (missing)
                DropdownMenuItem<String?>(
                  value: selected,
                  child: Text(
                    'Missing microphone · $selected',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: canChoose
                ? (String? value) => unawaited(
                    _run(() => widget.controller.selectMicrophone(value)),
                  )
                : null,
          ),
        ),
        if (missing) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            'The saved microphone is no longer available. Refresh, then '
            'choose another input.',
            style: ConsoleText.hint.copyWith(color: Console.amber),
          ),
        ],
      ],
    );
  }

  Widget _outputPicker(
    AudioSourceSnapshot? inventory, {
    required bool canChoose,
  }) {
    final String? selected = widget.controller.selection.systemAudioId;
    final List<AudioSource> sources = inventory?.outputs ?? <AudioSource>[];
    final bool missing =
        selected != null &&
        !sources.any((AudioSource source) => source.id == selected);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        KeyedSubtree(
          key: const ValueKey<String>('system-audio-picker'),
          child: _SourceDropdown(
            label: 'Output monitor',
            value: selected,
            items: <DropdownMenuItem<String?>>[
              const DropdownMenuItem<String?>(value: null, child: Text('Off')),
              for (final AudioSource source in sources)
                DropdownMenuItem<String?>(
                  value: source.id,
                  child: Text(source.label, overflow: TextOverflow.ellipsis),
                ),
              if (missing)
                DropdownMenuItem<String?>(
                  value: selected,
                  child: Text(
                    'Missing output · $selected',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: canChoose
                ? (String? value) => unawaited(
                    _run(() => widget.controller.selectSystemAudio(value)),
                  )
                : null,
          ),
        ),
        if (missing) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            'The saved output is no longer available. Refresh, then choose '
            'another output.',
            style: ConsoleText.hint.copyWith(color: Console.amber),
          ),
        ],
      ],
    );
  }

  String _microphoneHint(AudioSourceSnapshot? inventory) {
    if (widget.controller.selection.microphoneId != null) {
      return 'This microphone will be used for later recordings.';
    }
    final String? defaultId = inventory?.defaultMicrophoneId;
    if (defaultId == null) {
      return 'The operating system chooses the microphone at recording time.';
    }
    for (final AudioSource source in inventory!.microphones) {
      if (source.id == defaultId) {
        return 'Current system default: ${source.label}.';
      }
    }
    return 'The operating system chooses the microphone at recording time.';
  }
}

class _SourceDropdown extends StatelessWidget {
  _SourceDropdown({
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final String label;
  final String? value;
  final List<DropdownMenuItem<String?>> items;
  final ValueChanged<String?>? onChanged;

  @override
  Widget build(BuildContext context) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label, isDense: true),
      isEmpty: false,
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: value,
          isDense: true,
          isExpanded: true,
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }
}

class _SignalLevel extends StatelessWidget {
  _SignalLevel({required this.label, required this.value});

  final String label;
  final double value;

  @override
  Widget build(BuildContext context) {
    final double level = value.clamp(0.0, 1.0);
    final String percentage = '${(level * 100).round()}%';
    return Semantics(
      label: label,
      value: percentage,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(child: Text(label, style: ConsoleText.micro)),
              Text(
                percentage,
                style: ConsoleText.micro.copyWith(
                  color: level > 0 ? Console.accent : Console.muted,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              minHeight: 5,
              value: level,
              color: level >= .9 ? Console.amber : Console.accent,
              backgroundColor: Console.border,
            ),
          ),
        ],
      ),
    );
  }
}
