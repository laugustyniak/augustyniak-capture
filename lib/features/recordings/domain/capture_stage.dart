/// Where a finished take is on its way to the clipboard, as shown after a
/// quick record.
enum CaptureStage {
  saved('Saved'),
  transcribing('Transcribing…'),
  rewriting('Rewriting into an instruction…'),
  transcribed('Transcribed'),
  copied('Copied'),
  failed('Transcription failed');

  const CaptureStage(this.label);

  final String label;
}
