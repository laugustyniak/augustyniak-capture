import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../../core/http/bounded_client.dart';
import '../../../core/http/provider_failure.dart';
import '../../../core/http/transport_guard.dart';
import '../../costs/domain/usage_parsing.dart';
import '../../settings/domain/provider_profile.dart';
import '../domain/call_chat.dart';
import '../domain/web_search_service.dart';
import 'http_call_chat_service.dart';

/// Queries a configured SearXNG-style JSON search endpoint with only the
/// user-approved query string.
class SearxngWebSearchService implements WebSearchService {
  SearxngWebSearchService({required this.baseUrl, http.Client? client})
    : _client = BoundedClient(client ?? http.Client(), maxBytes: maxResponseBytes);

  static const int maxResponseBytes = 2 << 20;

  final String baseUrl;
  final http.Client _client;

  @override
  bool get isAvailable {
    final Uri? uri = Uri.tryParse(baseUrl.trim());
    return uri != null && uri.hasScheme && providerEndpointIsAllowed(uri);
  }

  @override
  String? get unavailableReason => isAvailable
      ? null
      : 'Configured web search URL is invalid or uses insecure public HTTP.';

  @override
  Future<List<WebSearchResultItem>> search(String approvedQuery) async {
    final String query = approvedQuery.trim();
    if (query.isEmpty) {
      throw ArgumentError('Approved search query must not be empty.');
    }
    final Uri? base = Uri.tryParse(baseUrl.trim());
    if (base == null || !base.hasScheme || !providerEndpointIsAllowed(base)) {
      throw StateError(unavailableReason ?? 'Web search URL is invalid.');
    }

    final Map<String, String> params = Map<String, String>.from(
      base.queryParameters,
    );
    params['q'] = query;
    params.putIfAbsent('format', () => 'json');
    final Uri requestUri = base.replace(queryParameters: params);

    final http.Response response = await _client
        .get(requestUri, headers: const <String, String>{'Accept': 'application/json'})
        .timeout(const Duration(seconds: 25));

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(
        describeProviderFailure('Web search', response.statusCode, response.body),
      );
    }

    final dynamic decoded = jsonDecode(utf8.decode(response.bodyBytes));
    final List<WebSearchResultItem> items = <WebSearchResultItem>[];
    if (decoded is Map && decoded['results'] is List<dynamic>) {
      for (final dynamic raw in decoded['results'] as List<dynamic>) {
        if (raw is! Map) continue;
        final String url = (raw['url'] as String?)?.trim() ?? '';
        final String title = (raw['title'] as String?)?.trim() ?? url;
        final String snippet =
            ((raw['content'] ?? raw['snippet'] ?? '') as Object).toString().trim();
        if (url.isEmpty && title.isEmpty) continue;
        items.add(WebSearchResultItem(title: title, url: url, snippet: snippet));
        if (items.length >= 6) break;
      }
    }
    return items;
  }
}

/// Runs an approved web query via OpenAI's Responses API `web_search_preview`.
///
/// Receives **only** the approved query string — never the call transcript.
class OpenAiResponsesWebSearchService implements WebSearchService {
  OpenAiResponsesWebSearchService({
    required this.profile,
    http.Client? client,
    this.onUsage,
    this.sessionName = 'web-search',
  }) : _client = BoundedClient(client ?? http.Client(), maxBytes: maxResponseBytes);

  static const int maxResponseBytes = 4 << 20;
  static final Uri responsesEndpoint = Uri.parse(
    'https://api.openai.com/v1/responses',
  );

  final ProviderProfile profile;
  final http.Client _client;
  final CallChatUsageRecorder? onUsage;
  final String sessionName;

  static bool isOpenAiProfile(ProviderProfile profile) {
    final Uri? uri = Uri.tryParse(profile.endpoint.trim());
    final String host = uri?.host.toLowerCase() ?? '';
    return host == 'api.openai.com' && profile.usableBearerToken != null;
  }

  @override
  bool get isAvailable => isOpenAiProfile(profile);

  @override
  String? get unavailableReason => isAvailable
      ? null
      : 'OpenAI web search requires an OpenAI profile with an API token.';

