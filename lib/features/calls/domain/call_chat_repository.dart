import 'call_chat.dart';

/// Persistence seam for call chat threads (including web search approval cards).
abstract interface class CallChatRepository {
  List<CallChatMessage> listMessages(String sessionName);
  void saveMessage(CallChatMessage message);
  void updateMessage(CallChatMessage message);
  void clearSession(String sessionName);
}

/// In-memory fallback used before `AppDatabase` opens and in pure-Dart tests.
class MemoryCallChatRepository implements CallChatRepository {
  final Map<String, List<CallChatMessage>> _store =
      <String, List<CallChatMessage>>{};

  @override
  List<CallChatMessage> listMessages(String sessionName) =>
      List<CallChatMessage>.unmodifiable(
        _store[sessionName] ?? const <CallChatMessage>[],
      );

  @override
  void saveMessage(CallChatMessage message) {
    _store.putIfAbsent(message.sessionName, () => <CallChatMessage>[]).add(
      message,
    );
  }

  @override
  void updateMessage(CallChatMessage message) {
    final List<CallChatMessage>? list = _store[message.sessionName];
    if (list == null) return;
    final int index = list.indexWhere((CallChatMessage m) => m.id == message.id);
    if (index >= 0) {
      list[index] = message;
    }
  }

  @override
  void clearSession(String sessionName) {
    _store.remove(sessionName);
  }
}
