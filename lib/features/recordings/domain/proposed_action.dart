/// The next step the enrichment model proposes for a capture.
///
/// Red-tests stub (#468 F1): the behaviour arrives with the implementation
/// commit.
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

  static const int maxReasonChars = 200;

  static ProposedAction? fromName(Object? name) => null;

  static String? clampReason(String? reason) => null;
}

/// How sure the model is of its [ProposedAction].
enum ProposedConfidence {
  low,
  medium,
  high;

  static ProposedConfidence? tryName(Object? name) => null;

  bool atLeast(ProposedConfidence min) => false;
}
