import 'package:material_ui/material_ui.dart';

import '../../recordings/domain/capture_priority.dart';
import '../../recordings/domain/recording.dart';
import '../../recordings/domain/segment_ref.dart';
import '../../recordings/presentation/recordings_controller.dart';
import '../domain/daily_triage.dart';
import 'daily_triage_controller.dart';

/// Acceptance through the same entry points the queue's own buttons use.
class RecordingsTriageActions implements TriageActions {
  RecordingsTriageActions(this._controller);

  final RecordingsController _controller;

  @override
  Future<void> close(String id) async {
    final Recording? recording = _controller.recordings
        .where((Recording item) => item.id == id)
        .firstOrNull;
    if (recording == null || recording.isProcessedByUser) return;
    await _controller.toggleProcessed(id);
  }

  @override
  Future<void> setPriority(String id, CapturePriority priority) =>
      _controller.setPriority(id, priority);

  /// The same merge the queue's MERGE runs: copies into a new capture.
  @override
  Future<void> merge(List<String> refs, {required bool closeOriginals}) async {
    final List<SegmentRef> parsed = <SegmentRef>[];
    for (final String ref in refs) {
      final SegmentRef? segment = SegmentRef.parse(ref);
      if (segment == null) throw FormatException('Unreadable ref', ref);
      parsed.add(segment);
    }
    final String? merged = await _controller.mergeSegments(
      parsed,
      closeOriginals: closeOriginals,
    );
    if (merged == null) {
      throw StateError(_controller.error ?? 'Nothing was merged.');
    }
  }
}

class DailyTriageDialog extends StatelessWidget {
  const DailyTriageDialog({
    super.key,
    required this.triage,
    required this.captures,
    required this.onOpenCapture,
    this.onSelectCaptures,
  });

  final DailyTriageController triage;
  final List<Recording> Function() captures;
  final ValueChanged<Recording> onOpenCapture;

