import 'capture_category.dart';
import 'capture_type.dart';
import 'route_record.dart';

/// Everything a destination needs to write a capture down, flattened off the
/// `Recording` so this layer does not depend on the whole item — and so a
/// router can be tested without building one.
class RoutedCapture {
  const RoutedCapture({
    required this.id,
    required this.projectId,
    required this.title,
    required this.body,
    required this.capturedAt,
    required this.type,
    this.rawTitle,
    this.summary,
    this.instruction,
    this.category,
    this.tags = const <String>[],
    this.sourceFiles = const <String>[],
    this.deliveries = 0,
  });

  /// The capture's own id.
  ///
  /// It was deliberately absent while `inbox.md` was the only destination — an
  /// inbox entry has no identity to keep — and it is here now because a second
  /// destination needs one: the control plane keys a brief on `capture_id` so
  /// that a retried delivery updates the brief it already has rather than
  /// filing a second one. `AgentHandoffRequest.captureId` now reads through to
  /// this rather than carrying its own copy.
  final String id;

  final String? projectId;

  /// What was captured — dictation, an upload, a photograph, a typed note.
  ///
  /// Required rather than defaulted, unlike every persisted type in this app.
  /// `CaptureType.fromName` defaults because it reads rows written before the
  /// field existed and has to answer *something*; this object is built fresh on
  /// every delivery, so a default here could only ever mean "the caller forgot",
  /// and the value it would invent — `audioRecording` — is the one that reads
  /// as a plain fact rather than as a gap. A brief claiming a typed note was
  /// dictated is worse than a brief that will not compile.
  final CaptureType type;

  /// Already resolved by the caller — the item's own title when it has one, and
  /// the card's fallback name when it does not. A destination must never have
  /// to reimplement that cascade.
  final String title;

  /// The capture's own title, before [title]'s fallback cascade — null or
  /// blank when it has none. A destination with a title of its own to fill
  /// (a task board) wants to tell "named by the user or the model" from "a
  /// generated `Voice note · 17:09` label".
  final String? rawTitle;

  /// How many times this capture was already delivered (its routes so far).
  ///
  /// Zero for the first send and for every retry of it, since a failed
  /// delivery appends no route. A destination that deduplicates by key uses it
  /// to tell "the same send, again" from "a follow-up after REPLY".
  final int deliveries;

  /// The processor output: transcript, OCR text, or the note body.
  final String body;

  final DateTime capturedAt;
  final String? summary;

  /// The capture rewritten as an instruction (#281), only while it still
  /// describes [body]; null otherwise. What an agent is asked to do, ahead of
  /// the raw [body] — see `capturePrompt`.
  final String? instruction;

  final CaptureCategory? category;
  final List<String> tags;

  /// Where the capture's source artifacts live on this device, one per
  /// segment, in segment order.
  ///
  /// [body] is what was *read* from them — OCR of a screenshot, a transcript —
  /// and for an image that is a lossy summary of the thing itself. A
  /// destination that hands the capture to an agent names these so the agent
  /// can open the original. Empty means none is known, and a destination then
  /// writes nothing about sources rather than an empty list.
  final List<String> sourceFiles;
}

/// Sends a capture somewhere outside the queue.
///
/// A seam for the same reason as `ClipboardSink` and `EnrichmentContextSource`:
/// the real implementation writes to the user's disk, and the pure-Dart suites
/// must be able to exercise the controller without touching one. The default
/// can route nothing, so an install that has configured no project behaves
/// exactly as it did before this existed.
abstract interface class CaptureRouter {
  /// Whether this capture has anywhere to go.
  ///
  /// Synchronous on purpose: the card gates its button on this inside `build`,
  /// and an async answer would mean either a flickering button or a probe on
  /// every frame. Destinations are configuration, not state — the answer only
  /// changes when a project does.
  bool canRoute(String? projectId);

  /// The destination [route] would actually deliver this capture to, or null
  /// when it would deliver nowhere. A read-only question over the same
  /// decision [route] makes — it never delivers — so a surface that proposes a
  /// destination offers only one the entry point will perform.
  RouteKind? resolvedKind(RoutedCapture capture);

  /// Throws on failure. The caller marks nothing and records nothing when it
  /// does: a half-delivered capture that had been ticked off as routed is the
  /// one outcome worse than a capture that was never routed at all.
  Future<RouteRecord> route(RoutedCapture capture);
}

class DisabledCaptureRouter implements CaptureRouter {
  const DisabledCaptureRouter();

  @override
  bool canRoute(String? projectId) => false;

  @override
  RouteKind? resolvedKind(RoutedCapture capture) => null;

  @override
  Future<RouteRecord> route(RoutedCapture capture) async {
    throw const CaptureRoutingUnavailableException();
  }
}

class CaptureRoutingUnavailableException implements Exception {
  const CaptureRoutingUnavailableException();

  @override
  String toString() =>
      'This capture has no destination — assign it to a project first.';
}
