/// Author role of a persisted call chat message.
enum CallChatRole {
  user,
  assistant,
  webSearch;

  static CallChatRole fromName(String? raw) =>
      CallChatRole.values.asNameMap()[raw] ?? CallChatRole.assistant;
}

/// Approval state for a proposed web search query.
enum WebSearchProposalStatus {
  pending,
  approved,
  dismissed,
  failed;

  static WebSearchProposalStatus fromName(String? raw) =>
      WebSearchProposalStatus.values.asNameMap()[raw] ??
      WebSearchProposalStatus.pending;
}

/// Single result returned by an approved web search query.
class WebSearchResultItem {
  const WebSearchResultItem({
    required this.title,
    required this.url,
    required this.snippet,
  });

  final String title;
  final String url;
  final String snippet;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'title': title,
    'url': url,
    'snippet': snippet,
  };

  factory WebSearchResultItem.fromJson(Map<String, dynamic> json) =>
      WebSearchResultItem(
        title: json['title'] as String? ?? '',
        url: json['url'] as String? ?? '',
        snippet: json['snippet'] as String? ?? '',
      );
}

/// An explicit, approval-gated web search query attached to a chat message.
class WebSearchProposal {
  const WebSearchProposal({
    required this.query,
    this.reason,
    this.status = WebSearchProposalStatus.pending,
    this.results = const <WebSearchResultItem>[],
    this.error,
  });

  final String query;
  final String? reason;
  final WebSearchProposalStatus status;
  final List<WebSearchResultItem> results;
  final String? error;

  WebSearchProposal copyWith({
    String? query,
    String? reason,
    WebSearchProposalStatus? status,
    List<WebSearchResultItem>? results,
    String? error,
    bool clearError = false,
  }) {
    return WebSearchProposal(
      query: query ?? this.query,
      reason: reason ?? this.reason,
      status: status ?? this.status,
      results: results ?? this.results,
      error: clearError ? null : (error ?? this.error),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'query': query,
    if (reason != null && reason!.isNotEmpty) 'reason': reason,
    'status': status.name,
    if (results.isNotEmpty)
      'results': results.map((WebSearchResultItem r) => r.toJson()).toList(),
    if (error != null && error!.isNotEmpty) 'error': error,
  };

  factory WebSearchProposal.fromJson(Map<String, dynamic> json) {
    final dynamic rawResults = json['results'];
    final List<WebSearchResultItem> parsedResults = <WebSearchResultItem>[];
    if (rawResults is List<dynamic>) {
      for (final dynamic item in rawResults) {
        if (item is Map<String, dynamic>) {
          parsedResults.add(WebSearchResultItem.fromJson(item));
        } else if (item is Map) {
          parsedResults.add(
            WebSearchResultItem.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    return WebSearchProposal(
      query: json['query'] as String? ?? '',
      reason: json['reason'] as String?,
      status: WebSearchProposalStatus.fromName(json['status'] as String?),
      results: parsedResults,
      error: json['error'] as String?,
    );
  }
}

/// One persisted message in a call's chat thread.
class CallChatMessage {
  const CallChatMessage({
    required this.id,
    required this.sessionName,
    required this.role,
    required this.content,
    required this.createdAt,
    this.model,
    this.profileName,
    this.webSearch,
    this.isLegacyAnalysis = false,
  });

  final String id;
  final String sessionName;
  final CallChatRole role;
  final String content;
  final DateTime createdAt;
  final String? model;
  final String? profileName;
  final WebSearchProposal? webSearch;

  /// True for read-only entries loaded from `transcripts.analyses.sqlite3`.
  final bool isLegacyAnalysis;

  CallChatMessage copyWith({
    String? content,
    WebSearchProposal? webSearch,
    bool clearWebSearch = false,
  }) {
    return CallChatMessage(
      id: id,
      sessionName: sessionName,
      role: role,
      content: content ?? this.content,
      createdAt: createdAt,
      model: model,
      profileName: profileName,
      webSearch: clearWebSearch ? null : (webSearch ?? this.webSearch),
      isLegacyAnalysis: isLegacyAnalysis,
    );
  }
}
