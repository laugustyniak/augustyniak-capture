import 'dart:io';

/// Mode of a call session rendered in the unified Calls workspace.
///
/// Today saved sessions use [saved]; [live] and [transcribing] reserve the same
/// workspace shape for live copilot calls and watch-folder auto-transcription.
enum CallSessionMode { saved, live, transcribing }

/// Origin of a session in the Calls library.
enum CallSessionSourceKind {
  recordedCall,
  liveSession,
  pendingFolder,
  otherMedia;

  String get label => switch (this) {
    CallSessionSourceKind.recordedCall => 'CALL',
    CallSessionSourceKind.liveSession => 'LIVE',
    CallSessionSourceKind.pendingFolder => 'PENDING',
    CallSessionSourceKind.otherMedia => 'MEDIA',
  };
}

/// One timestamped utterance inside a call transcript.
class CallSegment {
  const CallSegment({
    required this.id,
    required this.startSeconds,
    this.endSeconds,
    this.speaker,
    required this.text,
  });

  final int id;
  final double startSeconds;
  final double? endSeconds;
  final String? speaker;
  final String text;
}

/// Structured action item extracted by `augustyniak-calls` summarization.
class CallActionItem {
  const CallActionItem({
    required this.title,
    this.description,
    this.assignee,
    this.priority,
    this.dueDate,
    this.doneWhen,
    this.sourceText,
  });

  final String title;
  final String? description;
  final String? assignee;
  final String? priority;
  final String? dueDate;
  final String? doneWhen;
  final String? sourceText;
}

/// Timestamped rolling summary snapshot from a live copilot `board.json`.
class CallSummarySnapshot {
  const CallSummarySnapshot({
    required this.timestampSeconds,
    required this.summary,
  });

  final double timestampSeconds;
  final String summary;
}

/// Unified insights for both recorded calls (`summary.json`/`summary.md`) and
/// live copilot sessions (`board.json`).
class CallInsights {
  const CallInsights({
    this.title,
    this.tldr,
    this.summaryMarkdown,
    this.nextBestAction,
    this.nextBestActions = const <String>[],
    this.rollingSummaries = const <CallSummarySnapshot>[],
    this.participants = const <String>[],
    this.keyTopics = const <String>[],
    this.keyDecisions = const <String>[],
    this.openQuestions = const <String>[],
    this.actionItems = const <CallActionItem>[],
    this.tasks = const <String>[],
    this.markdownDocuments = const <String>[],
  });

  static const CallInsights empty = CallInsights();

  final String? title;
  final String? tldr;
  final String? summaryMarkdown;
  final String? nextBestAction;
  final List<String> nextBestActions;
  final List<CallSummarySnapshot> rollingSummaries;
  final List<String> participants;
  final List<String> keyTopics;
  final List<String> keyDecisions;
  final List<String> openQuestions;
  final List<CallActionItem> actionItems;
  final List<String> tasks;
  final List<String> markdownDocuments;

  bool get isEmpty =>
      (title == null || title!.trim().isEmpty) &&
      (tldr == null || tldr!.trim().isEmpty) &&
      (summaryMarkdown == null || summaryMarkdown!.trim().isEmpty) &&
      (nextBestAction == null || nextBestAction!.trim().isEmpty) &&
      nextBestActions.isEmpty &&
      rollingSummaries.isEmpty &&
      participants.isEmpty &&
      keyTopics.isEmpty &&
      keyDecisions.isEmpty &&
      openQuestions.isEmpty &&
      actionItems.isEmpty &&
      tasks.isEmpty &&
      markdownDocuments.isEmpty;
}

/// One playable audio file inside a session folder.
///
/// Recorded calls normally expose a single track (`audio.mp3` or fallback
/// audio); live copilot sessions expose `Me (mic)` and `Them (output)`.
class CallAudioTrack {
  const CallAudioTrack({required this.label, required this.filePath});

  final String label;
  final String filePath;
}

/// Summary row shown in the Calls library list.
class CallSessionSummary {
  const CallSessionSummary({
    required this.name,
    this.title,
    this.startedAt,
    this.startedAtRaw,
    this.durationSeconds,
    this.language,
    required this.sourceKind,
    this.mode = CallSessionMode.saved,
    required this.folderPath,
    this.hasAudio = false,
    this.snippet,
    this.matchedTimestampSeconds,
  });

