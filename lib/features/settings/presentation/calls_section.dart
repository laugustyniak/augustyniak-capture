import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../../calls/domain/call_session.dart';
import 'settings_controller.dart';

/// Device-local paths for the `augustyniak-calls` library and optional JSON
/// web search endpoint (used only after explicit user approval of a query).
class CallsSection extends StatefulWidget {
  CallsSection({super.key, required this.controller});

  final SettingsController controller;

  @override
  State<CallsSection> createState() => _CallsSectionState();
}

class _CallsSectionState extends State<CallsSection> {
  late final TextEditingController _callsDir;
  late final TextEditingController _indexPath;
  late final TextEditingController _liveDir;
  late final TextEditingController _archiveDir;
  late final TextEditingController _webSearchUrl;
  String? _searchUrlError;

  @override
  void initState() {
    super.initState();
    _callsDir = TextEditingController(text: widget.controller.callsDir ?? '');
    _indexPath = TextEditingController(
      text: widget.controller.callsIndexPath ?? '',
    );
    _liveDir = TextEditingController(
      text: widget.controller.callsLiveDir ?? '',
    );
    _archiveDir = TextEditingController(
      text: widget.controller.callsArchiveDir ?? '',
    );
    _webSearchUrl = TextEditingController(
      text: widget.controller.callsWebSearchUrl ?? '',
    );
  }

  @override
  void dispose() {
    _callsDir.dispose();
    _indexPath.dispose();
    _liveDir.dispose();
    _archiveDir.dispose();
    _webSearchUrl.dispose();
    super.dispose();
  }

  void _saveSearchUrl(String value) {
    unawaited(() async {
      try {
        await widget.controller.setCallsWebSearchUrl(value);
        if (mounted && _searchUrlError != null) {
          setState(() => _searchUrlError = null);
        }
      } on ArgumentError catch (error) {
        if (mounted) {
          setState(() => _searchUrlError = error.message.toString());
        }
      }
    }());
  }

  Widget _field({
    required String keyName,
    required String label,
    required String hint,
    required TextEditingController controller,
    required ValueChanged<String> onSubmit,
    String? errorText,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: ConsoleText.fieldLabel),
        const SizedBox(height: 6),
        Focus(
          onFocusChange: (bool hasFocus) {
            if (!hasFocus) onSubmit(controller.text);
          },
          child: TextField(
            key: ValueKey<String>(keyName),
            controller: controller,
            style: ConsoleText.body.copyWith(fontFamily: ConsoleFont.mono),
            decoration: InputDecoration(
              hintText: hint,
              isDense: true,
              errorText: errorText,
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
            onSubmitted: onSubmit,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionHeader(title: 'CALLS LIBRARY'),
        const SizedBox(height: 12),
        ConsoleCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Device-local paths for saved augustyniak-calls sessions. '
                'Leave blank to use defaults. Reads are strictly read-only; '
                'calls index and audio files are never modified.',
                style: ConsoleText.hint,
              ),
              const SizedBox(height: 14),
              _field(
                keyName: 'calls-dir-field',
                label: 'RECORDINGS / WATCH FOLDER',
                hint: CallsLibraryConfig.defaultCallsDir,
                controller: _callsDir,
                onSubmit: (String v) => unawaited(widget.controller.setCallsDir(v)),
              ),
              const SizedBox(height: 12),
              _field(
                keyName: 'calls-index-path-field',
                label: 'TRANSCRIPT INDEX (SQLITE)',
                hint: CallsLibraryConfig.defaultIndexDbPath,
                controller: _indexPath,
                onSubmit: (String v) =>
                    unawaited(widget.controller.setCallsIndexPath(v)),
              ),
              const SizedBox(height: 12),
              _field(
                keyName: 'calls-live-dir-field',
                label: 'LIVE SESSIONS FOLDER',
                hint: CallsLibraryConfig.defaultLiveDir,
                controller: _liveDir,
                onSubmit: (String v) =>
                    unawaited(widget.controller.setCallsLiveDir(v)),
              ),
              const SizedBox(height: 12),
              _field(
                keyName: 'calls-archive-dir-field',
                label: 'ARCHIVE FOLDER',
                hint: CallsLibraryConfig.defaultArchiveDir,
                controller: _archiveDir,
                onSubmit: (String v) =>
                    unawaited(widget.controller.setCallsArchiveDir(v)),
              ),
              const SizedBox(height: 14),
              Divider(color: Console.border),
              const SizedBox(height: 14),
              _field(
                keyName: 'calls-web-search-url-field',
                label: 'WEB SEARCH JSON URL (OPTIONAL)',
                hint: 'http://localhost:8888/search',
                controller: _webSearchUrl,
                onSubmit: _saveSearchUrl,
                errorText: _searchUrlError,
              ),
              const SizedBox(height: 6),
              Text(
                'Optional SearXNG-compatible JSON endpoint. When empty, '
                'approved queries use an OpenAI enrichment profile from Models '
                '(Responses API web_search_preview). Only the approved query '
                'string is ever sent.',
                style: ConsoleText.hint,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
