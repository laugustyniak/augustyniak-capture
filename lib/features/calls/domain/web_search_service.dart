import 'call_chat.dart';

/// Explicit-approval web search seam.
///
/// Contract: [search] accepts **only** the user-approved query string — never
/// the call transcript, session metadata, or chat history.
abstract interface class WebSearchService {
  bool get isAvailable;
  String? get unavailableReason;
  Future<List<WebSearchResultItem>> search(String approvedQuery);
}

class DisabledWebSearchService implements WebSearchService {
  const DisabledWebSearchService([
    this.unavailableReason =
        'No web search backend configured. Set a search JSON URL in Config '
        '(e.g., SearXNG) or configure an OpenAI enrichment profile in Models.',
  ]);

  @override
  bool get isAvailable => false;

  @override
  final String? unavailableReason;

  @override
  Future<List<WebSearchResultItem>> search(String approvedQuery) async {
    throw StateError(unavailableReason ?? 'Web search is unavailable.');
  }
}
