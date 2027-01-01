import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../domain/call_chat.dart';
import '../domain/call_chat_repository.dart';

/// SQLite-backed persistence for call chat threads inside Capture's `AppDatabase`.
class SqliteCallChatRepository implements CallChatRepository {
  SqliteCallChatRepository(this._db);

  final Database _db;

  static void createTable(Database db) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS call_chat_messages (
        id TEXT PRIMARY KEY,
        session_name TEXT NOT NULL,
        role TEXT NOT NULL,
        content TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        model TEXT,
        profile_name TEXT,
        web_search_json TEXT
      );
    ''');
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_call_chat_session
      ON call_chat_messages(session_name, created_at ASC);
    ''');
  }

  @override
  List<CallChatMessage> listMessages(String sessionName) {
    final ResultSet rows = _db.select(
      'SELECT id, session_name, role, content, created_at, model, profile_name, web_search_json '
      'FROM call_chat_messages WHERE session_name = ? ORDER BY created_at ASC, rowid ASC',
      <Object?>[sessionName],
    );
    final List<CallChatMessage> messages = <CallChatMessage>[];
    for (final Row row in rows) {
      WebSearchProposal? proposal;
      final String? wsJson = row['web_search_json'] as String?;
      if (wsJson != null && wsJson.trim().isNotEmpty) {
        try {
          final dynamic decoded = jsonDecode(wsJson);
          if (decoded is Map<String, dynamic>) {
            proposal = WebSearchProposal.fromJson(decoded);
          } else if (decoded is Map) {
            proposal = WebSearchProposal.fromJson(
              Map<String, dynamic>.from(decoded),
            );
          }
        } on FormatException {
          proposal = null;
        }
      }
      messages.add(
        CallChatMessage(
          id: row['id'] as String,
          sessionName: row['session_name'] as String,
          role: CallChatRole.fromName(row['role'] as String?),
          content: row['content'] as String,
          createdAt: DateTime.fromMillisecondsSinceEpoch(
            row['created_at'] as int,
            isUtc: true,
          ),
          model: row['model'] as String?,
          profileName: row['profile_name'] as String?,
          webSearch: proposal,
        ),
      );
    }
    return messages;
  }

  @override
  void saveMessage(CallChatMessage message) {
    _db.execute(
      '''
      INSERT OR REPLACE INTO call_chat_messages
      (id, session_name, role, content, created_at, model, profile_name, web_search_json)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      <Object?>[
        message.id,
        message.sessionName,
        message.role.name,
        message.content,
        message.createdAt.toUtc().millisecondsSinceEpoch,
        message.model,
        message.profileName,
        message.webSearch == null
            ? null
            : jsonEncode(message.webSearch!.toJson()),
      ],
    );
  }

  @override
  void updateMessage(CallChatMessage message) {
    _db.execute(
      '''
      UPDATE call_chat_messages
      SET content = ?, model = ?, profile_name = ?, web_search_json = ?
      WHERE id = ?
      ''',
      <Object?>[
        message.content,
        message.model,
        message.profileName,
        message.webSearch == null
            ? null
            : jsonEncode(message.webSearch!.toJson()),
        message.id,
      ],
    );
  }

  @override
  void clearSession(String sessionName) {
    _db.execute(
      'DELETE FROM call_chat_messages WHERE session_name = ?',
      <Object?>[sessionName],
    );
  }
}
