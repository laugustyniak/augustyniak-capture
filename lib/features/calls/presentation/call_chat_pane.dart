import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/markdown_view.dart';
import '../../../app/ui_kit.dart';
import '../../settings/domain/provider_profile.dart';
import '../domain/call_chat.dart';
import 'calls_controller.dart';

/// Multi-turn call chat with persisted history, enrichment profile switcher,
/// read-only legacy analysis history, and strictly approval-gated web search
/// cards.
class CallChatPane extends StatefulWidget {
  CallChatPane({super.key, required this.controller});

  final CallsController controller;

  @override
  State<CallChatPane> createState() => _CallChatPaneState();
}

class _CallChatPaneState extends State<CallChatPane> {
  final TextEditingController _composer = TextEditingController();
  final TextEditingController _manualQuery = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  bool _manualSearchOpen = false;

  @override
  void dispose() {
    _composer.dispose();
    _manualQuery.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _submit() {
    final String text = _composer.text.trim();
    if (text.isEmpty) return;
    _composer.clear();
    unawaited(widget.controller.sendMessage(text));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      }
    });
  }

  void _stageManualSearch() {
    final String q = _manualQuery.text.trim();
    if (q.isEmpty) return;
    _manualQuery.clear();
    setState(() => _manualSearchOpen = false);
    widget.controller.proposeManualWebSearch(q);
  }

  Future<void> _confirmClear() async {
    final bool ok = await confirmDestructive(
      context,
      title: 'Clear call chat history?',
      message:
          'Deletes messages saved by Augustyniak Capture for this session. '
          'Legacy read-only entries from augustyniak-calls stay untouched.',
      confirmLabel: 'CLEAR',
    );
    if (ok && mounted) widget.controller.clearChatHistory();
  }

  @override
  Widget build(BuildContext context) {
    final CallsController controller = widget.controller;
    final List<ProviderProfile> profiles = controller.enrichmentProfiles;
    final ProviderProfile? selected = controller.selectedProfile;
    final List<CallChatMessage> messages = controller.messages;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // Top toolbar: profile switcher + manual web search proposal + clear
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 10, 0, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              if (profiles.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Console.surfaceRaised,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Console.border),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      key: const ValueKey<String>('call-chat-profile-picker'),
                      value: selected?.id,
                      isDense: true,
                      style: ConsoleText.micro.copyWith(color: Console.text),
                      dropdownColor: Console.surfaceRaised,
                      items: <DropdownMenuItem<String>>[
                        for (final ProviderProfile p in profiles)
                          DropdownMenuItem<String>(
                            value: p.id,
                            child: Text(
                              p.model == null || p.model!.trim().isEmpty
                                  ? p.name
                                  : '${p.name} · ${p.model}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: controller.selectProfile,
                    ),
                  ),
                )
              else
                Text(
                  'No enrichment profile in Models.',
                  style: ConsoleText.micro.copyWith(color: Console.amber),
                ),
              OutlinedButton.icon(
                key: const ValueKey<String>('call-propose-web-search-btn'),
                onPressed: () =>
                    setState(() => _manualSearchOpen = !_manualSearchOpen),
                icon: const Icon(Icons.travel_explore_rounded, size: 16),
                label: const Text('WEB SEARCH'),
              ),
              if (messages.any((CallChatMessage m) => !m.isLegacyAnalysis))
                TextButton.icon(
                  onPressed: () => unawaited(_confirmClear()),
                  icon: const Icon(Icons.delete_outline_rounded, size: 16),
                  label: const Text('CLEAR'),
                ),
            ],
          ),
        ),
        if (_manualSearchOpen)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Console.surfaceRaised,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Console.accent.withValues(alpha: 0.5)),
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('call-manual-search-input'),
                    controller: _manualQuery,
                    style: ConsoleText.body,
                    decoration: InputDecoration(
                      hintText: 'Query to review before searching the web…',
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: Console.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: Console.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: Console.accent),
                      ),
                    ),
                    onSubmitted: (_) => _stageManualSearch(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _stageManualSearch,
                  child: const Text('STAGE'),
                ),
              ],
            ),
          ),
        if (controller.chatError != null) ...<Widget>[
          ErrorBanner(message: controller.chatError!),
          const SizedBox(height: 8),
        ],
        Expanded(
          child: messages.isEmpty
              ? EmptyPanel(
                  icon: Icons.chat_bubble_outline_rounded,
                  title: 'Ask about this call',
                  blurb:
                      'Chat history is saved locally per session. Web search '
                      'never runs without your approval of the exact query.',
                )
              : SelectionArea(
                  child: ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount: messages.length,
                    itemBuilder: (BuildContext context, int index) {
                      final CallChatMessage message = messages[index];
                      return _ChatMessageTile(
                        key: ValueKey<String>('chat-msg-${message.id}'),
                        message: message,
                        isSearching:
                            controller.activeSearchMessageId == message.id,
                        onApproveSearch: (String editedQuery) => unawaited(
                          controller.approveWebSearch(
                            message.id,
                            editedQuery: editedQuery,
                          ),
                        ),
                        onDismissSearch: () =>
                            controller.dismissWebSearch(message.id),
                      );
                    },
                  ),
                ),
        ),
        if (controller.isSendingChat)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              'Thinking…',
              style: ConsoleText.micro.copyWith(color: Console.accent),
            ),
          ),
        Container(
          padding: const EdgeInsets.only(top: 8),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: Console.border)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Expanded(
                child: TextField(
                  key: const ValueKey<String>('call-chat-input'),
                  controller: _composer,
                  minLines: 1,
                  maxLines: 4,
                  style: ConsoleText.body,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    hintText: 'Ask a question about the transcript…',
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
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                key: const ValueKey<String>('call-chat-send'),
                onPressed: controller.isSendingChat || selected == null
                    ? null
                    : _submit,
                icon: const Icon(Icons.send_rounded, size: 16),
                label: const Text('SEND'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ChatMessageTile extends StatelessWidget {
  _ChatMessageTile({
    super.key,
    required this.message,
    required this.isSearching,
    required this.onApproveSearch,
    required this.onDismissSearch,
  });

  final CallChatMessage message;
  final bool isSearching;
  final ValueChanged<String> onApproveSearch;
  final VoidCallback onDismissSearch;

  @override
  Widget build(BuildContext context) {
    final bool isUser = message.role == CallChatRole.user;
    final WebSearchProposal? proposal = message.webSearch;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment:
            isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            constraints: const BoxConstraints(maxWidth: 760),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: isUser
                  ? Console.accent.withValues(alpha: 0.14)
                  : Console.surfaceRaised,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isUser
                    ? Console.accent.withValues(alpha: 0.45)
                    : Console.border,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      isUser ? 'YOU' : (message.role == CallChatRole.webSearch ? 'WEB SEARCH' : 'ASSISTANT'),
                      style: ConsoleText.micro.copyWith(
                        color: isUser ? Console.accent : Console.mutedSoft,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (message.model != null && message.model!.isNotEmpty) ...<Widget>[
                      const SizedBox(width: 8),
                      Text(message.model!, style: ConsoleText.micro),
                    ],
                    if (message.isLegacyAnalysis) ...<Widget>[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(color: Console.borderStrong),
                        ),
                        child: Text('LEGACY', style: ConsoleText.micro),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                if (isUser)
                  Text(
                    message.content,
                    style: ConsoleText.body.copyWith(height: 1.45),
                  )
                else
                  SimpleMarkdown(
                    text: message.content,
                    baseStyle: ConsoleText.body.copyWith(height: 1.48),
                    accentColor: Console.accent,
                    mutedColor: Console.muted,
                    borderColor: Console.border,
                  ),
                if (proposal != null) ...<Widget>[
                  const SizedBox(height: 10),
                  _WebSearchApprovalCard(
                    proposal: proposal,
                    isSearching: isSearching,
                    onApprove: onApproveSearch,
                    onDismiss: onDismissSearch,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WebSearchApprovalCard extends StatefulWidget {
  _WebSearchApprovalCard({
    required this.proposal,
    required this.isSearching,
    required this.onApprove,
    required this.onDismiss,
  });

  final WebSearchProposal proposal;
  final bool isSearching;
  final ValueChanged<String> onApprove;
  final VoidCallback onDismiss;

  @override
  State<_WebSearchApprovalCard> createState() => _WebSearchApprovalCardState();
}

class _WebSearchApprovalCardState extends State<_WebSearchApprovalCard> {
  late final TextEditingController _queryController;

  @override
  void initState() {
    super.initState();
    _queryController = TextEditingController(text: widget.proposal.query);
  }

  @override
  void didUpdateWidget(covariant _WebSearchApprovalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.proposal.query != widget.proposal.query &&
        _queryController.text != widget.proposal.query) {
      _queryController.text = widget.proposal.query;
    }
  }

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final WebSearchProposal p = widget.proposal;
    final bool isPending = p.status == WebSearchProposalStatus.pending;
    final bool isFailed = p.status == WebSearchProposalStatus.failed;
    final bool isApproved = p.status == WebSearchProposalStatus.approved;
    final bool isDismissed = p.status == WebSearchProposalStatus.dismissed;

    final Color borderColor = isApproved
        ? Console.green
        : (isFailed ? Console.redSoft : (isPending ? Console.amber : Console.border));

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Console.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.travel_explore_rounded, size: 15, color: borderColor),
              const SizedBox(width: 6),
              Text(
                isPending
                    ? 'WEB SEARCH APPROVAL REQUIRED'
                    : (isApproved
                          ? 'WEB SEARCH APPROVED'
                          : (isFailed
                                ? 'WEB SEARCH FAILED'
                                : 'WEB SEARCH DISMISSED')),
                style: ConsoleText.micro.copyWith(
                  color: borderColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          if ((p.reason ?? '').trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Text(p.reason!.trim(), style: ConsoleText.cardMeta),
          ],
          const SizedBox(height: 8),
          if (isPending || isFailed) ...<Widget>[
            TextField(
              key: const ValueKey<String>('web-search-query-editor'),
              controller: _queryController,
              enabled: !widget.isSearching,
              style: ConsoleText.body.copyWith(fontFamily: ConsoleFont.mono),
              decoration: InputDecoration(
                labelText: 'Approved query (only this text is sent)',
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: Console.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: Console.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: Console.accent),
                ),
              ),
            ),
            if (p.error != null) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                p.error!,
                style: ConsoleText.micro.copyWith(color: Console.redSoft),
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: <Widget>[
                FilledButton.icon(
                  key: const ValueKey<String>('web-search-approve-btn'),
                  onPressed: widget.isSearching
                      ? null
                      : () => widget.onApprove(_queryController.text),
                  icon: const Icon(Icons.check_rounded, size: 16),
                  label: Text(
                    widget.isSearching ? 'Searching…' : 'Approve & Search',
                  ),
                ),
                TextButton(
                  key: const ValueKey<String>('web-search-dismiss-btn'),
                  onPressed: widget.isSearching ? null : widget.onDismiss,
                  child: const Text('Dismiss'),
                ),
              ],
            ),
          ] else ...<Widget>[
            Text(
              'Query: ${p.query}',
              style: ConsoleText.micro.copyWith(
                color: isDismissed ? Console.dimText : Console.textSoft,
              ),
            ),
            if (isApproved && p.results.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              for (final WebSearchResultItem item in p.results)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      InkWell(
                        onTap: item.url.isEmpty
                            ? null
                            : () {
                                final Uri? uri = Uri.tryParse(item.url);
                                if (uri != null &&
                                    (uri.scheme == 'https' ||
                                        uri.scheme == 'http')) {
                                  unawaited(
                                    launchUrl(
                                      uri,
                                      mode: LaunchMode.externalApplication,
                                    ),
                                  );
                                }
                              },
                        child: Text(
                          item.title.isEmpty ? item.url : item.title,
                          style: ConsoleText.cardMeta.copyWith(
                            color: Console.accent,
                            decoration: item.url.isNotEmpty
                                ? TextDecoration.underline
                                : TextDecoration.none,
                          ),
                        ),
                      ),
                      if (item.snippet.isNotEmpty)
                        Text(
                          item.snippet,
                          style: ConsoleText.micro.copyWith(
                            color: Console.mutedSoft,
                          ),
                        ),
                    ],
                  ),
                ),
            ] else if (isApproved) ...<Widget>[
              const SizedBox(height: 4),
              Text('No results returned.', style: ConsoleText.micro),
            ],
          ],
        ],
      ),
    );
  }
}
