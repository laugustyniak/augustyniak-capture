import '../../settings/domain/provider_profile.dart';
import 'call_chat.dart';
import 'call_session.dart';

/// Response from a call chat turn, optionally carrying a proposed web query.
///
/// A proposed query is never executed automatically — the UI renders it as an
/// approval card until the user confirms.
class CallChatReply {
  const CallChatReply({
    required this.answer,
    this.proposedWebQuery,
    this.proposedWebReason,
  });

  final String answer;
  final String? proposedWebQuery;
  final String? proposedWebReason;
}

/// Seam for multi-turn chat grounded in a call session's transcript & insights.
abstract interface class CallChatService {
  Future<CallChatReply> reply({
    required CallSessionDetail session,
    required List<CallChatMessage> history,
    required String userMessage,
    required ProviderProfile profile,
    List<WebSearchResultItem>? approvedWebResults,
    String? approvedWebQuery,
  });
}

class DisabledCallChatService implements CallChatService {
  const DisabledCallChatService();

  @override
  Future<CallChatReply> reply({
    required CallSessionDetail session,
    required List<CallChatMessage> history,
    required String userMessage,
    required ProviderProfile profile,
    List<WebSearchResultItem>? approvedWebResults,
    String? approvedWebQuery,
  }) async {
    throw StateError('Call chat is not configured.');
  }
}