  /// Puts a merge proposal's captures into the queue's own selection, so the
  /// user can adjust it before merging by hand. Null hides SELECT.
  final ValueChanged<List<String>>? onSelectCaptures;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: triage,
      builder: (BuildContext context, _) {
        final Map<String, Recording> byId = <String, Recording>{
          for (final Recording capture in captures()) capture.id: capture,
        };
        final List<TriageProposal> proposals = triage.proposals;
        final TriageDigest? digest = triage.digest;
        return AlertDialog(
          title: const Text('Daily triage'),
          content: SizedBox(
            width: 620,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Text(
                    'Proposes related captures or fragments to merge, captures to close, stale items and re-ranks. Titles, summaries and text excerpts of open captures go to your active enrichment model, which may charge for the run. Nothing changes until you accept a proposal.',
                  ),
                  if (digest != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      'Last run ${MaterialLocalizations.of(context).formatMediumDate(digest.at.toLocal())} '
                      '${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(digest.at.toLocal()))}',
                    ),
                  ],
                  if (triage.historyUnreadable) ...<Widget>[
                    const SizedBox(height: 8),
                    const Text(
                      'Earlier triage answers could not be read, so triage does not run on its own this session.',
                    ),
                  ],
                  if (triage.isRunning) ...<Widget>[
                    const SizedBox(height: 16),
                    const LinearProgressIndicator(),
                    const SizedBox(height: 8),
                    const Text('Triaging open captures…'),
                  ],
                  if (triage.error case final String error) ...<Widget>[
                    const SizedBox(height: 16),
                    Text(
                      error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  if (digest != null && !triage.isRunning) ...<Widget>[
                    const SizedBox(height: 16),
                    if (proposals.isEmpty)
                      const Text('Nothing to triage right now.'),
                    for (final TriageProposal proposal in proposals)
                      ..._proposal(context, proposal, byId),
                  ],
                ],
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('CLOSE'),
            ),
            FilledButton(
              onPressed: triage.isRunning ? null : triage.run,
              child: const Text('RUN TRIAGE'),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _proposal(
    BuildContext context,
    TriageProposal proposal,
    Map<String, Recording> byId,
  ) => <Widget>[
    const Divider(height: 24),
    Text(_label(proposal), style: Theme.of(context).textTheme.titleMedium),
    const SizedBox(height: 4),
    Text(proposal.reason),
    const SizedBox(height: 8),
    Wrap(
      spacing: 8,
      runSpacing: 4,
      children: <Widget>[
        for (final String ref in proposal.captureIds)
          if (byId[captureIdOf(ref)] case final Recording capture)
            ActionChip(
              label: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 240),
                child: Text(
                  refLabel(ref, capture),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              onPressed: () {
                Navigator.of(context).pop();
                onOpenCapture(capture);
              },
            ),
      ],
    ),
    const SizedBox(height: 8),
    Wrap(
      spacing: 8,
      children: <Widget>[
        FilledButton.tonal(
          onPressed: proposal.kind == TriageKind.merge
              ? () => _confirmMerge(context, proposal, byId)
              : () => triage.accept(proposal),
          child: Text(_acceptLabel(proposal)),
        ),
        if (onSelectCaptures != null &&
            proposal.kind == TriageKind.merge &&
            proposal.captureIds.every((String ref) => !ref.contains('#')))
          TextButton(
            onPressed: () {
              Navigator.of(context).pop();
              onSelectCaptures!(proposal.captureIds);
            },
            child: const Text('SELECT'),
          ),
        TextButton(
          onPressed: () => triage.reject(proposal),
          child: const Text('REJECT'),
        ),
      ],
    ),
  ];

  /// A capture's title, or a short id; a fragment ref adds its part number.
  static String refLabel(String ref, Recording capture) {
    final String id = capture.id;
    final String name = capture.title?.trim().isNotEmpty == true
        ? capture.title!
        : 'Capture ${id.length <= 8 ? id : id.substring(0, 8)}';
    final int? index = fragmentIndexOf(ref);
    return index == null ? name : '$name · part ${index + 1}';
  }

  /// The preview a merge proposal needs before it runs: what goes in, in
  /// which order, and whether the originals leave the desk.
  Future<void> _confirmMerge(
    BuildContext context,
    TriageProposal proposal,
    Map<String, Recording> byId,
  ) async {
    final List<String> refs = <String>[
      for (final String ref in proposal.captureIds)
        if (byId.containsKey(captureIdOf(ref))) ref,
    ]..sort((String a, String b) {
        final int byTime = byId[captureIdOf(a)]!.createdAt.compareTo(
          byId[captureIdOf(b)]!.createdAt,
        );
        return byTime != 0
            ? byTime
            : (fragmentIndexOf(a) ?? -1).compareTo(fragmentIndexOf(b) ?? -1);
      });
    bool closeOriginals = true;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) => AlertDialog(
          title: const Text('Merge into a new capture'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text(
                'A new capture is made from copies, in this order. The '
                'originals keep their audio and text.',
              ),
              const SizedBox(height: 8),
              for (final (int i, String ref) in refs.indexed)
                Text('${i + 1}. ${refLabel(ref, byId[captureIdOf(ref)]!)}'),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: closeOriginals,
                onChanged: (bool? value) =>
                    setState(() => closeOriginals = value ?? false),
                title: const Text('Mark originals done'),
                subtitle: const Text('Fragments are never marked done.'),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('CANCEL'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('MERGE'),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true) {
      await triage.accept(proposal, closeOriginals: closeOriginals);
    }
  }

  static String _label(TriageProposal proposal) => switch (proposal.kind) {
    TriageKind.merge => 'Merge',
    TriageKind.close => 'Looks done',
    TriageKind.stale => 'Stale',
    TriageKind.rerank => 'Re-rank to ${proposal.priority!.label}',
  };

  static String _acceptLabel(TriageProposal proposal) =>
      switch (proposal.kind) {
        TriageKind.merge => 'MERGE…',
        TriageKind.close || TriageKind.stale => 'CLOSE',
        TriageKind.rerank => 'SET ${proposal.priority!.label}',
      };
}
