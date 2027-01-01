import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/markdown_view.dart';
import '../../../app/ui_kit.dart';
import '../domain/call_session.dart';
import 'calls_controller.dart';

/// Unified Insights view rendering recorded call summaries (`summary.json` /
/// `summary.md`), live copilot boards (`board.json`), and safe Markdown docs.
class CallInsightsPane extends StatefulWidget {
  CallInsightsPane({
    super.key,
    required this.controller,
    required this.detail,
  });

  final CallsController controller;
  final CallSessionDetail detail;

  @override
  State<CallInsightsPane> createState() => _CallInsightsPaneState();
}

class _CallInsightsPaneState extends State<CallInsightsPane> {
  String? _openDocPath;
  String? _openDocContent;
  bool _loadingDoc = false;
  bool _showRollingHistory = false;

  @override
  void didUpdateWidget(covariant CallInsightsPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.detail.summary.name != widget.detail.summary.name) {
      _openDocPath = null;
      _openDocContent = null;
      _loadingDoc = false;
      _showRollingHistory = false;
    }
  }

  Future<void> _toggleDocument(String relativePath) async {
    if (_openDocPath == relativePath) {
      setState(() {
        _openDocPath = null;
        _openDocContent = null;
      });
      return;
    }
    setState(() {
      _openDocPath = relativePath;
      _openDocContent = null;
      _loadingDoc = true;
    });
    final String? content = await widget.controller.readMarkdownDocument(
      relativePath,
    );
    if (!mounted || _openDocPath != relativePath) return;
    setState(() {
      _openDocContent = content;
      _loadingDoc = false;
    });
  }

  Color _priorityColor(String? raw) {
    final String p = (raw ?? '').toLowerCase();
    if (p == 'high' || p == 'p0' || p == 'p1') return Console.redSoft;
    if (p == 'medium' || p == 'p2') return Console.amber;
    return Console.mutedSoft;
  }

  Widget _bulletCard(String title, List<String> items, {Color? accent}) {
    return ConsoleCard(
      accent: accent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionHeader(title: title),
          const SizedBox(height: 10),
          for (final String item in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '•  ',
                    style: ConsoleText.body.copyWith(
                      color: accent ?? Console.accent,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      item,
                      style: ConsoleText.body.copyWith(height: 1.45),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final CallInsights insights = widget.detail.insights;
    if (insights.isEmpty) {
      return EmptyPanel(
        icon: Icons.lightbulb_outline_rounded,
        title: 'No insights yet',
        blurb:
            'No summary.json, summary.md, or board.json was found in this '
            'session folder.',
      );
    }

    return SelectionArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(0, 12, 0, 28),
        children: <Widget>[
          if ((insights.nextBestAction ?? '').trim().isNotEmpty) ...<Widget>[
            ConsoleCard(
              accent: Console.accent,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SectionHeader(title: 'NEXT BEST ACTION'),
                  const SizedBox(height: 8),
                  Text(
                    insights.nextBestAction!.trim(),
                    style: ConsoleText.body.copyWith(
                      height: 1.45,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if ((insights.tldr ?? '').trim().isNotEmpty) ...<Widget>[
            ConsoleCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(child: SectionHeader(title: 'SUMMARY')),
                      if (insights.rollingSummaries.length > 1)
                        TextButton(
                          onPressed: () => setState(
                            () => _showRollingHistory = !_showRollingHistory,
                          ),
                          child: Text(
                            _showRollingHistory
                                ? 'HIDE HISTORY'
                                : 'HISTORY (${insights.rollingSummaries.length})',
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    insights.tldr!.trim(),
                    style: ConsoleText.body.copyWith(height: 1.5),
                  ),
                  if (_showRollingHistory &&
                      insights.rollingSummaries.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 12),
                    Divider(color: Console.border),
                    const SizedBox(height: 8),
                    for (final CallSummarySnapshot snap
                        in insights.rollingSummaries)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          '[${formatCallTimestamp(snap.timestampSeconds)}] ${snap.summary}',
                          style: ConsoleText.cardMeta.copyWith(height: 1.4),
                        ),
                      ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (insights.participants.isNotEmpty ||
              insights.keyTopics.isNotEmpty) ...<Widget>[
            ConsoleCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (insights.participants.isNotEmpty) ...<Widget>[
                    SectionHeader(title: 'PARTICIPANTS'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: <Widget>[
                        for (final String p in insights.participants)
                          ConsoleChip(
                            label: p,
                            selected: false,
                            onSelected: () {},
                          ),
                      ],
                    ),
                  ],
                  if (insights.participants.isNotEmpty &&
                      insights.keyTopics.isNotEmpty)
                    const SizedBox(height: 12),
                  if (insights.keyTopics.isNotEmpty) ...<Widget>[
                    SectionHeader(title: 'TOPICS'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: <Widget>[
                        for (final String t in insights.keyTopics)
                          ConsoleChip(
                            label: t,
                            selected: true,
                            onSelected: () {},
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (insights.keyDecisions.isNotEmpty) ...<Widget>[
            _bulletCard(
              'KEY DECISIONS',
              insights.keyDecisions,
              accent: Console.green,
            ),
            const SizedBox(height: 12),
          ],
          if (insights.openQuestions.isNotEmpty) ...<Widget>[
            _bulletCard(
              'OPEN QUESTIONS',
              insights.openQuestions,
              accent: Console.amber,
            ),
            const SizedBox(height: 12),
          ],
          if (insights.actionItems.isNotEmpty) ...<Widget>[
            ConsoleCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SectionHeader(title: 'ACTION ITEMS'),
                  const SizedBox(height: 10),
                  for (final CallActionItem item in insights.actionItems)
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Console.surfaceRaised,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Console.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  item.title,
                                  style: ConsoleText.cardTitle.copyWith(
                                    fontSize: 14,
                                  ),
                                ),
                              ),
                              if (item.priority != null)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                      color: _priorityColor(item.priority),
                                    ),
                                  ),
                                  child: Text(
                                    item.priority!.toUpperCase(),
                                    style: ConsoleText.micro.copyWith(
                                      color: _priorityColor(item.priority),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          if (item.assignee != null ||
                              item.dueDate != null) ...<Widget>[
                            const SizedBox(height: 4),
                            Text(
                              <String>[
                                if (item.assignee != null)
                                  'Owner: ${item.assignee}',
                                if (item.dueDate != null) 'Due: ${item.dueDate}',
                              ].join(' · '),
                              style: ConsoleText.micro,
                            ),
                          ],
                          if (item.description != null) ...<Widget>[
                            const SizedBox(height: 6),
                            Text(
                              item.description!,
                              style: ConsoleText.cardMeta.copyWith(
                                color: Console.textSoft,
                                height: 1.4,
                              ),
                            ),
                          ],
                          if (item.doneWhen != null) ...<Widget>[
                            const SizedBox(height: 6),
                            Text(
                              'Done when: ${item.doneWhen}',
                              style: ConsoleText.micro.copyWith(
                                color: Console.mutedSoft,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (insights.tasks.isNotEmpty) ...<Widget>[
            _bulletCard('TASKS', insights.tasks, accent: Console.violet),
            const SizedBox(height: 12),
          ],
          if ((insights.summaryMarkdown ?? '').trim().isNotEmpty) ...<Widget>[
            ConsoleCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SectionHeader(title: 'FULL NOTES'),
                  const SizedBox(height: 10),
                  SimpleMarkdown(
                    text: insights.summaryMarkdown!.trim(),
                    baseStyle: ConsoleText.body.copyWith(height: 1.5),
                    accentColor: Console.accent,
                    mutedColor: Console.muted,
                    borderColor: Console.border,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (insights.markdownDocuments.isNotEmpty) ...<Widget>[
            ConsoleCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SectionHeader(title: 'MARKDOWN DOCUMENTS'),
                  const SizedBox(height: 8),
                  for (final String doc in insights.markdownDocuments) ...<Widget>[
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => unawaited(_toggleDocument(doc)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 8,
                        ),
                        child: Row(
                          children: <Widget>[
                            Icon(
                              _openDocPath == doc
                                  ? Icons.expand_less_rounded
                                  : Icons.description_outlined,
                              size: 16,
                              color: Console.accent,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                doc,
                                style: ConsoleText.micro.copyWith(
                                  color: Console.text,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_openDocPath == doc)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Console.surfaceRaised,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Console.border),
                        ),
                        child: _loadingDoc
                            ? Text('Loading…', style: ConsoleText.cardMeta)
                            : (_openDocContent == null ||
                                      _openDocContent!.trim().isEmpty
                                  ? Text(
                                      'Document could not be read.',
                                      style: ConsoleText.cardMeta,
                                    )
                                  : SimpleMarkdown(
                                      text: _openDocContent!,
                                      baseStyle: ConsoleText.body.copyWith(
                                        height: 1.5,
                                      ),
                                      accentColor: Console.accent,
                                      mutedColor: Console.muted,
                                      borderColor: Console.border,
                                    )),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