  /// Stable identifier matching `sources.name` or folder name.
  final String name;
  final String? title;
  final DateTime? startedAt;
  final String? startedAtRaw;
  final double? durationSeconds;
  final String? language;
  final CallSessionSourceKind sourceKind;
  final CallSessionMode mode;
  final String folderPath;
  final bool hasAudio;
  final String? snippet;
  final double? matchedTimestampSeconds;

  String get displayTitle {
    final String? t = title?.trim();
    if (t != null && t.isNotEmpty) return t;
    return name;
  }
}

/// Full loaded session rendered inside the unified Calls workspace.
class CallSessionDetail {
  const CallSessionDetail({
    required this.summary,
    this.segments = const <CallSegment>[],
    this.plainTranscript,
    this.insights = CallInsights.empty,
    this.audioTracks = const <CallAudioTrack>[],
    this.videoPath,
    this.partialTranscript,
    this.progressLabel,
  });

  final CallSessionSummary summary;
  final List<CallSegment> segments;
  final String? plainTranscript;
  final CallInsights insights;
  final List<CallAudioTrack> audioTracks;
  final String? videoPath;

  /// Reserved for live copilot streaming text.
  final String? partialTranscript;

  /// Reserved for watch-folder / live processing state label.
  final String? progressLabel;

  /// Builds a bounded text representation of the transcript for chat prompts.
  String formatTranscriptForPrompt({int maxChars = 120000}) {
    final String raw;
    if (segments.isNotEmpty) {
      final StringBuffer buffer = StringBuffer();
      for (final CallSegment segment in segments) {
        final String ts = formatCallTimestamp(segment.startSeconds);
        final String speaker = (segment.speaker ?? '').trim();
        if (speaker.isNotEmpty) {
          buffer.writeln('[$ts] $speaker: ${segment.text}');
        } else {
          buffer.writeln('[$ts] ${segment.text}');
        }
      }
      raw = buffer.toString().trim();
    } else {
      raw = (plainTranscript ?? '').trim();
    }
    if (raw.length <= maxChars) return raw;
    return '${raw.substring(0, maxChars)}\n\n[Transcript truncated at $maxChars characters]';
  }
}

/// Device-local paths and optional search endpoint backing the Calls module.
class CallsLibraryConfig {
  const CallsLibraryConfig({
    this.indexDbPath = defaultIndexDbPath,
    this.callsDir = defaultCallsDir,
    this.liveDir = defaultLiveDir,
    this.archiveDir = defaultArchiveDir,
    this.webSearchUrl,
  });

  static const String defaultIndexDbPath =
      '/mnt/hdd/data/processed/augustyniak-calls/transcripts.sqlite';
  static const String defaultCallsDir = '~/Videos/calls';
  static const String defaultLiveDir = '/mnt/hdd/data/raw/augustyniak-calls/live';
  static const String defaultArchiveDir = '/mnt/readynas-data/calls';

  final String indexDbPath;
  final String callsDir;
  final String liveDir;
  final String archiveDir;
  final String? webSearchUrl;

  String get resolvedIndexDbPath => expandHomePath(indexDbPath);
  String get resolvedCallsDir => expandHomePath(callsDir);
  String get resolvedLiveDir => expandHomePath(liveDir);
  String get resolvedArchiveDir => expandHomePath(archiveDir);

  /// Sibling legacy prompt-history database written by `augustyniak-calls` web.
  String get resolvedLegacyAnalysesDbPath {
    final String db = resolvedIndexDbPath;
    final int dot = db.lastIndexOf('.');
    final int slash = db.lastIndexOf(Platform.pathSeparator);
    final String stem = dot > slash ? db.substring(0, dot) : db;
    return '$stem.analyses.sqlite3';
  }

  static String expandHomePath(String raw) {
    final String trimmed = raw.trim();
    if (trimmed == '~' || trimmed.startsWith('~/')) {
      final String? home =
          Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
      if (home != null && home.isNotEmpty) {
        return trimmed == '~' ? home : '$home${trimmed.substring(1)}';
      }
    }
    return trimmed;
  }
}

/// Formats seconds as `MM:SS` or `H:MM:SS`, matching `augustyniak-calls`.
String formatCallTimestamp(double seconds) {
  final int total = seconds.isFinite && seconds > 0 ? seconds.floor() : 0;
  final int hours = total ~/ 3600;
  final int minutes = (total % 3600) ~/ 60;
  final int secs = total % 60;
  final String mm = minutes.toString().padLeft(2, '0');
  final String ss = secs.toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
}
