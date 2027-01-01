import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../domain/call_session.dart';
import 'calls_controller.dart';

/// Audio playback controls for a call session: play/pause, stop, scrub bar,
/// speed cycle, dual-channel track switcher (`Me`/`Them`), and follow toggle.
class CallAudioBar extends StatelessWidget {
  CallAudioBar({super.key, required this.controller, required this.detail});

  final CallsController controller;
  final CallSessionDetail detail;

  @override
  Widget build(BuildContext context) {
    final List<CallAudioTrack> tracks = detail.audioTracks;
    final bool hasAudio = tracks.isNotEmpty;
    final Duration total = controller.duration;
    final Duration pos = controller.position;
    final double maxMs = total.inMilliseconds > 0
        ? total.inMilliseconds.toDouble()
        : 1.0;
    final double currentMs = pos.inMilliseconds.toDouble().clamp(0.0, maxMs);
    final double speed = controller.playbackSpeed;
    final String? error = controller.playbackError;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Console.surfaceRaised,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Console.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (!hasAudio)
            Row(
              children: <Widget>[
                Icon(
                  detail.videoPath != null
                      ? Icons.movie_outlined
                      : Icons.volume_off_outlined,
                  size: 18,
                  color: Console.muted,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    detail.videoPath != null
                        ? 'Video recording available (no separate audio track).'
                        : 'No audio file available for this session.',
                    style: ConsoleText.cardMeta,
                  ),
                ),
                if (detail.videoPath != null)
                  TextButton.icon(
                    onPressed: () => unawaited(controller.openExternalVideo()),
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: const Text('OPEN VIDEO'),
                  ),
              ],
            )
          else ...<Widget>[
            Row(
              children: <Widget>[
                ConsoleIconButton(
                  key: const ValueKey<String>('call-audio-play'),
                  icon: controller.isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  semanticLabel: controller.isPlaying
                      ? 'Pause call audio'
                      : 'Play call audio',
                  active: controller.isPlaying,
                  onTap: () => unawaited(controller.togglePlayback()),
                  size: 32,
                  iconSize: 20,
                ),
                const SizedBox(width: 6),
                ConsoleIconButton(
                  key: const ValueKey<String>('call-audio-stop'),
                  icon: Icons.stop_rounded,
                  semanticLabel: 'Stop call audio',
                  onTap: () => unawaited(controller.stopPlayback()),
                  size: 30,
                  iconSize: 18,
                ),
                const SizedBox(width: 10),
                Text(
                  '${formatCallTimestamp(pos.inMilliseconds / 1000.0)} / '
                  '${formatCallTimestamp(total.inMilliseconds / 1000.0)}',
                  style: ConsoleText.micro.copyWith(color: Console.textSoft),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 6,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 12,
                      ),
                      activeTrackColor: Console.accent,
                      inactiveTrackColor: Console.track,
                      thumbColor: Console.accent,
                    ),
                    child: Slider(
                      value: currentMs,
                      min: 0.0,
                      max: maxMs,
                      onChanged: total.inMilliseconds > 0
                          ? (double ms) => unawaited(
                              controller.seekTo(
                                Duration(milliseconds: ms.round()),
                              ),
                            )
                          : null,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  key: const ValueKey<String>('call-audio-speed'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => unawaited(controller.cycleSpeed()),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Console.surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Console.border),
                    ),
                    child: Text(
                      '${speed == 1.0 ? '1' : speed}x',
                      style: ConsoleText.micro.copyWith(
                        color: speed > 1.0 ? Console.accent : Console.textSoft,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (tracks.length > 1)
                  for (int i = 0; i < tracks.length; i++)
                    ConsoleChip(
                      label: tracks[i].label.toUpperCase(),
                      selected: i == controller.activeTrackIndex,
                      onSelected: () => unawaited(controller.selectTrack(i)),
                    ),
                ConsoleChip(
                  label: 'FOLLOW PLAYBACK',
                  selected: controller.followPlayback,
                  onSelected: () =>
                      controller.setFollowPlayback(!controller.followPlayback),
                ),
              ],
            ),
          ],
          if (error != null) ...<Widget>[
            const SizedBox(height: 8),
            ErrorBanner(message: error),
          ],
        ],
      ),
    );
  }
}