  @override
  Future<List<WebSearchResultItem>> search(String approvedQuery) async {
    final String query = approvedQuery.trim();
    if (query.isEmpty) {
      throw ArgumentError('Approved search query must not be empty.');
    }
    final String? token = profile.usableBearerToken;
    if (token == null) {
      throw StateError('OpenAI API token is unavailable.');
    }

    final String model = (profile.model ?? '').trim().isNotEmpty
        ? profile.model!.trim()
        : 'gpt-4o-mini';

    final Map<String, dynamic> payload = <String, dynamic>{
      'model': model,
      'tools': <Map<String, String>>[
        <String, String>{'type': 'web_search_preview'},
      ],
      'input':
          'Search the web for the following query and return concise factual '
          'findings with source citations:\n$query',
    };

    final http.Response response = await _client
        .post(
          responsesEndpoint,
          headers: <String, String>{
            'content-type': 'application/json; charset=utf-8',
            'Authorization': 'Bearer $token',
          },
          body: utf8.encode(jsonEncode(payload)),
        )
        .timeout(const Duration(seconds: 60));

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(
        describeProviderFailure(
          'OpenAI web search',
          response.statusCode,
          response.body,
        ),
      );
    }

    final dynamic decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('OpenAI web search response is invalid.');
    }

    final MeasuredUsage usage = parseUsage(decoded);
    if (!usage.isEmpty) {
      onUsage?.call(
        sessionName: sessionName,
        provider: responsesEndpoint.host,
        model: model,
        usage: usage,
      );
    }

    final List<WebSearchResultItem> items = <WebSearchResultItem>[];
    final Set<String> seenUrls = <String>{};
    final StringBuffer fallbackText = StringBuffer();

    final dynamic output = decoded['output'];
    if (output is List<dynamic>) {
      for (final dynamic block in output) {
        if (block is! Map) continue;
        final dynamic contentList = block['content'];
        if (contentList is! List<dynamic>) continue;
        for (final dynamic part in contentList) {
          if (part is! Map) continue;
          final String text = (part['text'] as String?)?.trim() ?? '';
          if (text.isNotEmpty) {
            if (fallbackText.isNotEmpty) fallbackText.writeln();
            fallbackText.write(text);
          }
          final dynamic annotations = part['annotations'];
          if (annotations is List<dynamic>) {
            for (final dynamic ann in annotations) {
              if (ann is! Map || ann['type'] != 'url_citation') continue;
              final String url = (ann['url'] as String?)?.trim() ?? '';
              if (url.isEmpty || !seenUrls.add(url)) continue;
              final String title = (ann['title'] as String?)?.trim() ?? url;
              items.add(
                WebSearchResultItem(
                  title: title,
                  url: url,
                  snippet: _extractSnippet(text, ann),
                ),
              );
            }
          }
        }
      }
    }

    if (items.isEmpty && fallbackText.isNotEmpty) {
      items.add(
        WebSearchResultItem(
          title: 'Web search summary',
          url: '',
          snippet: fallbackText.toString().trim(),
        ),
      );
    }
    return items;
  }

  static String _extractSnippet(String fullText, Map<dynamic, dynamic> ann) {
    final int? start = (ann['start_index'] as num?)?.toInt();
    if (fullText.isEmpty) return '';
    if (start != null && start > 0 && start <= fullText.length) {
      final int lo = (start - 140).clamp(0, fullText.length);
      final int hi = (start + 80).clamp(0, fullText.length);
      return fullText.substring(lo, hi).replaceAll(RegExp(r'\s+'), ' ').trim();
    }
    return fullText.length <= 220
        ? fullText
        : '${fullText.substring(0, 220).trimRight()}…';
  }
}

/// Chooses the configured JSON search URL first, then an OpenAI enrichment
/// profile's Responses API `web_search_preview`, else [DisabledWebSearchService].
WebSearchService resolveWebSearchService({
  required String? configuredSearchUrl,
  required List<ProviderProfile> enrichmentProfiles,
  ProviderProfile? selectedProfile,
  http.Client? client,
  CallChatUsageRecorder? onUsage,
  String sessionName = 'web-search',
}) {
  final String trimmedUrl = (configuredSearchUrl ?? '').trim();
  if (trimmedUrl.isNotEmpty) {
    final SearxngWebSearchService searx = SearxngWebSearchService(
      baseUrl: trimmedUrl,
      client: client,
    );
    if (searx.isAvailable) return searx;
    return DisabledWebSearchService(searx.unavailableReason);
  }

  if (selectedProfile != null &&
      OpenAiResponsesWebSearchService.isOpenAiProfile(selectedProfile)) {
    return OpenAiResponsesWebSearchService(
      profile: selectedProfile,
      client: client,
      onUsage: onUsage,
      sessionName: sessionName,
    );
  }

  for (final ProviderProfile profile in enrichmentProfiles) {
    if (OpenAiResponsesWebSearchService.isOpenAiProfile(profile)) {
      return OpenAiResponsesWebSearchService(
        profile: profile,
        client: client,
        onUsage: onUsage,
        sessionName: sessionName,
      );
    }
  }

  return const DisabledWebSearchService();
}
