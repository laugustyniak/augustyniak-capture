import 'call_chat.dart';
import 'call_session.dart';

/// Result of scanning the Calls library (SQLite index + live + pending folders).
class CallsLibrarySnapshot {
  const CallsLibrarySnapshot({
    required this.sessions,
    this.indexAvailable = true,
    this.indexWarning,
  });

  final List<CallSessionSummary> sessions;
  final bool indexAvailable;
  final String? indexWarning;
}

/// Read-only seam over saved `augustyniak-calls` sessions.
abstract interface class CallsRepository {
  Future<CallsLibrarySnapshot> listSessions({
    String query = '',
    DateTime? fromDate,
    DateTime? toDate,
    CallSessionSourceKind? kindFilter,
  });

  Future<CallSessionDetail?> loadSession(String name);

  /// Reads a `.md`/`.markdown` file contained inside [folderPath].
  /// Returns null when the file does not exist or escapes [folderPath].
  Future<String?> readMarkdownDocument(String folderPath, String relativePath);

  /// Read-only entries from sibling `transcripts.analyses.sqlite3`, if present.
  List<CallChatMessage> loadLegacyAnalyses(String sessionName);
}

class EmptyCallsRepository implements CallsRepository {
  const EmptyCallsRepository();

  @override
  Future<CallsLibrarySnapshot> listSessions({
    String query = '',
    DateTime? fromDate,
    DateTime? toDate,
    CallSessionSourceKind? kindFilter,
  }) async => const CallsLibrarySnapshot(
    sessions: <CallSessionSummary>[],
    indexAvailable: false,
    indexWarning: 'Calls library is not configured.',
  );

  @override
  Future<CallSessionDetail?> loadSession(String name) async => null;

  @override
  Future<String?> readMarkdownDocument(
    String folderPath,
    String relativePath,
  ) async => null;

  @override
  List<CallChatMessage> loadLegacyAnalyses(String sessionName) =>
      const <CallChatMessage>[];
}
