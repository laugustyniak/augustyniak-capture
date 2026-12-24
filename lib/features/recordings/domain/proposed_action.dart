/// The next step the enrichment model proposes for a capture.
///
/// A **suggestion stored as a fact**, never an instruction: nothing here
/// launches anything. Null on a capture means "never proposed" (enrichment
/// never ran, or the reply did not answer); [review] means the model looked and
/// could not place it. The switchboard policy may map some values to a route.
enum ProposedAction {
  file,
  vaultNote,
  draft,
  later,
  agent,
  command,
  research,
  ownTask,
  calendar,
  replyDraft,
  followUp,
  organisation,
  noise,
  review;

  /// Longest stored reason, ellipsis included.
  static const int maxReasonChars = 200;

  /// Null for a non-string — nothing was answered. Any string that names no
  /// value (including blank) is [review]: the model answered, and nothing fits,
  /// which also keeps a value from a newer build readable.
  static ProposedAction? fromName(Object? name) {
    if (name is! String) return null;
    return ProposedAction.values.asNameMap()[name.trim()] ?? review;
  }

  /// The one clamp the parser and `fromJson` share, so a stored reason survives
  /// a reload unchanged. Non-string or blank -> null, trimmed, at most [maxReasonChars]
  /// characters counting the ellipsis.
  static String? clampReason(Object? reason) {
    if (reason is! String) return null;
    final String trimmed = reason.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.length <= maxReasonChars) return trimmed;
    return '${trimmed.substring(0, maxReasonChars - 1)}\u2026';
  }

  /// What the prompt tells the model this value means.
  String get description => switch (this) {
    file => 'file it as a note in the project',
    vaultNote => 'keep as durable reference material in the notes vault',
    draft => 'turn it into a draft of something to write',
    later => 'nothing to do now; resurface it later',
    agent => 'hand it to a coding agent to work on',
    command => 'send it to the Command host as a brief',
    research => 'look something up before acting',
    ownTask => 'a task for the user to do themselves',
    calendar => 'it belongs on the calendar',
    replyDraft => 'draft a reply to someone',
    followUp => 'follow up with someone later',
    organisation => 'tidy or reorganise existing material',
    noise => 'not worth keeping',
    review => 'the user should look at it first',
  };
}

/// How sure the model is of its [ProposedAction].
enum ProposedConfidence {
  low,
  medium,
  high;

  /// Unknown or non-string -> null: no confidence is not a neutral rank.
  static ProposedConfidence? tryName(Object? name) {
    if (name is! String) return null;
    return ProposedConfidence.values.asNameMap()[name.trim().toLowerCase()];
  }

  bool atLeast(ProposedConfidence min) => index >= min.index;
}
