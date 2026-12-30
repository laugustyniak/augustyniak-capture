import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';
import 'package:uuid/uuid.dart';

import '../../costs/domain/usage_event.dart';
import '../../command/domain/command_client.dart';
import '../../command/domain/outcome_review.dart';
import '../../costs/domain/usage_parsing.dart';
import '../../costs/domain/usage_sink.dart';
import '../../enrichment/domain/embedding_service.dart';
import '../../enrichment/domain/enrichment_context.dart';
import '../../enrichment/domain/enrichment_result.dart';
import '../../enrichment/domain/enrichment_service.dart';
import '../../enrichment/domain/priorities_note.dart';
import '../../enrichment/domain/transcript_cleaner.dart';
import '../../enrichment/domain/instruction_writer.dart';
import '../../logs/domain/log_event.dart';
import '../../processing/data/ocr_service.dart';
import '../../processing/data/video_audio_extractor.dart';
import '../../processing/data/video_poster_extractor.dart';
import '../../processing/domain/processor.dart';
import '../../processing/domain/processor_registry.dart';
import '../../../core/database/app_database.dart';
import '../../../core/sync/cloud_sync_coordinator.dart';
import '../../../core/sync/sync_path_policy.dart';
import '../../auth/domain/auth_gateway.dart';
import '../../auth/domain/auth_identity.dart';
import '../../clipboard/data/clipboard_repository.dart';
import '../../settings/domain/audio_config.dart';
import '../../settings/domain/session_host.dart';
import '../../sync/data/repository_sync_applier.dart';
import '../../sync/data/sqlite_media_quarantine.dart';
import '../../sync/data/sync_rows_store.dart';
import '../../sync/domain/media_sync.dart';
import '../../sync/domain/sync_binding.dart';
import '../../sync/domain/sync_engine.dart';
import '../../sync/domain/sync_row_codec.dart';
import '../../sync/domain/sync_snapshot.dart';
import '../../sync/domain/sync_table.dart';
import '../../sync/domain/sync_transport.dart';
import '../../transcription/data/transcription_service.dart';
import '../../transcription/domain/live_transcription.dart';
import '../../transcription/domain/transcription_limits.dart';
import '../data/media_importer.dart';
import '../data/media_picker.dart';
import '../data/recordings_repository.dart';
import '../data/revisions_repository.dart';
import '../data/wav_stream_writer.dart';
import '../../projects/data/projects_repository.dart';
import '../../projects/data/native_agent_jobs.dart';
import '../../projects/domain/agent_session_launcher.dart'
    show attachCommandFor;
import '../../projects/domain/project.dart';
import '../data/agent_artifact_scanner.dart';
import '../data/vault_connection_analyzer.dart';
import '../data/capture_history.dart';
import '../domain/agent_artifact.dart';
import '../domain/connection_reasoner.dart';
import '../data/source_content_hasher.dart';
import '../domain/agent_handoff.dart';
import '../domain/capture_category.dart';
import '../domain/capture_priority.dart';
import '../domain/stale_rank.dart';
import '../domain/capture_segment.dart';
import '../domain/capture_draft.dart';
import '../domain/capture_instruction.dart';
import '../domain/commitment.dart';
import '../domain/cleanup_proposal.dart';
import '../domain/related_captures.dart';
import '../domain/capture_type.dart';
import '../domain/clipboard_sink.dart';
import '../domain/capture_prompt.dart';
import '../domain/capture_router.dart';
import '../domain/capture_sender.dart';
import '../domain/media_opener.dart';
import '../domain/capture_session.dart';
import '../domain/capture_stage.dart';
import '../domain/note_vault.dart';
import '../domain/recording.dart';
import '../domain/camera_capture.dart';
import '../domain/screenshot_taker.dart';
import '../domain/upload_grouping.dart';
import '../domain/recording_revision.dart';
import '../domain/recording_tag.dart';
import '../domain/hermes_status_client.dart';
import '../domain/route_record.dart';
import '../domain/segment_ref.dart';
import '../domain/agent_decision.dart';
import '../domain/recording_version.dart';
import '../domain/suggested_route.dart';
import '../../switchboard/domain/capture_facts.dart';
import '../../switchboard/domain/capture_policy.dart';
import '../../switchboard/domain/context_facts.dart';
import '../../switchboard/domain/decision.dart';
import '../../switchboard/domain/decision_log.dart';
// Same layer, not a widget import: `displayNameFor` is the one definition of
// what an untitled capture is called, and a destination heading must not be
// allowed to drift from what the card shows.
import '../../gamification/presentation/gamification_controller.dart';
import '../../momentum/domain/closure_event.dart';
import 'capture_draft_controller.dart';
import 'card_parts.dart';

class RecordingsController extends ChangeNotifier {
  RecordingsController({
    required RecordingsRepository repository,
    required TranscriptionService transcriptionService,
    EnrichmentService enrichmentService = const DisabledEnrichmentService(),
    EnrichmentContextSource enrichmentContextSource =
        const EmptyEnrichmentContextSource(),
    OcrService ocrService = const DisabledOcrService(),
    VideoAudioExtractor videoAudioExtractor =
        const UnavailableVideoAudioExtractor(),
    VideoPosterExtractor videoPosterExtractor =
        const UnavailableVideoPosterExtractor(),
    AudioConfig audioConfig = AudioConfig.defaults,
    LogSink logSink = const NoopLogSink(),
    UsageSink usageSink = const NoopUsageSink(),
    ClipboardSink clipboardSink = const NoopClipboardSink(),
    MediaOpener mediaOpener = const NoopMediaOpener(),
    CaptureRouter captureRouter = const DisabledCaptureRouter(),
    AgentHandoff agentHandoff = const DisabledAgentHandoff(),
    CapturePolicy capturePolicy = const DisabledCapturePolicy(),
    DecisionLog decisionLog = const NoopDecisionLog(),
    this.agentJobs,
    CaptureSender captureSender = const DisabledCaptureSender(),
    NoteVault noteVault = const DisabledNoteVault(),
    ConnectionReasoner connectionReasoner = const ReviewConnectionReasoner(),
    VaultConnectionAnalyzer connectionAnalyzer = const VaultConnectionAnalyzer(),
    CaptureSession captureSession = const NoopCaptureSession(),
    Project? Function(String projectId)? projectById,
    List<Project> Function()? projectsResolver,
    SessionHost Function()? sessionHostResolver,
    Directory? Function()? vaultDirectory,
    Directory? Function()? connectionVaultRoot,
    AgentArtifactScanner artifactScanner = const AgentArtifactScanner(),
    SourceContentHasher contentHasher = const SourceContentHasher(),
    RevisionsRepository? revisionsRepository,
    ProcessorRegistry? processorRegistry,
    MediaPicker? mediaPicker,
    ScreenshotTaker screenshotTaker = const UnavailableScreenshotTaker(),
    CameraCapture cameraCapture = const UnavailableCameraCapture(),
    AudioRecorder? recorder,
    AudioPlayer? player,
    GamificationController? gamificationController,
    ClosureLog closureLog = const NoopClosureLog(),
    CommandClient commandClient = const DisabledCommandClient(),
    HermesStatusClient hermesStatusClient = const DisabledHermesStatusClient(),
    String? Function()? commandBaseUrl,
    OutcomeNotifier outcomeNotifier = const NoopOutcomeNotifier(),
    OutcomeSpeaker outcomeSpeaker = const UnavailableOutcomeSpeaker(),
    // The Supabase sync seam — a resolver, never a snapshot, so a Config
    // change only affects a run started afterwards. All eight are null in
    // every existing call site and in every pure-Dart test, which is what
    // keeps Supabase sync out of the suites that build no database: `hasSupabase`
    // below is false whenever any of the seven it checks is missing.
    SyncTransport Function(String ownerId, LogSink log)? syncTransportResolver,
    AuthGateway? authGateway,
    ProjectsRepository? projectsRepository,
    ClipboardRepository? clipboardRepository,
    String? Function()? appVersion,
    Future<String?> Function()? syncDeviceId,
    bool Function()? syncClipboard,
    // `RepositorySyncApplier`'s only way to touch the live `ProjectsController`
    // — the same reason `deleteRecording` below is a bound callback rather
    // than a repository: a second writer against `ProjectsRepository`
    // underneath that controller is exactly the lost-write shape this
    // avoids. See `docs/architecture/sync.md`.
    Future<void> Function(List<Project> upserts)? applySyncedProjects,
    Future<void> Function(String id)? applySyncedProjectDelete,
    // Supabase Storage for capture media, built per run for the signed-in
    // user. Null keeps the media slot out entirely, like the seven above.
    MediaObjectStore Function(String ownerId)? mediaStoreResolver,
    // Which account this device's library belongs to (#206). Asked at the
    // top of every Supabase run, before either resolver above, so a paused
    // run makes no push, pull or Storage call. Null leaves runs ungated —
    // every pure-Dart test that predates the binding.
    Future<SyncGateDecision> Function(
      AuthIdentity identity, {
      required bool libraryIsEmpty,
    })?
    syncBindingGate,
    Duration recorderTimeout = const Duration(seconds: 8),
    // Live dictation (#481): a resolver, so a Models change reaches the next
    // take and never one already running. The default is Disabled, which keeps
    // every capture on the m4a path.
    LiveTranscriptionService Function()? liveTranscription,
    // How long a finished live take's processing waits for the provider's
    // result before falling back to the batch processor on the WAV.
    Duration liveResultTimeout = const Duration(seconds: 20),
    // Test seam: opens the live take's WAV, so a failing disk can be injected.
    @visibleForTesting
    Future<WavStreamWriter> Function(File file, {required int sampleRate})?
    liveWavOpener,
    // How long a hand edit waits before it is pushed, so a burst of field
    // edits is one sync run rather than one per blur.
    Duration editSyncDelay = const Duration(seconds: 2),
  }) : _recorderTimeout = recorderTimeout,
       _liveTranscription =
           liveTranscription ??
           (() => const DisabledLiveTranscriptionService()),
       _liveResultTimeout = liveResultTimeout,
       _liveWavOpener = liveWavOpener ?? _openLiveWav,
       _editSyncDelay = editSyncDelay,
       _repository = repository,
       _commandClient = commandClient,
       _hermesStatusClient = hermesStatusClient,
       _commandBaseUrl = commandBaseUrl,
       _outcomeNotifier = outcomeNotifier,
       _outcomeSpeaker = outcomeSpeaker,
       _revisionsRepository = revisionsRepository,
       _syncTransportResolver = syncTransportResolver,
       _authGateway = authGateway,
       _projectsRepository = projectsRepository,
       _clipboardRepository = clipboardRepository,
       _appVersion = appVersion,
       _syncDeviceId = syncDeviceId,
       _syncClipboard = syncClipboard,
       _applySyncedProjects = applySyncedProjects,
       _applySyncedProjectDelete = applySyncedProjectDelete,
       _mediaStoreResolver = mediaStoreResolver,
       _syncBindingGate = syncBindingGate,
       _history = CaptureHistory(
         revisionsRepository: revisionsRepository,
         closureLog: closureLog,
         projectById: projectById,
         logSink: logSink,
       ),
       _transcriptionService = transcriptionService,
       _enrichmentService = enrichmentService,
       _enrichmentContextSource = enrichmentContextSource,
       _ocrService = ocrService,
       _videoAudioExtractor = videoAudioExtractor,
       _videoPosterExtractor = videoPosterExtractor,
       _audioConfig = audioConfig,
       _logSink = logSink,
       _usageSink = usageSink,
       _clipboardSink = clipboardSink,
       _mediaOpener = mediaOpener,
       _captureRouter = captureRouter,
       _agentHandoff = agentHandoff,
       _capturePolicy = capturePolicy,
       _decisionLog = decisionLog,
       _captureSender = captureSender,
       _noteVault = noteVault,
       _connectionReasoner = connectionReasoner,
       _connectionAnalyzer = connectionAnalyzer,
       _captureSession = captureSession,
       _projectById = projectById,
       _projectsResolver = projectsResolver,
       _sessionHostResolver = sessionHostResolver,
       _vaultDirectory = vaultDirectory,
       _connectionVaultRoot = connectionVaultRoot,
       _artifactScanner = artifactScanner,
       _contentHasher = contentHasher,
       _mediaPicker = mediaPicker ?? const FilePickerMediaPicker(),
       _importer = MediaImporter(repository),
       _screenshotTaker = screenshotTaker,
       _cameraCapture = cameraCapture,
       _recorder = recorder ?? AudioRecorder(),
       _player = player ?? AudioPlayer(),
       _gamificationController = gamificationController {
    // The default registry resolves the services lazily, so the Models/Config
    // tabs can keep swapping them without rebuilding the registry.
    _registry =
        processorRegistry ??
        ProcessorRegistry.standard(
          transcriptionService: () => _transcriptionService,
          ocrService: () => _ocrService,
          videoAudioExtractor: () => _videoAudioExtractor,
        );
    // A multi-fragment capture is one listening session. Advance through its
    // audio segments before clearing the "now playing" marker.
    _playerCompleteSub = _player.onPlayerComplete.listen((_) {
      if (_disposed) return;
      unawaited(_advancePlayback());
    });
    try {
      _playerPositionSub = _player.onPositionChanged.listen((Duration position) {
        if (_disposed) return;
        _playbackPosition = _playbackSegmentOffset + position;
        notifyListeners();
      });
    } catch (_) {}
    try {
      _playerDurationSub = _player.onDurationChanged.listen((Duration duration) {
        if (_disposed) return;
        if (_playbackSegments.length <= 1) _playbackDuration = duration;
        notifyListeners();
      });
    } catch (_) {}
  }

  /// Shared native job store used by the handoff result and Projects tab.
  final NativeAgentJobs? agentJobs;

  final RecordingsRepository _repository;

  /// Null disables Supabase sync's `revisions` table entirely — same seam
  /// `CaptureHistory` holds, kept here too so `_performCloudSync` can hand it
  /// straight to `RepositorySyncApplier` without reaching into that class.
  final RevisionsRepository? _revisionsRepository;

  /// The Supabase sync seam. All eight are null unless the app shell wired
  /// them (Supabase initialised, both repositories built) — see the
  /// constructor's doc comment.
  final SyncTransport Function(String ownerId, LogSink log)?
      _syncTransportResolver;
  final AuthGateway? _authGateway;
  final ProjectsRepository? _projectsRepository;
  final ClipboardRepository? _clipboardRepository;
  final String? Function()? _appVersion;
  final Future<String?> Function()? _syncDeviceId;
  final bool Function()? _syncClipboard;
  final Future<void> Function(List<Project> upserts)? _applySyncedProjects;
  final Future<void> Function(String id)? _applySyncedProjectDelete;
  final MediaObjectStore Function(String ownerId)? _mediaStoreResolver;
  final Future<SyncGateDecision> Function(
    AuthIdentity identity, {
    required bool libraryIsEmpty,
  })?
  _syncBindingGate;

  /// What every mutation overwrote, and when each capture left the desk. Both
  /// are driven from [_update] and nowhere else — see [CaptureHistory] for why
  /// that single funnel is the whole design.
  final CaptureHistory _history;

  final GamificationController? _gamificationController;

  final LogSink _logSink;

  CloudSyncReport? _lastCloudSyncReport;
  Future<CloudSyncReport>? _cloudSyncInFlight;
  CloudSyncProgress? _currentCloudSyncProgress;
  final List<void Function(CloudSyncProgress)> _cloudSyncObservers = [];
  final Duration _editSyncDelay;
  Timer? _editSyncTimer;

  CloudSyncReport? get lastCloudSyncReport => _lastCloudSyncReport;

  /// Receives per-call usage. Ambient by design — see [UsageSink]. Defaults to
  /// a no-op so the pure-Dart suites need no database.
  final UsageSink _usageSink;
  final ClipboardSink _clipboardSink;
  final MediaOpener _mediaOpener;
  final CaptureRouter _captureRouter;

  /// Reads back what became of a delivery. The disabled default answers
  /// "not configured" and [refreshCommandOutcomes] then does nothing, which is
  /// the state of every install with no control plane.
  final CommandClient _commandClient;

  /// Reads back a Hermes task. Disabled by default, which makes
  /// [refreshCommandOutcomes] leave Hermes routes alone.
  final HermesStatusClient _hermesStatusClient;

  /// Briefs the control plane has said it no longer knows.
  ///
  /// In memory only, like `_enrichingIds` and `_closedIds`. A 404 is a claim
  /// about the *other* side's current state — a workspace can be registered
  /// again — so writing "never ask about this" into the capture would outlive
  /// the fact it records. Holding it for the session is what stops the poll
  /// retrying forever without making the decision permanent.
  final Set<String> _abandonedBriefs = <String>{};

  /// Where the control plane's own pages live, read live for the same reason
  /// the vault reads its directory through a callback: the address can change
  /// in Config at any time and the next tap must follow.
  final String? Function()? _commandBaseUrl;

  /// Single-flight, on the same rule as `_isDraining`: a foreground event and a
  /// pull-to-refresh land together often enough to matter, and two sweeps would
  /// both write the index.
  bool _refreshingOutcomes = false;

  /// Where a change into an attention state is announced — a best-effort
  /// sink, see `_announceOutcome`.
  final OutcomeNotifier _outcomeNotifier;

  /// Reads an outcome summary aloud for [listenToOutcome].
  final OutcomeSpeaker _outcomeSpeaker;

  /// Announcements still in flight, so a test can wait for them rather than
  /// sleep. Teardown never waits on them.
  final Set<Future<void>> _outcomeAnnouncements = <Future<void>>{};

  /// Whether [_outcomeSpeaker] answered available when [initialize] asked.
  /// False until then and whenever the probe fails, which hides the Listen
  /// control rather than offering one that can only fail.
  bool _canListenToOutcome = false;
  final CapturePolicy _capturePolicy;
  final DecisionLog _decisionLog;
  final AgentHandoff _agentHandoff;
  final CaptureSender _captureSender;
  final NoteVault _noteVault;
  ConnectionReasoner _connectionReasoner;
  final VaultConnectionAnalyzer _connectionAnalyzer;
  final Set<String> _analyzingConnections = <String>{};
  final Set<Future<void>> _connectionJobs = <Future<void>>{};
  final Map<String, String> _connectionErrors = <String, String>{};

  /// Keeps the OS off a running capture. Noop everywhere but Android; see
  /// [CaptureSession] for what it is holding back.
  final CaptureSession _captureSession;
  final Project? Function(String projectId)? _projectById;

  /// The live project list, for the handoff sheet's PROJECT picker. A resolver
  /// like every swappable seam here: a project created or repointed after
  /// start-up shows in the next sheet that opens.
  final List<Project> Function()? _projectsResolver;

  /// Where a windowed handoff opens, read at use. Unset answers the settings
  /// default, [SessionHost.herdr].
  final SessionHost Function()? _sessionHostResolver;
  final Directory? Function()? _vaultDirectory;
  final Directory? Function()? _connectionVaultRoot;
  final AgentArtifactScanner _artifactScanner;
  final SourceContentHasher _contentHasher;
  final MediaPicker _mediaPicker;

  /// The picker every import goes through, so the capture screen's ATTACH
  /// uses the same seam (and the same fake in tests) as the `+` menu.
  MediaPicker get mediaPicker => _mediaPicker;
  final MediaImporter _importer;

  /// Notes, links and files gathered for the capture being recorded. Null
  /// when the shell wires none (tests, the MCP reader): SAVE then behaves
  /// exactly as it always has.
  CaptureDraftController? captureDraft;
  final ScreenshotTaker _screenshotTaker;
  final CameraCapture _cameraCapture;
  late final ProcessorRegistry _registry;

  // All swappable at runtime from the Models/Config tabs. A swap only affects
  // work started afterwards; it never touches an in-flight pipeline.
  TranscriptionService _transcriptionService;
  EnrichmentService _enrichmentService;

  /// Resolves the user's profile and the item's project description. Not a
  /// `set` like the services below: the shell builds it once from callbacks
  /// that read the live controllers, so it is already current on every call.
  final EnrichmentContextSource _enrichmentContextSource;
  OcrService _ocrService;
  VideoAudioExtractor _videoAudioExtractor;
  VideoPosterExtractor _videoPosterExtractor;
  AudioConfig _audioConfig;

  final AudioRecorder _recorder;

  /// How long a single call into the platform recorder may take before the app
  /// stops waiting for it.
  ///
  /// A bound rather than a preference. `record` has no native Linux backend: it
  /// runs `parecord` and `ffmpeg` as processes and its `stop()` opens by
  /// awaiting `_inputPcmController.close()`, which completes only once `done`
  /// has travelled through `stream.pipe(ffmpeg.stdin)`. An encoder that stops
  /// draining that pipe leaves the future pending forever — no throw, no
  /// return — and the capture screen with it. Injectable so the suite can
  /// exercise the timeout without spending it.
  final Duration _recorderTimeout;
  final AudioPlayer _player;
  StreamSubscription<void>? _playerCompleteSub;
  StreamSubscription<Duration>? _playerPositionSub;
  StreamSubscription<Duration>? _playerDurationSub;
  Duration _playbackPosition = Duration.zero;
  Duration _playbackDuration = Duration.zero;
  double _playbackSpeed = 1.0;
  List<CaptureSegment> _playbackSegments = const <CaptureSegment>[];
  int _playbackSegmentIndex = 0;
  Duration _playbackSegmentOffset = Duration.zero;

  final Stopwatch _stopwatch = Stopwatch();
  final ValueNotifier<Duration> _elapsedTicker = ValueNotifier<Duration>(
    Duration.zero,
  );
  final ValueNotifier<Duration> _processingTicker = ValueNotifier<Duration>(
    Duration.zero,
  );
  final ValueNotifier<double> _levelTicker = ValueNotifier<double>(0);

  final LiveTranscriptionService Function() _liveTranscription;
  final Duration _liveResultTimeout;
  final Future<WavStreamWriter> Function(File file, {required int sampleRate})
  _liveWavOpener;

  static Future<WavStreamWriter> _openLiveWav(
    File file, {
    required int sampleRate,
  }) => WavStreamWriter.open(file, sampleRate: sampleRate);

  /// What the capture screen shows while a live take runs; null when the take
  /// in progress is not live. Its own notifier for the reason [elapsedTicker]
  /// is: partials arrive several times a second.
  final ValueNotifier<LiveTranscript?> _liveTicker =
      ValueNotifier<LiveTranscript?>(null);

  /// The live take in progress. One holder per take, so nothing about a take
  /// can leak into the next one through shared fields.
  _LiveTake? _liveTake;

  /// A finished live take's text, by capture id, awaited by [_processOne]. A
  /// restart loses it and the item falls back to the batch processor by itself.
  /// Null in a value means the session could not vouch for its text.
  final Map<String, _LiveResult> _liveResults = <String, _LiveResult>{};

  /// Captures whose WAV was cut short by a failed disk write and whose text
  /// then came from the batch processor: the transcript covers only the saved
  /// prefix. Value is the seconds that were saved; read once, at completion.
  ///
  /// Entries are kept on a failure or a cancel, because a retry needs them; a
  /// delete drops them, and a restart loses them.
  final Map<String, int> _truncatedBatch = <String, int>{};

  /// Same fact for a capture whose complete live text was used: the audio is
  /// cut but the transcript is not.
  final Map<String, int> _truncatedLive = <String, int>{};

  /// Captures whose PCM stream errored mid-take and whose text then came from
  /// the batch processor: the WAV may have silent gaps. Value is the error
  /// count. Held like [_truncatedBatch].
  final Map<String, int> _gapBatch = <String, int>{};

  /// Every in-memory completion warning starts with one of these, which is how
  /// a later `clearError` (retry, append, enrichment) knows to keep it.
  static const String _truncationPrefix = 'Audio truncated at ~';
  static const String _gapPrefix = 'Audio stream errors';
  static bool _isCaptureWarning(String? error) =>
      error != null &&
      (error.startsWith(_truncationPrefix) || error.startsWith(_gapPrefix));
  bool _loggedLiveAppend = false;
  StreamSubscription<Amplitude>? _amplitudeSub;
  Timer? _timer;
  List<Recording> _recordings = <Recording>[];
  bool _isRecording = false;
  bool _isStartingRecording = false;
  bool _cameraCaptureActive = false;
  static const String _cameraOpenError = 'Close the camera first.';
  bool _isRecordingPaused = false;
  bool _isBusy = false;
  String? _activeFilePath;
  String? _activeId;
  String? _playingId;

  /// Project inherited by captures created from this point onward. The
  /// projects controller owns selection; this is only its capture-time mirror.
  String? activeProjectId;

  /// The project the *in-flight* recording will be filed under.
  ///
  /// Separate from [activeProjectId] on purpose: picking a project for one
  /// capture must not silently repoint every capture that follows. Seeded at
  /// [startRecording], cleared when the recording ends.
  String? _recordingProjectId;
  String? get recordingProjectId => _recordingProjectId;

  /// True once the user chose the in-flight recording's project themselves, so
  /// the saved row is user-owned rather than an auto stamp.
  bool _recordingProjectPicked = false;

  /// The capture a fragment in progress will be appended to, or null for a
  /// capture that will stand on its own. Read by the capture screen so it can
  /// name what it is adding to.
  String? get appendTargetId => _appendTargetId;
  String? _appendTargetId;

  /// The index the fragment being recorded will occupy. Held rather than
  /// parsed back out of the file name, for the same reason `_activeId` is.
  int? _activeSegmentIndex;

  /// Re-file the recording that is running right now.
  ///
  /// A no-op unless the mic is live, so a stray tap after `SAVE` cannot attach
  /// a project to the next capture instead.
  void setRecordingProject(String? projectId) {
    if (!_isRecording) return;
    // Even picking NONE, or the project already seeded: a deliberate choice is
    // the user's, never a stamp.
    _recordingProjectPicked = true;
    if (_recordingProjectId == projectId) return;
    _recordingProjectId = projectId;
    notifyListeners();
  }

  String? _error;

  /// The cap a running recording is saved at, and why — or null where none
  /// applies.
  ///
  /// Null is the desktop answer: there the audio is split before it is sent, so
  /// no length is unsafe. It is set where the whole file has to travel in one
  /// request — and there it is not a nicety, because the ceiling it guards is
  /// the one that answers HTTP 200 with half a transcript.
  ///
  /// Set from the shell out of the active profile, the audio config and whether
  /// the platform can split; read on the next tick, so shortening it while a
  /// recording runs ends that recording. That is the safe direction — the
  /// reason it shortened is that the running capture no longer fits. The
  /// capture screen draws its countdown from this, so the automatic save is
  /// something the user watched approach rather than something that happened
  /// to them.
  TranscriptionCeiling? recordingLimit;

  // Background processing queue. Capture enqueues an already-persisted item and
  // returns immediately; `_drainProcessingQueue` runs jobs one at a time off the
  // `_isBusy` capture lock, so a long job no longer blocks the next capture.
  final List<String> _processingQueue = <String>[];
  bool _isDraining = false;
  bool _disposed = false;
  String? _processingId; // the id the drain loop is running, if any
  DateTime? _processingStartTime;
  Timer? _processingTickerTimer;
  final Set<String> _cancelledProcessingIds = <String>{};

  /// Ids asked to be processed again while their job was already running —
  /// a fragment appended mid-job. That job listed its pending segments before
  /// the fragment existed, so dropping the request as a duplicate would leave
  /// the fragment unprocessed under a `completed` capture. The drain re-queues
  /// these once the running job ends.
  final Set<String> _rerunAfterCurrent = <String>{};
  Future<void>? _saveInFlight; // serializes saveAll (shared temp file)

  /// Tail of the queue waiting for the ambient usage scope, or null when it is
  /// free. See [_acquireUsageScope] — this is the whole of the mutex's state.
  Future<void>? _usageScope;

  /// Ids with an enrichment retry already claimed — queued for the scope or
  /// running. Claimed synchronously in [retryEnrichment] before its first
  /// await, so a second tap while the first is still waiting for the scope
  /// cannot buy a second model call. `_enrichingIds` cannot serve here: it is
  /// only raised once `_enrich` reaches the model, which is after the wait.
  final Set<String> _enrichmentRetries = <String>{};

  /// Set only when [initialize] found an index it could not read. While true
  /// every write is refused, because `_recordings` is then empty for a reason
  /// that has nothing to do with the queue being empty — and `saveAll` rewrites
  /// the *whole* index, so a single write in that state destroys the history it
  /// failed to load, leaving the source files orphaned.
  ///
  /// Deliberately defaults to false rather than "true until a load succeeds": a
  /// controller that was never initialized (every capture test, and the very
  /// first run before `recordings.json` exists) must still be able to persist.
  /// The flag encodes *"I know there is history I cannot see"*, which is a
  /// strictly narrower claim than *"I have not loaded"*.
  bool _indexUnreadable = false;

  /// Ids whose poster is being extracted right now. Poster extraction has two
  /// callers (the drain loop and the startup backfill) that both write the same
  /// `<id>.thumb.jpg`, so this is the mutex that stops two ffmpeg runs from
  /// racing onto one destination file.
  final Set<String> _postersInFlight = <String>{};

  /// The startup backfill, kept so [waitForProcessing] can await it. Null until
  /// [initialize] runs.
  Future<void>? _posterBackfill;

  /// Source hashes in flight. Capture creation and the startup sweep can both
  /// reach the same legacy row, so ids are claimed synchronously before I/O.
  final Set<String> _hashesInFlight = <String>{};

  /// The startup hash sweep, retained so tests have one settlement point.
  Future<void>? _hashBackfill;

  /// Ids whose enrichment call is in flight right now — the second AI stage,
  /// which runs *after* the item is already `completed` and persisted.
  ///
  /// Deliberately in-memory only, and deliberately not a [RecordingStatus].
  /// That enum is written to `recordings.json`, so a new value would be a
  /// backward-compatibility change for a state that is never resumed: a kill in
  /// this window costs a title, and the item on disk is already whole. This is
  /// therefore a *view* fact, in the same class as [_postersInFlight].
  final Set<String> _enrichingIds = <String>{};

  List<Recording> get recordings => List<Recording>.unmodifiable(_recordings);

  /// What has been overwritten on this capture, newest first — the previous
  /// title a model replaced, the transcript a re-run threw away. Empty when
  /// nothing has ever been overwritten, which is the normal state of a capture
  /// that was processed once and left alone.
  List<RecordingRevision> revisionsFor(String id) => _history.revisionsFor(id);

  /// Whether the index could not be read at start-up. While true the controller
  /// refuses every write, so the queue is showing nothing rather than nothing
  /// being there — the UI must say so instead of looking empty.
  bool get isIndexUnreadable => _indexUnreadable;

  bool _initialized = false;

  /// True once [initialize] has read the index successfully. Until then the
  /// in-memory list is empty rather than right, and any `saveAll` would
  /// overwrite the history with it, so [addTextNote] refuses to run.
  bool get isInitialized => _initialized;
  bool get isRecording => _isRecording;
  bool get isRecordingPaused => _isRecordingPaused;
  bool get isBusy => _isBusy;

  /// The id of the take on the microphone, null when there is none.
  String? get activeCaptureId => _isRecording ? _activeId : null;

  /// Whether the background processing loop is currently running a job.
  bool get isProcessing => _isDraining;

  /// Whether the enrichment model is reading this item's text right now, i.e.
  /// the window between the `completed` write and the title/category/summary
  /// landing. The queue card draws its scan line off this.
  ///
  /// Effectively never true on an install with no enrichment profile: the
  /// disabled service fails on its own microtask rather than on a network
  /// round trip, so the flag is set and cleared without a frame in between and
  /// the card never flickers a stage that is not configured.
  bool isEnriching(String id) => _enrichingIds.contains(id);

  /// Items currently in the processing pipeline — queued (`pendingTranscription`)
  /// plus the one running (`transcribing`). Derived from status so it always
  /// matches what the queue renders.
  int get pendingProcessingCount => _recordings
      .where(
        (Recording item) =>
            item.status == RecordingStatus.pendingTranscription ||
            item.status == RecordingStatus.transcribing,
      )
      .length;
  Duration get elapsed => _stopwatch.elapsed;

  /// Ticks every 250 ms while recording. Listen to this instead of the
  /// controller when all you render is the running time — it repaints one label
  /// rather than the whole page.
  ValueListenable<Duration> get elapsedTicker => _elapsedTicker;

  /// Live transcript of the take in progress, or null when it is not live.
  ValueListenable<LiveTranscript?> get liveTicker => _liveTicker;

  /// Ticks every 500 ms while a processing job is in flight. Listen to this
  /// instead of the controller when all you render is the running time — it
  /// repaints one label rather than the whole page.
  ValueListenable<Duration> get processingTicker => _processingTicker;

  final ValueNotifier<({int seq, String id})?> _addedCapture =
      ValueNotifier<({int seq, String id})?>(null);
  int _addedCaptureSeq = 0;

  /// Announces a voice note the moment it is durably saved, before processing
  /// starts, so the queue can move its focus onto it and show the processing
  /// animation there. `seq` makes two announcements of the same id distinct.
  /// Display-only: a listener that throws or does nothing changes no capture.
  ValueListenable<({int seq, String id})?> get addedCapture => _addedCapture;

  /// Input level, `0`–`1`, while recording. Same reasoning as [elapsedTicker]:
  /// the waveform is the only thing that repaints at this rate, so it listens
  /// on its own rather than dragging the whole page along.
  ///
  /// Stays at `0` on a platform that reports no amplitude — the meter then just
  /// sits flat, which is honest, rather than animating invented values.
  ValueListenable<double> get levelTicker => _levelTicker;
  String? get playingId => _playingId;
  String? get error => _error;
  AudioConfig get audioConfig => _audioConfig;

  /// Applied to the next transcription attempt. A job already running keeps the
  /// service it started with.
  set transcriptionService(TranscriptionService value) {
    if (identical(_transcriptionService, value)) return;
    _transcriptionService = value;
  }

  /// Applied to the next enrichment attempt. A job already running keeps the
  /// service it started with.
  set enrichmentService(EnrichmentService value) {
    if (identical(_enrichmentService, value)) return;
    _enrichmentService = value;
  }

  set connectionReasoner(ConnectionReasoner value) => _connectionReasoner = value;

  /// Applied to the next clean-up, like [enrichmentService]. The default
  /// throws at use, so an unconfigured install only lacks the proposal.
  set transcriptCleaner(TranscriptCleaner value) => _transcriptCleaner = value;
  TranscriptCleaner _transcriptCleaner = const DisabledTranscriptCleaner();

  /// Whether a finished capture gets a clean-up proposal without being asked.
  /// Off by default: each one is a model call per transcript chunk (#258).
  bool autoCleanup = false;

  /// In memory only, like `_enrichingIds`: proposing is not a state anything
  /// resumes, and the item is already whole while it runs.
  final Set<String> _cleaningIds = <String>{};
  bool isCleaning(String id) => _cleaningIds.contains(id);

  /// Why the last clean-up of an item produced no proposal, for the editor to
  /// say so — the log alone would leave CLEAN UP looking like it did nothing.
  /// In memory only, and cleared by the next attempt.
  final Map<String, String> _cleanupErrors = <String, String>{};
  String? cleanupError(String id) => _cleanupErrors[id];

  /// Whether [recording] has text that came from speech or OCR. A note typed
  /// by hand is already the user's own wording — proposing to "clean" it
  /// would be rewriting them.
  static bool canCleanUp(Recording recording) =>
      (recording.transcript ?? '').trim().isNotEmpty &&
      recording.segments.any(
        (CaptureSegment segment) => segment.type != CaptureType.text,
      );

  static bool canWriteInstruction(Recording item) => item.isMerged
      ? item.status == RecordingStatus.completed &&
          (item.transcript ?? '').trim().isNotEmpty &&
          item.segments.every((segment) => !segment.isPending && segment.error == null)
      : canCleanUp(item);

  /// Ask for a clean-up proposal for [id], from its transcript as it is now.
  ///
  /// Holds the usage scope like [retryEnrichment], so the cost lands against
  /// this capture under `UsageStage.cleanup`. Never writes `transcript`.
  Future<void> proposeCleanup(String id) async {
    if (_cleaningIds.contains(id)) return;
    final void Function() releaseUsageScope = await _acquireUsageScope();
    try {
      if (_disposed) return;
      await _proposeCleanup(id);
    } finally {
      releaseUsageScope();
    }
  }

  /// The proposal itself; the caller holds the usage scope. Best-effort under
  /// the `ClipboardSink` contract: every failure is logged and costs only the
  /// proposal.
  Future<void> _proposeCleanup(String id) async {
    final int index = _recordings.indexWhere((Recording i) => i.id == id);
    if (index < 0) return;
    final Recording item = _recordings[index];
    if (!canCleanUp(item) || !_cleaningIds.add(id)) return;
    final String source = item.transcript!;
    _cleanupErrors.remove(id);
    if (!_disposed) notifyListeners();
    try {
      final EnrichmentContext context = await _resolveEnrichmentContext(id);
      _beginUsageJob(id, UsageStage.cleanup);
      final String cleaned;
      try {
        cleaned = await _transcriptCleaner.cleanUp(source, context: context);
      } finally {
        _endUsageJob();
      }
      if (_disposed) return;
      // Written only if the transcript is still the one that was cleaned: a
      // hand edit or an appended segment while the call ran would otherwise get
      // a proposal for text that no longer exists.
      await _update(
        id,
        (Recording current) => current.transcript == source
            ? current.copyWith(
                cleanup: CleanupProposal(
                  text: cleaned,
                  source: CleanupProposal.fingerprint(source),
                ),
              )
            : current,
      );
      _logSink.log('Clean-up proposed.', recordingId: id);
    } on CleanupNotConfiguredException catch (exception) {
      _cleanupErrors[id] = exception.toString();
      _logSink.log(
        'Clean-up skipped — no model configured.',
        level: LogLevel.warn,
        recordingId: id,
      );
    } catch (exception) {
      _cleanupErrors[id] = exception.toString();
      _logSink.log(
        'Clean-up failed: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
    } finally {
      _cleaningIds.remove(id);
      if (!_disposed) notifyListeners();
    }
  }

  /// Replace the transcript with the proposal, through the same funnel as a
  /// hand edit — so the revision history keeps the raw text. Refused, and
  /// false, when the proposal is stale: it describes a transcript that has
  /// since changed, and applying it would silently undo that change.
  Future<bool> acceptCleanup(String id) async {
    final int index = _recordings.indexWhere((Recording i) => i.id == id);
    if (index < 0) return false;
    final CleanupProposal? proposal = _recordings[index].cleanup;
    if (proposal == null || !proposal.matches(_recordings[index].transcript)) {
      return false;
    }
    await _update(
      id,
      (Recording item) =>
          item.copyWith(transcript: proposal.text, clearCleanup: true),
      source: RevisionSource.user,
    );
    _logSink.log('Clean-up accepted.', recordingId: id);
    await _reembed(id);
    return true;
  }

  /// Drop the proposal. The transcript is untouched.
  Future<void> rejectCleanup(String id) async {
    await _update(
      id,
      (Recording item) => item.copyWith(clearCleanup: true),
      source: RevisionSource.user,
    );
    _logSink.log('Clean-up rejected.', recordingId: id);
  }

  /// Applied to the next instruction pass, like [transcriptCleaner]. The
  /// default throws at use, so an unconfigured install only lacks the
  /// instruction.
  set instructionWriter(InstructionWriter value) => _instructionWriter = value;
  InstructionWriter _instructionWriter = const DisabledInstructionWriter();

  /// Whether a finished capture is rewritten as an instruction without being
  /// asked (#281). On by default, like the setting it mirrors.
  bool autoInstruction = true;

  /// The user's list of misheard terms, sent as reference material.
  String asrGlossary = '';

  /// In memory only, like `_cleaningIds`.
  final Set<String> _instructingIds = <String>{};
  bool isWritingInstruction(String id) => _instructingIds.contains(id);

  /// Captures whose processor output or rewrite reached the clipboard.
  final Set<String> _copiedIds = <String>{};

  /// Captures the pipeline is still going to rewrite, so the raw copy made
  /// just before the rewrite is not announced as the end.
  final Set<String> _rewritePendingIds = <String>{};

  CaptureStage stageOf(Recording item) {
    switch (item.status) {
      case RecordingStatus.saved:
      case RecordingStatus.pendingTranscription:
        return CaptureStage.saved;
      case RecordingStatus.transcribing:
        return CaptureStage.transcribing;
      case RecordingStatus.failed:
        return CaptureStage.failed;
      case RecordingStatus.completed:
        // `_instructingIds` fills even with no writer configured.
        if (_instructionWriter is! DisabledInstructionWriter &&
            (_rewritePendingIds.contains(item.id) ||
                _instructingIds.contains(item.id))) {
          return CaptureStage.rewriting;
        }
        return _copiedIds.contains(item.id)
            ? CaptureStage.copied
            : CaptureStage.transcribed;
    }
  }

  /// Why the last instruction pass produced nothing, for the detail views. In
  /// memory only, and cleared by the next attempt.
  final Map<String, String> _instructionErrors = <String, String>{};
  String? instructionError(String id) => _instructionErrors[id];

  /// Rewrite [id] as an instruction now, from its transcript as it is — the
  /// detail views' REWRITE. Copies the result to the clipboard, as the
  /// automatic pass does: asking for it is asking to paste it.
  Future<void> writeInstruction(String id) async {
    if (_instructingIds.contains(id)) return;
    final void Function() releaseUsageScope = await _acquireUsageScope();
    try {
      if (_disposed) return;
      await _writeInstruction(id);
    } finally {
      releaseUsageScope();
    }
  }

  /// The pass itself; the caller holds the usage scope. Best-effort under the
  /// `ClipboardSink` contract: it never touches `status` or `transcript`, and
  /// every failure is logged and costs only the instruction.
  Future<void> _writeInstruction(String id) async {
    final int index = _recordings.indexWhere((Recording i) => i.id == id);
    if (index < 0) return;
    final Recording item = _recordings[index];
    if (!canWriteInstruction(item) || !_instructingIds.add(id)) return;
    final String source = item.transcript!;
    _instructionErrors.remove(id);
    if (!_disposed) notifyListeners();
    try {
      final EnrichmentContext context = await _resolveEnrichmentContext(id);
      _beginUsageJob(id, UsageStage.instruction);
      final String written;
      try {
        written = await _instructionWriter.writeInstruction(
          source,
          context: context,
          glossary: asrGlossary,
          merged: item.isMerged,
        );
      } finally {
        _endUsageJob();
      }
      if (_disposed || written.trim().isEmpty) return;
      // Written only if the transcript is still the one rewritten, like a
      // clean-up proposal: otherwise it describes text that no longer exists.
      bool stored = false;
      await _update(id, (Recording current) {
        if (current.transcript != source) return current;
        stored = true;
        return current.copyWith(
          instruction: CaptureInstruction(
            text: written,
            source: CleanupProposal.fingerprint(source),
          ),
        );
      });
      if (!stored) return;
      _logSink.log('Instruction written.', recordingId: id);
      // The raw copy no longer counts: what is meant to be pasted is this.
      _copiedIds.remove(id);
      await _copyToClipboard(written, id);
    } on InstructionNotConfiguredException catch (exception) {
      _instructionErrors[id] = exception.toString();
    } catch (exception) {
      _instructionErrors[id] = exception.toString();
      _logSink.log(
        'Instruction failed: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
    } finally {
      _instructingIds.remove(id);
      if (!_disposed) notifyListeners();
    }
  }

  /// Vectors for related captures (#272). Disabled by default — an install
  /// with no embedding model finds nothing and sends nothing.
  set embeddingService(EmbeddingService value) {
    // The shell re-applies settings on every change; the settings controller
    // hands back the same instance until the connection changes, so only a
    // real swap pays for a reload.
    if (identical(value, _embeddingService)) return;
    _embeddingService = value;
    _invalidateVectors();
    // Turns the RELATED section and the card chips on or off.
    if (!_disposed) notifyListeners();
  }

  EmbeddingService _embeddingService = const DisabledEmbeddingService();

  /// In memory by default, so a host without the database still finds related
  /// captures for the session; the shell installs the SQLite store.
  set embeddingStore(EmbeddingStore value) {
    _embeddingStore = value;
    _invalidateVectors();
  }

  EmbeddingStore _embeddingStore = InMemoryEmbeddingStore();

  /// The current model's vectors, loaded on first use, and the model they were
  /// loaded for. A model change empties this — vectors from two models are
  /// never compared.
  Map<String, StoredEmbedding>? _vectors;
  String? _vectorsModel;

  /// Bumped whenever a vector is written or dropped; [_relatedCache] is only
  /// valid for the version it was computed at.
  int _vectorsVersion = 0;
  final Map<String, List<RelatedCapture>> _relatedCache =
      <String, List<RelatedCapture>>{};
  int _relatedCacheVersion = -1;

  void _invalidateVectors() {
    _vectors = null;
    _vectorsModel = null;
    _vectorsVersion++;
  }

  bool get relatedEnabled => _embeddingService.model.isNotEmpty;

  Map<String, StoredEmbedding> _currentVectors() {
    final String model = _embeddingService.model;
    if (_vectors == null || _vectorsModel != model) {
      try {
        _vectors = model.isEmpty
            ? <String, StoredEmbedding>{}
            : _embeddingStore.load(model);
      } catch (exception) {
        _logSink.log('Could not read embeddings: $exception', level: LogLevel.warn);
        _vectors = <String, StoredEmbedding>{};
      }
      _vectorsModel = model;
      _vectorsVersion++;
    }
    return _vectors!;
  }

  /// The vector of [recording] if it was made from its text as it is now.
  /// A stale one is never used: an edited transcript is not found by what it
  /// used to say.
  StoredEmbedding? _freshVector(Recording recording) {
    final StoredEmbedding? stored = _currentVectors()[recording.id];
    if (stored == null) return null;
    return stored.fingerprint == _fingerprintOf(recording) ? stored : null;
  }

  /// [embeddingFingerprint] of a capture's input, memoised on the transcript
  /// string itself: the card list asks on every rebuild, and an unchanged
  /// transcript is the same object until something writes a new one.
  final Map<String, (String, String?)> _fingerprints =
      <String, (String, String?)>{};
  String? _fingerprintOf(Recording recording) {
    final String transcript = recording.transcript ?? '';
    final (String, String?)? memo = _fingerprints[recording.id];
    if (memo != null && identical(memo.$1, transcript)) return memo.$2;
    final String? input = embeddingInput(recording);
    final String? fingerprint =
        input == null ? null : embeddingFingerprint(input);
    _fingerprints[recording.id] = (transcript, fingerprint);
    return fingerprint;
  }

  /// Captures close in meaning to [id], best first. Empty with related
  /// captures off, or while [id] has no fresh vector.
  List<RelatedCapture> relatedFor(String id) {
    if (!relatedEnabled) return const <RelatedCapture>[];
    _currentVectors();
    if (_relatedCacheVersion != _vectorsVersion) {
      _relatedCache.clear();
      _relatedCacheVersion = _vectorsVersion;
    }
    final int index = _recordings.indexWhere((Recording i) => i.id == id);
    if (index < 0 || _freshVector(_recordings[index]) == null) {
      return const <RelatedCapture>[];
    }
    final List<RelatedCapture> ranked = _relatedCache[id] ??= rankRelated(
      id,
      <String, List<double>>{
        for (final Recording item in _recordings)
          if (_freshVector(item) case final StoredEmbedding vector)
            item.id: vector.vector,
      },
    );
    // Re-checked on every read, not only when ranked: a transcript edited
    // since bumps no version, and its old vector must not keep it listed.
    return <RelatedCapture>[
      for (final RelatedCapture other in ranked)
        if (_recordings.indexWhere((Recording i) => i.id == other.id)
            case final int j when j >= 0 && _freshVector(_recordings[j]) != null)
          other,
    ];
  }

  /// How many times the thought in [id] was said within
  /// [RelatedLimits.repeatWindow] of it, [id] included. 1 means only once.
  int repeatCount(String id) {
    final int index = _recordings.indexWhere((Recording i) => i.id == id);
    if (index < 0) return 0;
    final DateTime at = _recordings[index].createdAt;
    int count = 1;
    for (final RelatedCapture other in relatedFor(id)) {
      if (other.score < RelatedLimits.repeat) continue;
      final int j = _recordings.indexWhere((Recording i) => i.id == other.id);
      if (j < 0) continue;
      if (_recordings[j].createdAt.difference(at).abs() <=
          RelatedLimits.repeatWindow) {
        count++;
      }
    }
    return count;
  }

  /// Captures with text but no fresh vector: what [buildIndex] would embed.
  List<String> unindexedIds() => <String>[
    if (relatedEnabled)
      for (final Recording item in _recordings)
        if (embeddingInput(item) != null && _freshVector(item) == null) item.id,
  ];

  /// Embed [id] unless its vector is already fresh. Best-effort under the
  /// sink contract: the caller holds the usage scope, and every failure is
  /// logged and costs only the vector.
  Future<void> _embed(String id) async {
    if (!relatedEnabled) return;
    final int index = _recordings.indexWhere((Recording i) => i.id == id);
    if (index < 0) return;
    final Recording item = _recordings[index];
    final String? input = embeddingInput(item);
    if (input == null || _freshVector(item) != null) return;
    final EmbeddingService service = _embeddingService;
    try {
      _beginUsageJob(id, UsageStage.embedding);
      final List<double> vector;
      try {
        vector = await service.embed(input);
      } finally {
        _endUsageJob();
      }
      // A model swapped while the call ran made this vector for the old
      // space; storing it under the new one would mix them.
      if (_disposed || service.model != _embeddingService.model) return;
      final StoredEmbedding stored = StoredEmbedding(
        captureId: id,
        fingerprint: embeddingFingerprint(input),
        model: service.model,
        vector: Float32List.fromList(vector),
      );
      _embeddingStore.put(stored);
      _currentVectors()[id] = stored;
      _vectorsVersion++;
    } catch (exception) {
      _logSink.log(
        'Embedding failed: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
    }
  }

  /// Re-embed after a hand change to the text, inside its own usage scope.
  /// Called after the edit is persisted, so a slow or failing endpoint can
  /// only delay the vector, never the edit.
  Future<void> _reembed(String id) async {
    if (!relatedEnabled || _disposed) return;
    final void Function() releaseUsageScope = await _acquireUsageScope();
    try {
      if (!_disposed) await _embed(id);
    } finally {
      releaseUsageScope();
    }
    if (!_disposed) notifyListeners();
  }

  /// Non-null while [buildIndex] runs. In memory only.
  IndexProgress? get indexProgress => _indexProgress;
  IndexProgress? _indexProgress;
  bool _indexCancelled = false;

  void cancelIndex() {
    if (_indexProgress != null) _indexCancelled = true;
  }

  /// Embed every capture that has text and no fresh vector, one call each,
  /// sequentially, each inside the usage scope. Single-flight; cancel stops
  /// after the item in flight. Returns how many were embedded.
  Future<int> buildIndex() async {
    if (_indexProgress != null || !relatedEnabled) return 0;
    final List<String> ids = unindexedIds();
    if (ids.isEmpty || _disposed) return 0;
    _indexCancelled = false;
    _indexProgress = IndexProgress(done: 0, total: ids.length);
    notifyListeners();
    _logSink.log('Indexing ${ids.length} captures for related captures.');
    int embedded = 0;
    try {
      for (final String id in ids) {
        if (_disposed || _indexCancelled) break;
        final void Function() releaseUsageScope = await _acquireUsageScope();
        try {
          if (_disposed) break;
          final int before = _vectorsVersion;
          await _embed(id);
          if (_vectorsVersion != before) embedded++;
        } finally {
          releaseUsageScope();
          _indexProgress = _indexProgress?.advance();
          if (!_disposed) notifyListeners();
        }
      }
    } finally {
      _indexProgress = null;
      if (!_disposed) notifyListeners();
    }
    _logSink.log('Indexed $embedded of ${ids.length} captures.');
    return embedded;
  }

  bool isAnalyzingConnections(String id) => _analyzingConnections.contains(id);
  String? connectionAnalysisError(String id) => _connectionErrors[id];

  AgentArtifact? connectionArtifactFor(Recording recording) {
    final Directory? vault = _connectionVaultRoot?.call();
    if (vault == null) return null;
    for (final AgentArtifact artifact in recording.artifacts.reversed) {
      if (p.isWithin(vault.path, artifact.path) &&
          p.basename(artifact.path) == '${recording.id}.md' &&
          p.basename(p.dirname(artifact.path)) == 'Analysis') {
        return artifact;
      }
    }
    return null;
  }

  Future<void> waitForConnectionAnalysis() async {
    while (_connectionJobs.isNotEmpty) {
      await Future.wait(_connectionJobs.toList());
    }
  }

  /// Applied to the next image OCR attempt. A job already running keeps the
  /// service it started with.
  set ocrService(OcrService value) {
    if (identical(_ocrService, value)) return;
    _ocrService = value;
  }

  /// Applied to the next video processing attempt. A job already running keeps
  /// the extractor it started with.
  set videoAudioExtractor(VideoAudioExtractor value) {
    if (identical(_videoAudioExtractor, value)) return;
    _videoAudioExtractor = value;
  }

  /// Applied to the next poster extraction. A job already running keeps the
  /// extractor it started with.
  set videoPosterExtractor(VideoPosterExtractor value) {
    if (identical(_videoPosterExtractor, value)) return;
    _videoPosterExtractor = value;
  }

  /// Applied to the next capture. Never changes a recording already on disk.
  set audioConfig(AudioConfig value) {
    if (_audioConfig == value) return;
    _audioConfig = value;
  }

  Future<void> initialize() async {
    try {
      _recordings = await _repository.loadAll();
    } on IndexUnreadableException catch (exception) {
      // The index is there and cannot be read. Everything downstream — the
      // resume sweep, the poster backfill, any capture — would run against an
      // empty list, and the first `_update` would then persist that emptiness
      // over the history it failed to load. So: refuse to write, say so, stop.
      _indexUnreadable = true;
      _error =
          'Could not read the recordings index — writes are disabled to '
          'protect it. $exception';
      _logSink.log(_error!, level: LogLevel.error);
      notifyListeners();
      return;
    }
    _initialized = true;
    _logSink.log('Loaded ${_recordings.length} captures from disk.');

    unawaited(
      _gamificationController?.initialize(
        totalExistingCaptures: _recordings.length,
        totalExistingDone: _recordings
            .where((Recording r) => r.isProcessedByUser)
            .length,
      ),
    );

    await _history.loadRevisions();
    await _probeOutcomeSpeaker();

    notifyListeners();

    // Resume jobs left non-terminal by a previous session (the app was killed
    // mid-processing). Their source is already on disk, so re-enqueuing is safe
    // and idempotent — the same persist-then-process invariant.
    //
    // `awaitsProcessing` belongs in the same sweep: a capture that never got
    // as far as `pendingTranscription` — one `recoverOrphans()` re-adopted, or
    // one salvaged from a recorder that timed out — is `saved` with no text,
    // and nothing else in the app would ever pick it up. The drain only runs
    // segments that hold no text, so a row that already has its transcript
    // costs nothing here.
    await resumeInterruptedProcessing();

    // Deliberately not awaited: posters are cosmetic, and shelling ffmpeg once
    // per video must never be something the first frame of the app waits for.
    _posterBackfill = _backfillPosters();
    unawaited(_posterBackfill!);
    _hashBackfill = _backfillContentHashes();
    unawaited(_hashBackfill!);
  }

  /// Reloads recordings from SQLite storage into RAM and notifies listeners.
  Future<void> reloadFromStorage() async {
    _recordings = await _repository.loadAll();
    if (!_disposed) notifyListeners();
  }

  /// A Supabase pull's upserted rows, applied through the same funnel every
  /// other mutation in this class uses — merge by id into `_recordings` in
  /// place, then `_persistAll()` — rather than through a second write path
  /// underneath this controller. `RecordingsRepository.updateAll` and a bare
  /// `reloadFromStorage()` refresh were tried first and rejected: either
  /// writes to disk (or replaces `_recordings` wholesale) without going
  /// through `_saveInFlight`, so a writer already between its own in-memory
  /// mutation and its own `_persistAll()` — `_update`, `stopRecording` — can
  /// resume and persist a list that never saw this upsert, or have this
  /// upsert persist a list that never saw that writer's mutation. Merging
  /// into `_recordings` synchronously and then awaiting `_persistAll()`
  /// composes correctly with any writer already queued behind
  /// `_saveInFlight`, because `_persistAll` reads `_recordings` only once it
  /// is actually its turn to write. See `docs/architecture/sync.md`.
  Future<void> applySyncedRecordings(List<Recording> upserts) async {
    if (upserts.isEmpty) return;
    final List<Recording> beforeUpdate = _recordings;
    final Map<String, Recording> byId = <String, Recording>{
      for (final Recording r in _recordings) r.id: r,
    };
    for (final Recording r in upserts) {
      byId[r.id] = r;
    }
    _recordings = byId.values.toList()
      ..sort((Recording a, Recording b) => b.createdAt.compareTo(a.createdAt));
    try {
      await _persistAll();
    } catch (_) {
      // A failed write is not a completed mutation — mirrors `_update`.
      _recordings = beforeUpdate;
      rethrow;
    }
    if (!_disposed) notifyListeners();
  }

  /// Point every pulled row's source paths into this device's recordings
  /// directory.
  ///
  /// A row pulled for a capture this device never had carries bare file names
  /// (`SyncRowCodec.recordingFromRow` with no local row), which
  /// `_enqueueProcessing` refuses and a download cannot target. Only the name
  /// survives, via `SyncPathPolicy.localFileName`, so a pulled row can never
  /// point outside the directory. The codec basenames these paths on the way
  /// out, so a re-rooted row stays clean in `sync_rows` and is not re-pushed.
  /// Same in-place merge as [applySyncedRecordings], for the same reason.
  Future<void> _rerootSyncedPaths() async {
    final String directory = (await _repository.recordingsDirectory()).path;
    final List<Recording> before = _recordings;
    bool changed = false;
    final List<Recording> next = <Recording>[];
    for (final Recording r in _recordings) {
      final Recording? moved = _rerooted(r, directory);
      changed |= moved != null;
      next.add(moved ?? r);
    }
    if (!changed) return;
    _recordings = next;
    try {
      await _persistAll();
    } catch (_) {
      _recordings = before;
      rethrow;
    }
    if (!_disposed) notifyListeners();
  }

  static Recording? _rerooted(Recording r, String directory) {
    bool isLocal(String? path) => path == null || p.isAbsolute(path);
    if (isLocal(r.filePath) &&
        isLocal(r.thumbPath) &&
        r.segments.every((CaptureSegment s) => isLocal(s.filePath))) {
      return null;
    }
    String? reroot(Object? path) {
      if (path is String && p.isAbsolute(path)) return path;
      final String? name = SyncPathPolicy.localFileName(path);
      return name == null ? null : p.join(directory, name);
    }

    final String? source = reroot(r.filePath);
    if (source == null) return null;
    final Map<String, dynamic> json = r.toJson();
    final String before = jsonEncode(json);
    json['filePath'] = source;
    json['thumbPath'] = reroot(json['thumbPath']);
    final Object? segments = json['segments'];
    if (segments is List) {
      json['segments'] = <Map<String, dynamic>>[
        for (final Object? segment in segments)
          if (segment is Map<String, dynamic>)
            <String, dynamic>{
              ...segment,
              'filePath': reroot(segment['filePath']) ?? segment['filePath'],
            },
      ];
    }
    // A name that cannot be re-rooted stays as it was; without this check
    // such a row would count as changed, and rewrite the index, every run.
    if (jsonEncode(json) == before) return null;
    return Recording.fromJson(json);
  }

  /// Whether `_recordings` still holds [id] — used only by
  /// `RepositorySyncApplier` to tell a refused delete (index unreadable, a
  /// source file that would not delete — see `deleteRecording`, which
  /// returns normally either way) from one that actually happened, so a
  /// refused tombstone is retried on the next run rather than counted done.
  bool _hasRecording(String id) => _recordings.any((Recording r) => r.id == id);

  /// Forgets every media object this device could not decrypt (#528), so
  /// the next sync tries each one again. Answers how many there were.
  Future<int> resetMediaQuarantine() async {
    final AppDatabase db = await AppDatabase.getInstance();
    final int cleared = SqliteMediaQuarantine(db.rawDb).clear();
    _logSink.log(
      'Storage: quarantine reset, $cleared object'
      '${cleared == 1 ? '' : 's'} will be tried again',
    );
    return cleared;
  }

  /// Runs every configured cloud backend and keeps each outcome visible.
  Future<CloudSyncReport> syncCloud({void Function(CloudSyncProgress)? onProgress}) {
    final Future<CloudSyncReport>? active = _cloudSyncInFlight;
    if (onProgress != null) {
      _cloudSyncObservers.add(onProgress);
      if (active != null && _currentCloudSyncProgress != null) {
        onProgress(_currentCloudSyncProgress!);
      }
    }
    if (active != null) return active;

    _emitCloudSyncProgress(const CloudSyncProgress(CloudSyncStage.checking));
    late final Future<CloudSyncReport> guarded;
    guarded = _performCloudSync(onProgress: _emitCloudSyncProgress).whenComplete(() {
      if (identical(_cloudSyncInFlight, guarded)) {
        _cloudSyncInFlight = null;
        _currentCloudSyncProgress = null;
        _cloudSyncObservers.clear();
      }
    });
    _cloudSyncInFlight = guarded;
    return guarded;
  }

  void _emitCloudSyncProgress(CloudSyncProgress progress) {
    _currentCloudSyncProgress = progress;
    for (final void Function(CloudSyncProgress) observer in _cloudSyncObservers) {
      observer(progress);
    }
  }

  /// Pushes a hand edit without waiting for SYNC NOW or the next launch.
  /// Debounced, and only while signed in: signed out there is nothing to push
  /// to, and a run per edit would only log "not configured". Best-effort like
  /// every other sink — `syncCloud` never throws, and a failed run leaves the
  /// edit in the outbox for the next one.
  void _scheduleEditSync() {
    if (_authGateway?.currentIdentity == null) return;
    _editSyncTimer?.cancel();
    _editSyncTimer = Timer(_editSyncDelay, () => unawaited(_runEditSync()));
  }

  Future<void> _runEditSync() async {
    _editSyncTimer = null;
    // A run already in flight took its snapshot before this edit, so joining
    // it would push nothing; wait it out and start a fresh one.
    while (_cloudSyncInFlight != null && !_disposed) {
      await _cloudSyncInFlight;
    }
    if (_disposed) return;
    try {
      await syncCloud();
    } catch (exception) {
      _logSink.log('Edit sync failed: $exception', level: LogLevel.error);
    }
  }

  Timer? _dispatcherPollTimer;
  bool _dispatcherTickRunning = false;

  /// Failed and unenriched rows the dispatcher already retried this session.
  /// In memory only, like `_enrichmentRetries`: a restart earns another pass.
  final Set<String> _dispatcherTranscriptionTried = <String>{};
  final Set<String> _dispatcherEnrichmentTried = <String>{};

  /// Pulls the cloud on a timer and finishes what other devices left
  /// unfinished. Desktop only; [isDispatcher] is read at every tick so a
  /// Config toggle takes effect without a restart.
  void startDispatcherPoll({
    required Duration interval,
    required bool Function() isDispatcher,
    required bool isDesktop,
  }) {
    stopDispatcherPoll();
    if (!isDesktop || _disposed) return;
    _dispatcherPollTimer = Timer.periodic(
      interval,
      (_) => unawaited(_dispatcherTick(isDispatcher)),
    );
  }

  void stopDispatcherPoll() {
    _dispatcherPollTimer?.cancel();
    _dispatcherPollTimer = null;
  }

  Future<void> _dispatcherTick(bool Function() isDispatcher) async {
    if (_disposed || !_initialized || _indexUnreadable) return;
    if (_authGateway?.currentIdentity == null) return;
    if (_dispatcherTickRunning) return;
    _dispatcherTickRunning = true;
    try {
      if (!isDispatcher()) return;
      await syncCloud();
      if (_disposed) return;
      await resumeUnfinishedOnDispatcher();
    } catch (exception) {
      _logSink.log('Dispatcher poll failed: $exception', level: LogLevel.error);
    } finally {
      _dispatcherTickRunning = false;
    }
  }

  /// Runs a pending debounced push now (the app is leaving the foreground).
  /// Nothing pending means nothing to do.
  Future<void> flushPendingSync() async {
    final Timer? pending = _editSyncTimer;
    if (pending == null || !pending.isActive) return;
    pending.cancel();
    await _runEditSync();
  }

  /// Finishes work a phone could not: failed rows retried through the normal
  /// enqueue funnel, and completed rows enrichment never reached. Last 24 h
  /// only, once per row per session. Never touches a source file; status
  /// changes only through [retryTranscription] / [retryEnrichment].
  Future<void> resumeUnfinishedOnDispatcher() async {
    if (_disposed || !_initialized || _indexUnreadable) return;
    final DateTime cutoff = DateTime.now().subtract(const Duration(hours: 24));
    final List<Recording> snapshot = List<Recording>.of(_recordings);
    for (final Recording row in snapshot) {
      if (_disposed) return;
      if (row.createdAt.isBefore(cutoff)) continue;
      try {
        if (row.status == RecordingStatus.failed) {
          if ((row.transcript ?? '').trim().isNotEmpty) continue;
          if (row.error == 'Cancelled by user') continue;
          if (_dispatcherTranscriptionTried.contains(row.id)) continue;
          // `_enqueueProcessing` refuses a row whose media has not landed;
          // such a row must stay eligible for a later tick.
          if (!_allSourcesLocal(row)) continue;
          _dispatcherTranscriptionTried.add(row.id);
          await retryTranscription(row.id);
        } else if (row.status == RecordingStatus.completed &&
            row.category == null &&
            (row.transcript ?? '').trim().isNotEmpty) {
          if (_enrichmentService is DisabledEnrichmentService) continue;
          if (_enrichingIds.contains(row.id)) continue;
          if (!_dispatcherEnrichmentTried.add(row.id)) continue;
          await retryEnrichment(row.id);
        }
      } catch (exception) {
        _logSink.log(
          'Dispatcher resume failed: $exception',
          level: LogLevel.error,
          recordingId: row.id,
        );
      }
    }
  }

  Future<CloudSyncReport> _performCloudSync({
    void Function(CloudSyncProgress)? onProgress,
  }) async {
    final AppDatabase db = await AppDatabase.getInstance();
    // Every one of the seven has to be wired for Supabase sync to run at
    // all — an unconfigured install, or one where Supabase was never
    // initialised, leaves this false and the coordinator simply skips the
    // slot. `!_indexUnreadable` is not optional: with the index unreadable
    // `_recordings` may already be `[]` (a fresh session that never got past `initialize()`), and an
    // empty snapshot would read as "everything was deleted locally" to the
    // push-side sweep — see the engine's own refusal for an empty outbox,
    // which this gate backs up rather than relies on alone.
    // A snapshot taken before initialize() is [] for the same reason an
    // unreadable index is, and the engine's fuse covers `recordings` only.
    final AuthIdentity? identity = _authGateway?.currentIdentity;
    final String? ownerId = identity?.id;
    final bool hasSupabase =
        _initialized &&
        !_indexUnreadable &&
        ownerId != null &&
        _syncTransportResolver != null &&
        _projectsRepository != null &&
        _clipboardRepository != null &&
        _syncDeviceId != null &&
        _applySyncedProjects != null &&
        _applySyncedProjectDelete != null;
    // Both resolved here, before either slot runs and with no await between
    // them, so the two slots of one run see the same key state: an E2EE key
    // arriving or leaving mid-run must not seal the rows and send the media
    // plain, or the reverse. The resolver gets the owner because an
    // envelope is bound to it, and the log so a row that fails to open is
    // reported where the Logs tab can see it.
    // A resolver may refuse the run (the E2EE wrapper does, when the signed-in
    // user changed under it or its key is still loading); that is a failed
    // slot with the reason, never a run in plaintext and never a throw out
    // of `syncCloud`, which the launch and edit paths do not catch.
    SyncTransport? transport;
    MediaObjectStore? mediaStore;
    String? resolveFailure;
    // The account binding (#206) is asked before either resolver: a paused
    // run resolves neither, so it cannot reach the server or the bucket. A
    // gate that throws pauses the run too — it never fails `syncCloud`.
    final String? bindingFailure = hasSupabase
        ? await _checkSyncBinding(identity!)
        : null;
    if (hasSupabase && bindingFailure != null) {
      resolveFailure = bindingFailure;
    } else if (hasSupabase) {
      try {
        transport = _syncTransportResolver(ownerId, _logSink);
        mediaStore = _mediaStoreResolver?.call(ownerId);
      } catch (error) {
        transport = null;
        mediaStore = null;
        resolveFailure = error is StateError ? error.message : '$error';
      }
    }
    final SyncTransport? resolvedTransport = transport;
    final MediaObjectStore? resolvedMediaStore = mediaStore;

    final CloudSyncCoordinator coordinator = CloudSyncCoordinator(
      syncSupabase: hasSupabase
          ? () async {
              if (resolvedTransport == null) {
                return SupabaseSyncResult(
                  failureReason: resolveFailure ?? 'sync skipped',
                );
              }
              // `ensureSyncDeviceId()` returns null rather than minting and
              // persisting an id when `SettingsController.initialize()`
              // never actually loaded settings — writing one in that state
              // would overwrite `settings.json` with defaults. Skip the
              // slot the same way an unconfigured install would.
              final String? deviceId = await _syncDeviceId();
              if (deviceId == null) {
                return const SupabaseSyncResult(
                  failureReason: 'sync skipped: settings unavailable',
                );
              }
              final SyncRowsStore store = SyncRowsStore(db.rawDb);
              final SyncSnapshot snapshot = SyncSnapshot(
                recordings: List<Recording>.of(_recordings),
                projects: await _projectsRepository.loadAll(),
                clipboardItems: await _clipboardRepository.getItems(),
                revisions: _history.allRevisions(),
                device: SyncRowCodec.device(
                  id: deviceId,
                  name: Platform.localHostname,
                  platform: Platform.operatingSystem,
                  appVersion: _appVersion?.call(),
                ),
              );
              return SyncEngine(
                transport: resolvedTransport,
                bookkeeping: store,
                applier: RepositorySyncApplier(
                  applySyncedRecordings: applySyncedRecordings,
                  applySyncedProjects: _applySyncedProjects,
                  applySyncedProjectDelete: _applySyncedProjectDelete,
                  clipboard: _clipboardRepository,
                  revisions: _revisionsRepository,
                  applySyncedRecordingDelete: applySyncedRecordingDelete,
                  recordingExists: _hasRecording,
                ),
                log: _logSink,
                syncClipboard: _syncClipboard?.call() ?? false,
              ).run(snapshot);
            }
          : null,
      // After the metadata slot: its pull is what adds the rows whose media
      // this fetches. Reads `_recordings` at call time, not the snapshot the
      // metadata slot captured before its pull.
      syncMedia:
          hasSupabase && bindingFailure == null && resolvedMediaStore != null
          ? () async {
              await _rerootSyncedPaths();
              // The media counterpart of the #377 row rule: an object that
              // does not open as sealed is read raw only for a recording this
              // device has bookkept as plaintext (`sealed = 0`).
              final Map<String, SyncRowState> rowStates = SyncRowsStore(
                db.rawDb,
              ).loadTable(SyncTable.recordings.serverName);
              return MediaSyncService(
                store: resolvedMediaStore,
                log: _logSink,
                mayReadPlaintext: plaintextReadGate(rowStates),
                quarantine: SqliteMediaQuarantine(db.rawDb),
                // A capture deleted while its download was in flight must
                // not come back as an orphan the next launch re-adopts.
                stillWanted: (MediaSyncJob job) => _recordings.any(
                  (Recording r) =>
                      !_deleting.contains(r.id) &&
                      r.segments.any(
                        (CaptureSegment s) => s.filePath == job.localPath,
                      ),
                ),
              ).sync(
                MediaSyncJob.forRecordings(_recordings),
                downloadRoot: (await _repository.recordingsDirectory()).path,
              );
            }
          : null,
    );

    _lastCloudSyncReport = await coordinator.sync(onProgress: onProgress);
    if (_revisionsRepository != null &&
        ((_lastCloudSyncReport!.supabase?.pulled ?? 0) > 0 ||
            (_lastCloudSyncReport!.supabase?.tombstonesApplied ?? 0) > 0)) {
      await _history.loadRevisions();
    }
    // Only a run that reached the metadata slot can have pulled a tombstone.
    if (_lastCloudSyncReport!.supabase != null) await _housekeepTrash();
    // A pulled row that was mid-pipeline on the device that made it can now
    // be processed here; the funnel filters everything else out by status.
    if ((_lastCloudSyncReport!.media?.downloaded ?? 0) > 0) {
      await resumeInterruptedProcessing();
    }
    _logSink.log(
      _lastCloudSyncReport!.message,
      level: _lastCloudSyncReport!.success ? LogLevel.info : LogLevel.warn,
    );
    if (!_disposed) notifyListeners();
    return _lastCloudSyncReport!;
  }

  /// Asks the account-binding gate whether this run may proceed; null when
  /// it may, the slot's failure reason when it is paused.
  Future<String?> _checkSyncBinding(AuthIdentity identity) async {
    final gate = _syncBindingGate;
    if (gate == null) return null;
    try {
      // Only what this run would actually push counts: clipboard items stay
      // local while clipboard sync is off.
      final bool libraryIsEmpty =
          _recordings.isEmpty &&
          (await _projectsRepository!.loadAll()).isEmpty &&
          (!(_syncClipboard?.call() ?? false) ||
              (await _clipboardRepository!.getItems()).isEmpty);
      final SyncGateDecision decision = await gate(
        identity,
        libraryIsEmpty: libraryIsEmpty,
      );
      return decision.reason;
    } catch (_) {
      return 'sync paused: the account binding could not be checked';
    }
  }

  /// Bring source files with no index row back into the queue.
  ///
  /// The counterpart to the write guard: that stops history from being lost
  /// going forward, this recovers what an earlier build already lost. A capture
  /// is only ever *indexed* after its source file is written and verified, so a
  /// source with no row can only mean the row went missing — never that the
  /// capture was incomplete.
  ///
  /// **Called by the shell after [initialize], deliberately not from inside
  /// it.** It is the one operation here that reads the recordings *directory*
  /// rather than the index, so it is the one operation an in-memory repository
  /// fake cannot stand in for — leaving it in `initialize` made every widget
  /// test scan the developer's real capture folder. Keeping it a separate,
  /// explicit call also matches what it is: a repair, not part of loading.
  ///
  /// Best-effort, on the [_copyToClipboard] contract: it never touches an
  /// existing item, and it swallows its own errors into the log, so a failed
  /// scan costs a recovery rather than a start-up.
  Future<void> recoverOrphans() async {
    if (_disposed) return;
    if (_indexUnreadable) return;
    await _housekeepTrash();
    try {
      final List<Recording> orphans = await _repository.findOrphans(
        _recordings,
      );
      if (orphans.isEmpty || _disposed) return;

      // The scan awaited IO, so both facts are read now, not before it: the
      // take still being recorded has its file on disk with bytes in it, and a
      // capture persisted during the scan owns its file by name already.
      final Set<String> claimed = <String>{
        if (_isRecording && _activeFilePath != null)
          p.basename(_activeFilePath!),
        for (final Recording item in _recordings)
          for (final CaptureSegment segment in item.segments)
            p.basename(segment.filePath),
      };
      orphans.removeWhere(
        (Recording orphan) => claimed.contains(p.basename(orphan.filePath)),
      );
      if (orphans.isEmpty) return;

      _recordings = <Recording>[
        ..._recordings,
        ...orphans,
      ]..sort((Recording a, Recording b) => b.createdAt.compareTo(a.createdAt));
      await _persistAll();
      unawaited(
        _hashInBatch(<({String id, int segmentIndex})>[
          // A recovered orphan is always a single-segment capture — the row it
          // lost is the only place a fragment list could have lived.
          for (final Recording orphan in orphans)
            (id: orphan.id, segmentIndex: 0),
        ]),
      );
      _logSink.log(
        'Recovered ${orphans.length} capture(s) with no index entry — '
        'restored as raw and queued for processing.',
        level: LogLevel.warn,
      );
      // Queued here rather than left to the start-up sweep, because this runs
      // *after* `initialize()` — the shell reads the real recordings directory,
      // so it cannot live inside loading. Without this the row a user just lost
      // and got back sits `saved` until the launch after next.
      for (final Recording orphan in orphans) {
        await _enqueueProcessing(orphan.id);
      }
    } catch (exception) {
      _logSink.log('Orphan recovery failed: $exception', level: LogLevel.warn);
    }
  }

  /// Give every video on disk a poster, whether or not it is ever processed
  /// again.
  ///
  /// Without this the frame is only ever pulled from `_processOne`, so a clip
  /// ingested before posters existed — or one whose poster file was cleaned up
  /// — keeps the generic movie glyph until the user happens to hit retry, which
  /// there is no reason to do on an item that already succeeded.
  ///
  /// Best-effort like everything else on this path: [_extractPoster] swallows
  /// its own errors, an item that already has its frame on disk costs one
  /// `stat`, and the in-flight mutex keeps this off the drain loop's toes.
  Future<void> _backfillPosters() async {
    final List<String> videos = _recordings
        .where((Recording item) => item.type == CaptureType.video)
        .map((Recording item) => item.id)
        .toList();
    for (final String id in videos) {
      if (_disposed) return;
      await _extractPoster(id);
    }
  }

  /// Give legacy and recovered captures a content fingerprint without holding
  /// up startup. Each row remains usable if its source cannot be read.
  Future<void> _backfillContentHashes() async =>
      _hashInBatch(<({String id, int segmentIndex})>[
        // Every segment, not every row: a capture whose first fragment was
        // hashed long ago still has an unhashed one after an append, and a row
        // that has never gained a fragment yields exactly the single
        // synthesised segment it always did.
        for (final Recording item in _recordings)
          for (final CaptureSegment segment in item.segments)
            if (segment.contentHash == null)
              (id: item.id, segmentIndex: segment.index),
      ]);

  /// Hash a whole set of sources, then persist them in **one** write.
  ///
  /// Routing each row through [_update] is what this replaces, and the cost was
  /// not theoretical: every call rewrites the entire `recordings.json`, deletes
  /// and re-inserts every row of the `recordings` table. On the first launch
  /// after this field shipped, a library of four hundred captures therefore
  /// paid four hundred whole-index rewrites on top of reading every source
  /// through SHA-256. The hashing still happens one file at a time — it is IO-bound and
  /// a stampede buys nothing — but the result lands once.
  ///
  /// Best-effort under the [_copyToClipboard] contract: a source that cannot be
  /// read costs its own fingerprint and nothing else, and a disposal mid-sweep
  /// drops the rows not yet hashed rather than writing a partial result.
  Future<void> _hashInBatch(
    List<({String id, int segmentIndex})> targets,
  ) async {
    if (targets.isEmpty) return;
    final Map<String, String> hashed = <String, String>{};
    for (final ({String id, int segmentIndex}) target in targets) {
      if (_disposed) return;
      final String? hash = await _hashSource(
        target.id,
        segmentIndex: target.segmentIndex,
      );
      if (hash != null) hashed['${target.id}#${target.segmentIndex}'] = hash;
    }
    if (_disposed || hashed.isEmpty) return;

    bool changed = false;
    final List<Recording> updated = <Recording>[];
    for (final Recording item in _recordings) {
      // The row-level field describes segment 0 and nothing else — it is what
      // the archive deduplicates on, so it is never recomputed across the list.
      final String? rowHash = hashed['${item.id}#0'];
      final bool setsRow = rowHash != null && item.contentHash == null;

      // Left without a `segments` key on purpose: the synthesised segment of a
      // capture that never gained a fragment reads the row-level hash, so
      // materialising the list here would cost the byte-for-byte
      // serialisation and buy nothing.
      if (!item.hasStoredSegments) {
        if (!setsRow) {
          updated.add(item);
          continue;
        }
        changed = true;
        updated.add(item.copyWith(contentHash: rowHash));
        continue;
      }

      bool touched = false;
      final List<CaptureSegment> segments = <CaptureSegment>[];
      for (final CaptureSegment segment in item.segments) {
        final String? hash = hashed['${item.id}#${segment.index}'];
        if (hash == null || segment.contentHash != null) {
          segments.add(segment);
          continue;
        }
        touched = true;
        segments.add(segment.copyWith(contentHash: hash));
      }
      if (!touched && !setsRow) {
        updated.add(item);
        continue;
      }
      changed = true;
      updated.add(
        item.copyWith(
          segments: touched ? segments : null,
          contentHash: setsRow ? rowHash : null,
        ),
      );
    }
    _recordings = updated;
    if (!changed) return;

    await _persistAll();
    // Re-checked *after* the write, not only before it: this runs unawaited
    // from `recoverOrphans` and from start-up, so a dispose can land inside
    // `_persistAll` and `notifyListeners` on a disposed notifier throws. The
    // rows are already on disk either way.
    if (_disposed) return;
    notifyListeners();
    _logSink.log('Stored ${hashed.length} source fingerprint(s).');
  }

  /// Stream the immutable source through SHA-256 and persist only the hash.
  ///
  /// The id is claimed before the first await, making this a single-flight
  /// operation between capture-time scheduling and startup backfill. Errors
  /// are evidence in Logs, not status changes: a capture without a hash is
  /// still a complete capture and can be retried on the next launch.
  Future<void> _computeContentHash(String id, {int segmentIndex = 0}) async {
    final String? hash = await _hashSource(id, segmentIndex: segmentIndex);
    if (hash == null || _disposed) return;
    // One mutation, not two. `_update` rewrites the whole index, and a second
    // pass would also widen the window in which a delete can land between the
    // two writes.
    bool wroteHash = false;
    await _update(id, (Recording current) {
      wroteHash = current.segments.any(
        (CaptureSegment each) =>
            each.index == segmentIndex && each.contentHash == null,
      );
      // A row that has never gained a fragment is left without a `segments`
      // key: its synthesised segment reads the row-level hash, so writing the
      // list here would cost the byte-for-byte serialisation for nothing.
      if (!current.hasStoredSegments) {
        return segmentIndex == 0 && current.contentHash == null
            ? current.copyWith(contentHash: hash)
            : current;
      }
      return current.copyWith(
        segments: <CaptureSegment>[
          for (final CaptureSegment segment in current.segments)
            if (segment.index == segmentIndex && segment.contentHash == null)
              segment.copyWith(contentHash: hash)
            else
              segment,
        ],
        // The row-level field describes segment 0 exactly — it is the
        // archive's deduplication contract, so it is written from that
        // segment and never computed across the list.
        contentHash: segmentIndex == 0 && current.contentHash == null
            ? hash
            : null,
      );
    });
    _logSink.log('Source fingerprint stored.', recordingId: id);
    // The first push can have left before the hash landed; the fingerprint is
    // what lets the other device fetch the media. A hash that was already
    // there (a pulled row) is not a local change.
    if (wroteHash) _scheduleEditSync();
  }

  /// The fingerprint alone — no write, so a caller sweeping many rows can
  /// persist them together. Null means "no fingerprint for this one", never a
  /// failed capture.
  Future<String?> _hashSource(
    String id, {
    int segmentIndex = 0,
    bool replace = false,
  }) async {
    final int index = _recordings.indexWhere((Recording item) => item.id == id);
    if (index < 0) return null;
    final CaptureSegment? segment = _recordings[index].segments
        .where((CaptureSegment each) => each.index == segmentIndex)
        .firstOrNull;
    if (segment == null || (!replace && segment.contentHash != null)) {
      return null;
    }
    // Keyed per segment: two fragments of one capture are two distinct files
    // and must not exclude each other from the sweep.
    final String key = '$id#$segmentIndex';
    if (!_hashesInFlight.add(key)) return null;
    try {
      return await _contentHasher.hash(File(segment.filePath));
    } catch (exception) {
      _logSink.log(
        'Source fingerprint unavailable: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
      return null;
    } finally {
      _hashesInFlight.remove(key);
    }
  }

  /// Re-measures a segment whose file changed after it was indexed.
  ///
  /// The row is written the moment the source is verified, and on a hung
  /// stop that is while the encoder is still alive: `sizeBytes` and the
  /// fingerprint then describe a prefix of the take, and the fingerprint's
  /// null guard means the backfill never looks again. Size is the cheap
  /// evidence — one `stat` per job — and only a changed size earns a second
  /// hash, which is why this may overwrite a stored fingerprint where
  /// `_computeContentHash` never does. Legacy rows carry `0` and have no
  /// measurement to compare against, so they are left to the backfill.
  Future<void> _refreshSegmentIdentity(String id, CaptureSegment segment) async {
    if (segment.sizeBytes == 0) return;
    final int sizeBytes;
    try {
      final File file = File(segment.filePath);
      if (!await file.exists()) return;
      sizeBytes = await file.length();
    } catch (_) {
      return;
    }
    if (sizeBytes == segment.sizeBytes) return;
    // The startup backfill may already be reading this very file: it started
    // beside the resume sweep that queued this job. Its answer is not wanted
    // — it read whatever the file was when it opened it — but its key is,
    // and giving up here would leave the size stale for as long as the
    // transcript then succeeds. Wait for the turn rather than skip it.
    final String key = '$id#${segment.index}';
    while (_hashesInFlight.contains(key)) {
      if (_disposed) return;
      await Future<void>.delayed(Duration.zero);
    }
    final String? hash = await _hashSource(
      id,
      segmentIndex: segment.index,
      replace: true,
    );
    if (hash == null || _disposed) return;
    // One mutation, mirroring `_computeContentHash`: a row that never gained a
    // fragment stays without a `segments` key, and the row-level fields are
    // written from segment 0 only.
    bool wroteHash = false;
    await _update(id, (Recording current) {
      wroteHash = current.segments.any(
        (CaptureSegment each) =>
            each.index == segment.index &&
            (each.contentHash != hash || each.sizeBytes != sizeBytes),
      );
      final bool isRow = segment.index == 0;
      if (!current.hasStoredSegments) {
        return isRow
            ? current.copyWith(sizeBytes: sizeBytes, contentHash: hash)
            : current;
      }
      return current.copyWith(
        segments: <CaptureSegment>[
          for (final CaptureSegment each in current.segments)
            if (each.index == segment.index)
              each.copyWith(sizeBytes: sizeBytes, contentHash: hash)
            else
              each,
        ],
        sizeBytes: isRow ? sizeBytes : null,
        contentHash: isRow ? hash : null,
      );
    });
    _logSink.log(
      'Source changed after it was indexed · ${segment.sizeBytes} B → '
      '$sizeBytes B · fingerprint refreshed.',
      recordingId: id,
    );
    if (wroteHash) _scheduleEditSync();
  }

  Future<void> startRecording({String? appendTo}) async {
    // The camera page owns the microphone while it is open; two takers on one
    // input fail in ways the user cannot act on, so say it instead.
    if (_cameraCaptureActive) {
      _error = _cameraOpenError;
      notifyListeners();
      return;
    }
    if (_isStartingRecording) return;
    // Set before the first await: `_isRecording` only flips after the
    // recorder has opened, and a camera capture started in that gap would
    // otherwise find nothing to refuse.
    _isStartingRecording = true;
    try {
      await _startRecording(appendTo: appendTo);
    } finally {
      _isStartingRecording = false;
    }
  }

  Future<void> _startRecording({String? appendTo}) async {
    // Before the first load the list is empty, not right: persisting now would
    // overwrite recordings.json with just this capture (see addTextNote).
    if (!_initialized) {
      if (!_indexUnreadable) {
        _error = 'Captures are still loading — try again.';
        notifyListeners();
      }
      return;
    }
    if (_isRecording || _isBusy) return;
    _error = null;

    final bool allowed = await _recorder.hasPermission();
    if (!allowed) {
      _error = 'Microphone permission denied.';
      _logSink.log('Microphone access refused.', level: LogLevel.error);
      notifyListeners();
      return;
    }

    // An append writes `<parent>-<n>.m4a` beside the capture it belongs to; a
    // standalone capture keeps its own uuid. Resolved before the mic opens, so
    // a parent deleted mid-capture is caught at attach time rather than
    // silently producing a file no row will ever claim.
    final int? appendIndex = appendTo == null
        ? null
        : _nextSegmentIndexFor(appendTo);
    if (appendTo != null && appendIndex == null) {
      _error = 'The capture this fragment belongs to is gone.';
      notifyListeners();
      return;
    }
    _appendTargetId = appendTo;
    _activeSegmentIndex = appendIndex;

    final String id = const Uuid().v4();
    // A fragment appended to an existing capture stays m4a: its parent's
    // segment 0 may be anything, and one live text stream per fragment would
    // need merging into the parent's transcript. Logged once.
    final LiveTranscriptionService liveService = _liveTranscription();
    bool useLive = appendTo == null && liveService.isAvailable;
    if (appendTo != null && liveService.isAvailable && !_loggedLiveAppend) {
      _loggedLiveAppend = true;
      _logSink.log(
        'Live dictation is not used for appended fragments — they record '
        'as m4a and are transcribed after stop.',
      );
    }
    File audioFile = useLive
        ? await _repository.createSourceFile(id, 'wav')
        : appendTo == null
        ? await _repository.createAudioFile(id)
        : await _repository.createSegmentFile(appendTo, appendIndex!, 'm4a');
    _activeFilePath = audioFile.path;
    _activeId = id;
    // Seeded from the active project, then editable for the duration of this
    // capture only. A hotkey recording starts before any UI can be touched, so
    // the choice has to be changeable *while* the mic is live rather than
    // before it opens.
    _recordingProjectId = activeProjectId;
    _recordingProjectPicked = false;

    // Inside a try for the same reason the amplitude subscription is: this
    // buys the capture the right to *continue* off-screen, and a capture that
    // works while the app is visible is strictly better than none. A phone
    // that refuses the service costs the background guarantee, never the
    // recording.
    try {
      await _captureSession.begin();
    } catch (exception) {
      _logSink.log(
        'Background capture unavailable — recording will stop if the app '
        'leaves the screen: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
    }

    // Bounded on the same reasoning as the stop below it, and for the failure
    // that follows one: a recorder left wedged by a `stop()` that timed out
    // opens its own `start()` by awaiting that same unfinished call, so without
    // a bound here the next capture hangs before `_isRecording` is ever set —
    // no capture screen, no spinner, no error, a RECORD button that does
    // nothing. The mic is unrecoverable in-process either way; saying so is the
    // part that is fixable.
    try {
      if (useLive) {
        try {
          _liveTake = await _startLiveTake(liveService, audioFile, id);
        } catch (exception) {
          // Live text is a bonus on top of the recording, so a live start that
          // fails must not cost the take: record it as m4a on a fresh file and
          // transcribe it after stop. `_startLiveTake` already tore down the
          // session and the writer; the half-open WAV goes so the orphan sweep
          // does not adopt a take that never started.
          _logSink.log(
            'Live dictation could not start — recording as m4a instead: '
            '$exception',
            level: LogLevel.warn,
            recordingId: id,
          );
          try {
            if (await audioFile.exists()) await audioFile.delete();
          } catch (_) {}
          useLive = false;
          audioFile = await _repository.createAudioFile(id);
          _activeFilePath = audioFile.path;
        }
      }
      if (!useLive) {
        await _recorder
            .start(
              RecordConfig(
                encoder: AudioEncoder.aacLc,
                sampleRate: _audioConfig.sampleRate,
                numChannels: _audioConfig.numChannels,
                bitRate: _audioConfig.bitRate,
              ),
              path: audioFile.path,
            )
            .timeout(_recorderTimeout);
      }
    } catch (exception) {
      // Two different failures, and "restart the app" is only right for one of
      // them: a timeout here means the platform recorder is still wedged by the
      // previous capture, while a plain throw is a mic already in use or an
      // encoder the device refuses — neither of which a restart fixes, and both
      // of which the user can only act on if they see what was actually said.
      _error = exception is TimeoutException
          ? 'The recorder did not start — it is still held by the previous '
                'capture. Restart the app to record again.'
          : 'The recorder could not start: $exception';
      _logSink.log(
        'Recorder failed to start: $exception',
        level: LogLevel.error,
        recordingId: id,
      );
      _activeFilePath = null;
      _activeId = null;
      _recordingProjectId = null;
      _appendTargetId = null;
      _activeSegmentIndex = null;
      _endCaptureSession();
      notifyListeners();
      return;
    }
    _logSink.log(
      useLive
          ? 'Live recording started · ${liveService.sampleRate} Hz · mono PCM'
          : 'Recording started · ${_audioConfig.sampleRate} Hz · '
                '${_audioConfig.numChannels} channel(s) · ${_audioConfig.bitRate ~/ 1000} kbps',
      recordingId: id,
    );

    _stopwatch
      ..reset()
      ..start();
    // Reset before the first tick lands, or the label shows the previous
    // recording's duration for up to 250 ms.
    _elapsedTicker.value = Duration.zero;
    // Ticks into `elapsedTicker` rather than notifyListeners(): the elapsed time
    // is read in exactly one place (the capture FAB's mm:ss label), but a
    // controller-wide notification rebuilds the whole page — and the shell's
    // IndexedStack builds all four tabs, so Logs would re-scan its 500-event
    // buffer four times a second while nobody is looking at it.
    _timer = Timer.periodic(const Duration(milliseconds: 250), _onTick);
    _listenToLevel();
    _isRecordingPaused = false;
    _isRecording = true;
    // Best effort: the binding only helps a crash mid-take find its audio
    // again, and a draft that cannot be written must not cost the recording.
    if (appendTo == null) unawaited(_bindDraftAudio(id));
    notifyListeners();
  }

  /// Opens the live session, the WAV and the PCM stream for one take.
  ///
  /// The WAV is open before the first chunk arrives and every chunk is written
  /// to it **before** it is offered to the session, so the live text can only
  /// ever be a bonus on top of audio that is already on disk. On failure the
  /// take is torn down here and the exception rethrown to the caller.
  Future<_LiveTake> _startLiveTake(
    LiveTranscriptionService service,
    File file,
    String id,
  ) async {
    final LiveTranscriptionSession session = service.start();
    WavStreamWriter? writer;
    _LiveTake? take;
    try {
      writer = await _liveWavOpener(file, sampleRate: service.sampleRate);
      take = _LiveTake(
        session: session,
        writer: writer,
        file: file,
        sampleRate: service.sampleRate,
        provider: service.usageProvider,
        model: service.usageModel,
      );
      final Stream<Uint8List> stream = await _recorder
          .startStream(
            RecordConfig(
              encoder: AudioEncoder.pcm16bits,
              sampleRate: service.sampleRate,
              numChannels: 1,
            ),
          )
          .timeout(_recorderTimeout);
      _liveTicker.value = const LiveTranscript();
      take.updatesSub = session.updates.listen((LiveTranscript update) {
        _liveTicker.value = update;
        // The first reason only: a dead session emits one failed update, and
        // the log should say why live text stopped without repeating itself.
        if (update.failed && !take!.deathLogged) {
          take.deathLogged = true;
          _logSink.log(
            'Live transcription stopped — the take is still recorded and '
            'will be transcribed after stop: '
            '${update.reason ?? 'no reason given'}',
            level: LogLevel.warn,
            recordingId: id,
          );
        }
      }, onError: (Object _) {});
      take.audioSub = stream.listen(
        (Uint8List chunk) => _onLiveChunk(take!, chunk, id),
        onError: (Object exception) {
          take!.audioErrors++;
          _logSink.log(
            'Live audio stream error: $exception',
            level: LogLevel.warn,
            recordingId: id,
          );
        },
        onDone: () {
          if (!take!.audioDone.isCompleted) take.audioDone.complete();
        },
      );
      return take;
    } catch (_) {
      if (take != null) {
        await _abandonLiveTake(take);
        // A `startStream` that timed out may still be mid-start; the m4a
        // fallback's `start()` would then race it. Best effort and bounded.
        try {
          await _recorder.stop().timeout(_recorderTimeout);
        } catch (_) {}
      } else {
        unawaited(session.cancel().catchError((Object _) {}));
        try {
          await writer?.close();
        } catch (_) {}
      }
      _liveTicker.value = null;
      rethrow;
    }
  }

  void _onLiveChunk(_LiveTake take, Uint8List chunk, String id) {
    // Copied: the writer flushes later and the recorder may reuse its buffer.
    unawaited(
      take.writer.write(Uint8List.fromList(chunk)).catchError((Object e) {
        if (take.writeFailureLogged) return;
        take.writeFailureLogged = true;
        _logSink.log(
          'Live WAV write failed: $e',
          level: LogLevel.error,
          recordingId: id,
        );
      }),
    );
    try {
      take.session.addAudio(chunk);
    } catch (exception) {
      if (take.sessionFailureLogged) return;
      take.sessionFailureLogged = true;
      _logSink.log(
        'Live session refused audio — the take is still recorded: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
    }
  }

  /// Stops listening to the take's stream and closes its WAV. The session is
  /// left alone: `stopRecording` finishes it, a discard cancels it.
  Future<void> _closeLiveTakeAudio(_LiveTake take) async {
    try {
      await take.audioDone.future.timeout(_recorderTimeout);
    } catch (_) {}
    try {
      await take.audioSub?.cancel();
    } catch (_) {}
    try {
      await take.writer.close();
    } catch (exception) {
      _logSink.log('Live WAV close failed: $exception', level: LogLevel.warn);
    }
  }

  /// Drops a take without a result: session cancelled, WAV closed.
  Future<void> _abandonLiveTake(_LiveTake take) async {
    take.handedOff = true;
    try {
      await take.audioSub?.cancel();
    } catch (_) {}
    try {
      await take.updatesSub?.cancel();
    } catch (_) {}
    try {
      await take.session.cancel();
    } catch (_) {}
    try {
      await take.writer.close();
    } catch (_) {}
  }

  /// Drives the capture clock and, where a cap applies, saves at it.
  ///
  /// The cap is enforced here rather than in `RecordingView` because it is an
  /// invariant of the capture, not of a screen: it has to hold for a recording
  /// started from a global shortcut, and it must not depend on a widget being
  /// mounted. Ending the recording is deliberately a **save**, not a discard —
  /// the same `stopRecording` the SAVE button calls — because no path in this
  /// app throws a capture away, least of all one the app itself decided to end.
  ///
  /// Re-entrancy is already covered: `stopRecording` returns immediately unless
  /// `_isRecording && !_isBusy`, so the ticks that land while the save is in
  /// flight are no-ops, and the timer is cancelled inside it.
  void _onTick(Timer _) {
    if (_isRecordingPaused) return;
    _elapsedTicker.value = _stopwatch.elapsed;

    final TranscriptionCeiling? limit = recordingLimit;
    if (limit == null || _stopwatch.elapsed < limit.limit) return;

    _logSink.log(
      'Recording reached its length limit — saving now. ${limit.reason}.',
      level: LogLevel.warn,
      recordingId: _activeId,
    );
    unawaited(stopRecording());
  }

  /// Feed the capture screen's meter from the recorder's own amplitude stream.
  ///
  /// Wrapped because amplitude reporting is optional: a platform (or a test
  /// double) that does not implement it throws here, and a missing meter must
  /// never be the reason a recording fails to start.
  void _listenToLevel() {
    _levelTicker.value = 0;
    try {
      _amplitudeSub = _recorder
          .onAmplitudeChanged(const Duration(milliseconds: 120))
          .listen(
            (Amplitude amplitude) => _levelTicker.value = _isRecordingPaused
                ? 0
                : _normalizeLevel(amplitude.current),
            onError: (Object _) => _levelTicker.value = 0,
          );
    } catch (_) {
      _amplitudeSub = null;
    }
  }

  /// dBFS → `0`–`1`. Everything below −45 dB is silence for meter purposes;
  /// the floor the platforms report varies (−160, −120, −60), so clamping to a
  /// fixed window is what keeps the bars comparable across them.
  static double _normalizeLevel(double dbfs) {
    if (dbfs.isNaN || dbfs.isInfinite) return 0;
    return ((dbfs + 45) / 45).clamp(0, 1).toDouble();
  }

  /// Pause the native recorder without finalising or indexing its source.
  Future<void> toggleRecordingPause() async {
    if (!_isRecording || _isBusy) return;
    final bool wasPaused = _isRecordingPaused;
    _isBusy = true;
    _error = null;
    notifyListeners();
    try {
      if (wasPaused) {
        await _recorder.resume().timeout(_recorderTimeout);
        if (_disposed) return;
        _stopwatch.start();
      } else {
        await _recorder.pause().timeout(_recorderTimeout);
        if (_disposed) return;
        _stopwatch.stop();
        _elapsedTicker.value = _stopwatch.elapsed;
        _levelTicker.value = 0;
      }
      _isRecordingPaused = !wasPaused;
      _logSink.log(
        wasPaused ? 'Recording resumed.' : 'Recording paused.',
        recordingId: _activeId,
      );
    } catch (exception) {
      if (_disposed) return;
      _error =
          'Could not ${wasPaused ? 'resume' : 'pause'} recording: $exception';
      _logSink.log(_error!, level: LogLevel.error, recordingId: _activeId);
    } finally {
      _isBusy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _resumeLinuxRecorder() async {
    // Linux pauses parecord with SIGSTOP. It must receive SIGCONT before the
    // backend's SIGTERM can finish it and finalise the encoder's output.
    try {
      await _recorder.resume().timeout(_recorderTimeout);
    } catch (exception) {
      _logSink.log(
        'Could not release paused recorder before stopping: $exception',
        level: LogLevel.warn,
        recordingId: _activeId,
      );
    }
  }

  Future<String?> _stopCaptureRecorder() async {
    if (_isRecordingPaused && Platform.isLinux) await _resumeLinuxRecorder();
    return _recorder.stop().timeout(_recorderTimeout);
  }

  Future<void> stopRecording() async {
    if (!_isRecording || _isBusy) return;
    _isBusy = true;
    notifyListeners();

    final _LiveTake? take = _liveTake;
    int? truncatedSeconds;
    try {
      String? stoppedPath;
      // Held rather than dropped: if the salvage below finds nothing, this is
      // the *cause* and "the file was not persisted" is only its consequence.
      // Reporting the consequence would leave the user's banner explaining that
      // an empty file is empty while the disconnected input it came from is
      // only in the Logs tab.
      Object? stopFailure;
      // Bounded, because the failure that actually cost a take was not a throw:
      // `stop()` returned neither. A pending future never reaches this `catch`,
      // never reaches the `finally` either, and so holds `_isBusy` true for the
      // rest of the session — the capture screen stays open, `discardRecording`
      // shares the same guard and goes silently dead, and the finished audio
      // sits on disk with no row pointing at it until the next launch adopts it
      // as an orphan. The timeout converts that into the throw the salvage
      // below was already written for.
      //
      // Caught rather than allowed to reach the outer `catch`, because a throw
      // here says nothing about whether there is audio to keep: the encoder has
      // been writing to `_activeFilePath` for the whole capture, and the file is
      // sitting there with the take in it. Left to fail, the capture becomes an
      // orphan that `recoverOrphans()` re-adopts — on the *next launch*, which
      // is a restart later than the user needs to hear about it. Falling through
      // salvages the same file, now, and visibly.
      //
      // Worth stating because the recovery is real but partial: a stop that
      // failed part-way may leave the MP4 container without its `moov` atom, so
      // the row can point at audio that will not play. That is still strictly
      // better than losing it, and it is exactly what the orphan sweep would
      // have adopted anyway. The emptiness check below is what separates this
      // from the case where nothing was written at all.
      try {
        stoppedPath = await _stopCaptureRecorder();
      } catch (exception) {
        stopFailure = exception;
        _logSink.log(
          'Recorder failed to stop cleanly — salvaging the file on disk: '
          '$exception',
          level: LogLevel.warn,
          recordingId: _activeId,
        );
        // A timeout is not the same failure as a throw, and only one of them
        // needs saying out loud. A throw is the platform reporting a stop that
        // finished unhappily; a timeout means the call is *still pending*, so
        // the mic stays held for the rest of the session and the next RECORD
        // press fails too. The salvage below keeps the take either way — this
        // reports the part the take cannot. Overwritten by the outer `catch` if
        // the salvage then fails, which is the more urgent news.
        if (exception is TimeoutException) {
          _error =
              'The recorder did not release the microphone — the take is being '
              'saved, but restart the app before recording again.';
        }
      }
      // A live take has no path from `stop()`: the stream drains, the WAV is
      // closed (which patches its sizes), and the file is the one opened at
      // start. Everything after this point is the ordinary save.
      if (take != null) {
        await _closeLiveTakeAudio(take);
        stoppedPath = take.file.path;
        if (take.writer.failed) {
          truncatedSeconds = take.writer.bytesWritten ~/ (take.sampleRate * 2);
          // The session kept hearing the take, so a complete live transcript is
          // still the only full record of it and is used as usual.
          _logSink.log(
            'The audio file was truncated at ~$truncatedSeconds s — a disk write '
            'failed and the rest of the take was not saved. Only the live '
            'transcript, if complete, covers the whole take.',
            level: LogLevel.error,
            recordingId: _activeId,
          );
        }
      }
      if (take != null && take.audioErrors > 0) {
        _logSink.log(
          '${take.audioErrors} audio stream errors during the take; the WAV '
          'may have gaps.',
          level: LogLevel.error,
          recordingId: _activeId,
        );
      }
      // Stopped here rather than in the teardown below so `durationMs` is the
      // length of the audio, not of the audio plus the two `stat` calls that
      // verify it.
      _stopwatch.stop();

      final String? path = stoppedPath ?? _activeFilePath;
      if (path == null) {
        throw FileSystemException('Recorder did not return a file path.');
      }

      final File file = File(path);
      // One `length()` call serves both jobs: it is the emptiness check that
      // gates persistence, and it is the size the card reports afterwards.
      final int sizeBytes = await file.exists() ? await file.length() : 0;
      // A WAV that holds only its header is as empty as a zero-length file.
      if (sizeBytes <= (take != null ? WavStreamWriter.headerBytes : 0)) {
        if (take != null) await _abandonLiveTake(take);
        // Deleted rather than left where it is, and this is the one place in
        // the app that deletes a source outside `deleteRecording`. It does not
        // weaken persist-before-process: an empty file is not a capture the app
        // ever accepted, and nothing downstream will ever look at it again —
        // `findOrphans` skips zero-length files, so left here it is litter that
        // only ever accumulates. Swallowed because the failure being reported
        // is the one that matters; a delete that also fails must not replace it.
        try {
          await file.delete();
        } catch (_) {}
        if (stopFailure != null) throw stopFailure;
        throw FileSystemException(
          'Recording file was not persisted correctly.',
          path,
        );
      }

      // The append branch, after the very check that proves there is audio to
      // keep: the parent row is not touched until the fragment's file is
      // verified, so a capture that fails here is left byte for byte as it was.
      final String? parentId = _appendTargetId;
      final int? segmentIndex = _activeSegmentIndex;
      if (parentId != null && segmentIndex != null) {
        await _attachSegment(
          parentId,
          CaptureSegment(
            index: segmentIndex,
            filePath: path,
            type: CaptureType.audioRecording,
            createdAt: DateTime.now(),
            durationMs: _stopwatch.elapsedMilliseconds,
            sizeBytes: sizeBytes,
          ),
        );
        return;
      }

      // Use the id generated at record start rather than parsing it back out of
      // the filename: extensions vary per capture type, and the round-trip
      // through the path was the only thing coupling id to `.m4a`.
      final String id = _activeId ?? p.basenameWithoutExtension(path);
      final Recording saved = Recording(
        id: id,
        filePath: path,
        createdAt: DateTime.now(),
        durationMs: _stopwatch.elapsedMilliseconds,
        sizeBytes: sizeBytes,
        status: RecordingStatus.saved,
        type: CaptureType.audioRecording,
        // Read directly, with no `?? activeProjectId` fallback: `startRecording`
        // always seeds this, so null here means the user deliberately picked
        // NONE. Falling back would make "file this one nowhere" impossible to
        // express — the same three-state trap as the enrichment profile.
        projectId: _recordingProjectId,
        projectAuto: _recordingProjectId != null && !_recordingProjectPicked,
      );

      // Critical invariant: persist metadata only after the audio file exists.
      _recordings = <Recording>[saved, ..._recordings];
      await _persistAll();
      // Not after a hung stop: the call is still pending because the encoder
      // is still alive, so a fingerprint taken now covers a prefix of the take
      // — and, being non-null, would never be taken again. Null is the honest
      // state; the startup backfill and the drain's re-measure fill it once
      // the file has stopped changing.
      if (stopFailure is! TimeoutException) {
        unawaited(_computeContentHash(saved.id));
      } else {
        _logSink.log(
          'Fingerprint deferred — the encoder may still be writing.',
          recordingId: saved.id,
        );
      }
      unawaited(_gamificationController?.onCaptureCreated(_recordings.length));
      _logSink.log(
        'File verified and saved · $sizeBytes B',
        recordingId: saved.id,
      );

      _addedCapture.value = (seq: ++_addedCaptureSeq, id: saved.id);

      // The live text is asked for only now, after the audio is durably
      // indexed: it is a shortcut around the batch processor, never a
      // precondition of the save. A session that cannot vouch for its text
      // answers null and `_processOne` runs the processor on the WAV.
      if (take != null) {
        take.handedOff = true;
        _liveResults[saved.id] = _LiveResult(
          truncatedSeconds,
          take.session,
          take.provider,
          take.model,
          take.session.finish().then<String?>(
            (String text) => text,
            onError: (Object exception) {
              _logSink.log(
                'Live transcript unusable — transcribing after stop: '
                '$exception',
                level: LogLevel.warn,
                recordingId: saved.id,
              );
              return null;
            },
          ),
          audioErrors: take.audioErrors,
        );
      }

      // After the audio is durably indexed and before anything is processed:
      // the drain then runs once over the take *and* everything added beside
      // it, so the instruction and enrichment see the whole capture. Never
      // throws — an attachment that fails stays in the draft.
      await _attachDraft(saved.id);

      // Processing is a separate step and starts only after durable save.
      // Enqueue for background processing and return; the drain loop runs the
      // job off the capture lock so it never blocks the next capture.
      await _enqueueAfterPersist(saved.id);
    } catch (exception) {
      _error = exception.toString();
      _logSink.log(
        'Failed to save recording: $exception',
        level: LogLevel.error,
      );
    } finally {
      // Teardown belongs in `finally`, not after the `stop()` await. A recorder
      // that throws on stop — a disconnected input, a platform exception —
      // would otherwise leave `_isRecording` true with the 250 ms timer still
      // live: the capture screen never closes, and once a length cap exists the
      // tick calls straight back into this method four times a second for the
      // rest of the session. The capture is unrecoverable either way; being
      // stuck in it is the part that is fixable.
      _timer?.cancel();
      _timer = null;
      unawaited(_amplitudeSub?.cancel());
      _amplitudeSub = null;
      _levelTicker.value = 0;
      _liveTake = null;
      _liveTicker.value = null;
      if (take != null) {
        unawaited(take.updatesSub?.cancel());
        if (!take.handedOff) unawaited(_abandonLiveTake(take));
      }
      if (_stopwatch.isRunning) _stopwatch.stop();
      _isRecording = false;
      _isRecordingPaused = false;
      _isBusy = false;
      _activeFilePath = null;
      _activeId = null;
      // Cleared with the rest of the per-capture state: the next recording
      // seeds its own from the active project.
      _recordingProjectId = null;
      _appendTargetId = null;
      _activeSegmentIndex = null;
      // Here rather than after the try, so a save that threw still takes the
      // "recording" notification down. One left standing over a capture that
      // has ended claims the microphone is open when it is not.
      _endCaptureSession();
      notifyListeners();
    }
  }

  /// Releases the OS hold, swallowing whatever it throws.
  ///
  /// Unawaited on purpose: it is two platform messages with nothing to report,
  /// and every caller is a teardown path that must not gain a new way to
  /// block. The `ClipboardSink` contract, applied to the one seam whose
  /// failure would otherwise be visible as a stuck notification.
  void _endCaptureSession() {
    unawaited(
      _captureSession.end().catchError((Object exception) {
        _logSink.log(
          'Could not release the background capture hold: $exception',
          level: LogLevel.warn,
        );
      }),
    );
  }

  /// Abandon the recording in progress: stop the recorder and delete the file
  /// it was writing, without ever indexing it.
  ///
  /// The counterpart to [stopRecording], and the *only* capture path that ends
  /// with no item. It does not break the persist-before-process invariant, and
  /// the reason is the ordering that invariant describes: nothing has been
  /// written to `recordings.json` yet, so there is no row to contradict and no
  /// index to rewrite. The guarantee this app makes is about captures it has
  /// accepted — a capture the user cancels before it is accepted was never one.
  ///
  /// Deleting the partial `.m4a` is the point rather than a tidy-up: leaving it
  /// on disk would let [recoverOrphans] adopt it on the next launch, which is
  /// exactly the take the user just said they did not want.
  Future<void> discardRecording() async {
    if (!_isRecording || _isBusy) return;
    _isBusy = true;
    notifyListeners();

    final String? id = _activeId;
    final _LiveTake? take = _liveTake;
    try {
      final String? stoppedPath = await _stopCaptureRecorder();
      _isRecording = false;
      _isRecordingPaused = false;
      if (take != null) await _abandonLiveTake(take);

      final String? path = stoppedPath ?? _activeFilePath;
      if (path != null) {
        final File file = File(path);
        if (await file.exists()) await file.delete();
      }
      _logSink.log(
        'Recording discarded before it was indexed — nothing was persisted.',
        level: LogLevel.warn,
        recordingId: id,
      );
    } catch (exception) {
      // The recording is gone either way; what can still fail here is the
      // delete, which leaves a file the orphan sweep would re-adopt. Say so.
      _error = exception.toString();
      _logSink.log(
        'Failed to discard recording: $exception',
        level: LogLevel.error,
        recordingId: id,
      );
    } finally {
      _timer?.cancel();
      _timer = null;
      unawaited(_amplitudeSub?.cancel());
      _amplitudeSub = null;
      _levelTicker.value = 0;
      _liveTake = null;
      _liveTicker.value = null;
      // Also when the recorder's stop threw: the session must not outlive a
      // take nobody will ever finish.
      if (take != null) unawaited(_abandonLiveTake(take));
      if (_stopwatch.isRunning) _stopwatch.stop();
      _isRecording = false;
      _isRecordingPaused = false;
      _isBusy = false;
      _activeFilePath = null;
      _activeId = null;
      _recordingProjectId = null;
      // Cleared here too: a discarded fragment must not leave its target
      // behind for the next capture to attach itself to.
      _appendTargetId = null;
      _activeSegmentIndex = null;
      // A discard ends the capture as surely as a save does, and the hold has
      // to come off on both — this is the path where forgetting it would leave
      // a "recording" notification over nothing at all.
      _endCaptureSession();
      notifyListeners();
    }
  }

  /// Remove a capture for good: its source file, its poster, and its index row.
  ///
  /// The one operation in this app that destroys a persisted capture, so the
  /// order is the reverse of the capture pipeline's and is load-bearing:
  /// **files first, index second.** Dropping the row first and then failing to
  /// delete the file would leave a source with no index entry — which is
  /// precisely what [recoverOrphans] exists to re-adopt, so the item would walk
  /// back into the queue on the next launch and the delete would look broken.
  /// Failing the other way round leaves a row pointing at a file that is gone:
  /// visible, honest, and deletable again.
  ///
  /// Refused outright while the index is unreadable, for the same reason every
  /// other write is: `saveAll` rewrites the whole file, and a delete is the one
  /// write that is *supposed* to lose rows, so the shrink guard would not catch
  /// it either.
  Future<void> deleteRecording(String id) =>
      _removeRecording(id, dispose: _repository.deleteArtifacts);

  /// The delete a pulled sync tombstone asks for (#304). Same guards and the
  /// same files-first, index-second order as [deleteRecording], but the source
  /// files are moved into the recordings directory's `.trash/` instead of
  /// being unlinked, so a stolen session or a bad server cannot destroy the
  /// bytes in one sync cycle. [hold] marks them as waiting for the user's
  /// [confirmHeldSyncDeletes]; the engine sets it when the batch is large.
  Future<void> applySyncedRecordingDelete(
    String id, {
    required bool hold,
  }) async {
    // The banner count moves by what was just trashed — no directory scan per
    // tombstone, a bulk delete is hundreds of them. The housekeeping after the
    // sync run recounts from disk. `_removeRecording` notifies once at the end.
    await _removeRecording(
      id,
      dispose: (Recording item) async {
        final int moved = await _repository.trashArtifacts(item, held: hold);
        if (hold) _heldSyncTrashFiles += moved;
      },
    );
  }

  /// Files waiting in `.trash/` as `held-*`: deletes another device made that
  /// this device has not been told to finish. Refreshed after load and after
  /// every sync run.
  int get heldSyncTrashFiles => _heldSyncTrashFiles;
  int _heldSyncTrashFiles = 0;

  /// Accept the held deletes: their 30-day retention clock starts now.
  Future<void> confirmHeldSyncDeletes() async {
    try {
      await _repository.releaseHeldTrash();
    } catch (exception) {
      _logSink.log(
        'Could not confirm held deletes: $exception',
        level: LogLevel.warn,
      );
    }
    await _refreshHeldTrash();
  }

  Future<void> _refreshHeldTrash() async {
    try {
      final int count = await _repository.heldTrashCount();
      if (count == _heldSyncTrashFiles) return;
      _heldSyncTrashFiles = count;
      if (!_disposed) notifyListeners();
    } catch (_) {}
  }

  /// Best-effort, on the best-effort sink contract: a trash that will not
  /// prune costs disk space, never a capture.
  Future<void> _housekeepTrash() async {
    try {
      final int removed = await _repository.pruneTrash();
      if (removed > 0) {
        _logSink.log(
          'Removed $removed expired file(s) from the sync trash.',
          level: LogLevel.info,
        );
      }
    } catch (exception) {
      _logSink.log('Trash cleanup failed: $exception', level: LogLevel.warn);
    }
    await _refreshHeldTrash();
  }

  Future<void> _removeRecording(
    String id, {
    required Future<void> Function(Recording item) dispose,
  }) async {
    _dropLiveResult(id);
    _truncatedBatch.remove(id);
    _truncatedLive.remove(id);
    _gapBatch.remove(id);
    if (_indexUnreadable) {
      _error =
          'Deletion is disabled — the recordings index could not be read, so '
          'the rest of the queue cannot be rewritten safely.';
      _logSink.log(_error!, level: LogLevel.error, recordingId: id);
      if (!_disposed) notifyListeners();
      return;
    }

    final int index = _recordings.indexWhere((Recording item) => item.id == id);
    if (index < 0) return;
    final Recording item = _recordings[index];

    // Anything still pointing at this item has to let go first. Queued work is
    // dropped here; a job already *running* is left alone deliberately — the
    // drain re-reads the list at every step and simply finds nothing, and
    // `_update` no-ops on an id that is gone.
    _processingQueue.remove(id);
    // Visible to the media slot's `stillWanted` for the whole delete, so a
    // download finishing while `deleteArtifacts` runs is not written back.
    _deleting.add(id);
    try {
      await _deleteRecordingArtifactsAndRow(id, item, dispose);
    } finally {
      _deleting.remove(id);
    }
  }

  /// Ids whose [deleteRecording] is in progress.
  final Set<String> _deleting = <String>{};

  Future<void> _deleteRecordingArtifactsAndRow(
    String id,
    Recording item,
    Future<void> Function(Recording item) dispose,
  ) async {
    if (_playingId == id) {
      try {
        await _player.stop();
      } catch (_) {
        // A player that will not stop must not keep a capture undeletable.
      }
      _clearPlayback();
    }

    try {
      await dispose(item);
    } catch (exception) {
      // Index untouched on purpose: the row is the only thing that still knows
      // where the file is, so it stays until the file is actually gone.
      _error = 'Could not delete the source file: $exception';
      _logSink.log(_error!, level: LogLevel.error, recordingId: id);
      if (!_disposed) notifyListeners();
      return;
    }

    _recordings = _recordings
        .where((Recording current) => current.id != id)
        .toList();
    // The change history is append-only by design, so the rows on disk stay —
    // dropping the in-memory entry only stops a later capture that happens to
    // reuse the id from inheriting them, which `uuid.v4()` makes theoretical.
    _history.forget(id);
    await _persistAll(expectShrink: true);
    // Derived, so best-effort: a vector left behind matches no live capture.
    try {
      _embeddingStore.remove(id);
      _vectors?.remove(id);
      _vectorsVersion++;
    } catch (_) {}
    _logSink.log(
      'Capture deleted · ${item.type.name} · source and index row removed.',
      level: LogLevel.warn,
      recordingId: id,
    );
    if (!_disposed) notifyListeners();
  }

  /// Save a typed text note. Follows the exact ordering of [stopRecording]:
  /// write the `.txt` source, verify it exists with length > 0, build the item
  /// with status `saved`, persist the index, and only then process it. The
  /// text processor is a passthrough, so the item lands `completed` — but it
  /// travels the same persist-then-process path as every other capture, and a
  /// failure never deletes the source.
  ///
  /// Returns true once the note is persisted — or, when [id] is given and a row
  /// with that id already exists, without writing anything (an external
  /// producer retrying after a crash). A failure to enqueue after the persist
  /// still returns true: it is logged and surfaced through [error], because a
  /// retry on false would save the note twice. False means nothing was saved:
  /// busy, recording, empty, or a failure before the persist. [id] lets an
  /// inbox file's name become the capture's id, which makes re-ingestion
  /// idempotent.
  Future<bool> addTextNote(
    String body, {
    String? appendTo,
    String? id,
  }) async {
    if (appendTo != null && id != null) {
      throw ArgumentError('appendTo and id cannot be combined.');
    }
    // Before the first load the list is empty, not right: persisting now would
    // overwrite recordings.json with just this note.
    if (!_initialized) {
      // Callers that ignore the result still show `error`, so say why nothing
      // was saved. An unreadable-index message already explains more; keep it.
      if (!_indexUnreadable) {
        _error = 'Captures are still loading — try again.';
        notifyListeners();
      }
      return false;
    }
    if (id != null && _recordings.any((Recording r) => r.id == id)) return true;
    if (_isRecording || _isBusy) return false;
    final String trimmed = body.trim();
    if (trimmed.isEmpty) return false;

    _isBusy = true;
    _error = null;
    notifyListeners();

    try {
      if (appendTo != null) {
        final int? next = _nextSegmentIndexFor(appendTo);
        if (next == null) {
          throw StateError('The capture this note belongs to is gone.');
        }
        final File fragment = await _repository.createSegmentFile(
          appendTo,
          next,
          'txt',
        );
        await fragment.writeAsString(trimmed, flush: true);
        final int fragmentBytes = await fragment.exists()
            ? await fragment.length()
            : 0;
        if (fragmentBytes == 0) {
          throw FileSystemException(
            'Note fragment was not persisted correctly.',
            fragment.path,
          );
        }
        await _attachSegment(
          appendTo,
          CaptureSegment(
            index: next,
            filePath: fragment.path,
            type: CaptureType.text,
            sourceMimeType: 'text/plain',
            createdAt: DateTime.now(),
            sizeBytes: fragmentBytes,
          ),
        );
        return true;
      }

      final String noteId = id ?? const Uuid().v4();
      final File file = await _repository.createSourceFile(noteId, 'txt');
      await file.writeAsString(trimmed, flush: true);
      final int sizeBytes = await file.exists() ? await file.length() : 0;
      if (sizeBytes == 0) {
        throw FileSystemException(
          'Note file was not persisted correctly.',
          file.path,
        );
      }

      final Recording saved = Recording(
        id: noteId,
        filePath: file.path,
        createdAt: DateTime.now(),
        durationMs: 0,
        sizeBytes: sizeBytes,
        status: RecordingStatus.saved,
        type: CaptureType.text,
        sourceMimeType: 'text/plain',
        projectId: activeProjectId,
        projectAuto: activeProjectId != null,
      );

      // Critical invariant: index the note only after the .txt exists on disk.
      _recordings = <Recording>[saved, ..._recordings];
      await _persistAll();
      unawaited(_computeContentHash(saved.id));
      unawaited(_gamificationController?.onCaptureCreated(_recordings.length));
      _logSink.log('Note saved · $sizeBytes B', recordingId: saved.id);

      // Enqueue for background processing and return; the drain loop runs the
      // job off the capture lock so it never blocks the next capture.
      await _enqueueAfterPersist(saved.id);
      return true;
    } catch (exception) {
      _error = exception.toString();
      _logSink.log('Failed to save note: $exception', level: LogLevel.error);
      return false;
    } finally {
      _isBusy = false;
      notifyListeners();
    }
  }

  /// Ingest a finished `.m4a` written by the Android Auto car app into the
  /// inbox. Same ordering as [addTextNote] and [addUpload]: copy the source into
  /// the app directory and verify it, index with status `saved`, and only then
  /// process. The source is copied, never moved or deleted; the caller removes
  /// it once this returns true.
  ///
  /// [id] is the inbox file's uuid, so re-ingestion is idempotent: an existing
  /// row answers true without writing, before the busy check. False means
  /// nothing was saved: still loading, busy, recording, an empty or missing
  /// source, or a failure.
  Future<bool> addAudioFile(String id, File source) async {
    if (!_initialized) {
      if (!_indexUnreadable) {
        _error = 'Captures are still loading — try again.';
        notifyListeners();
      }
      return false;
    }
    if (_recordings.any((Recording r) => r.id == id)) return true;
    if (_isRecording || _isBusy) return false;

    _isBusy = true;
    _error = null;
    notifyListeners();

    try {
      final Recording imported = await _importer.importFile(
        id: id,
        type: CaptureType.audioRecording,
        source: source,
        mimeType: 'audio/mp4',
        createdAt: await _captureTimeOf(source),
      );
      final Recording saved = imported.copyWith(
        projectId: activeProjectId,
        projectAuto: activeProjectId != null,
      );

      // Critical invariant: index only after the source is copied and verified.
      _recordings = <Recording>[saved, ..._recordings];
      await _persistAll();
      unawaited(_computeContentHash(saved.id));
      unawaited(_gamificationController?.onCaptureCreated(_recordings.length));
      _logSink.log(
        'Car audio saved · ${await File(saved.filePath).length()} B',
        recordingId: saved.id,
      );

      await _enqueueAfterPersist(saved.id);
      return true;
    } catch (exception) {
      _error = exception.toString();
      _logSink.log(
        'Failed to import car audio: $exception',
        level: LogLevel.error,
      );
      return false;
    } finally {
      _isBusy = false;
      notifyListeners();
    }
  }

  Future<String> _admitNewImportedFile({
    required File source,
    required CaptureType type,
    String? mimeType,
    required bool hashImmediately,
  }) async {
    final String id = const Uuid().v4();
    final Recording imported = await _importer.importFile(
      id: id,
      type: type,
      source: source,
      mimeType: mimeType,
      createdAt: await _captureTimeOf(source),
    );
    final Recording saved = imported.copyWith(
      projectId: activeProjectId,
      projectAuto: activeProjectId != null,
    );

    // Critical invariant: index only after the source is copied and verified.
    _recordings = <Recording>[saved, ..._recordings];
    await _persistAll();
    if (hashImmediately) {
      unawaited(_computeContentHash(saved.id));
    }
    unawaited(_gamificationController?.onCaptureCreated(_recordings.length));
    _logSink.log(
      'File imported · ${type.name} · ${await File(saved.filePath).length()} B',
      recordingId: saved.id,
    );

    // Enqueue for background processing and return; the drain loop runs the
    // job off the capture lock so it never blocks the next capture.
    await _enqueueAfterPersist(saved.id);
    return id;
  }

  /// One capture from several picked files: the first is the source, every
  /// other one a fragment. All files are copied and verified before the row is
  /// indexed, so the processor sees every fragment in its first pass — an
  /// append after the job started would wait for a retry — and a copy that
  /// fails part-way indexes nothing.
  Future<void> _admitNewImportedFilesAsOne({
    required List<PickedMedia> files,
    required CaptureType type,
  }) async {
    final String id = const Uuid().v4();
    final PickedMedia first = files.first;
    DateTime? earliest;
    for (final PickedMedia media in files) {
      final DateTime time = await _captureTimeOf(media.file);
      if (earliest == null || time.isBefore(earliest)) earliest = time;
    }
    final Recording imported = await _importer.importFile(
      id: id,
      type: type,
      source: first.file,
      mimeType: first.mimeType,
      createdAt: earliest!,
    );
    final List<CaptureSegment> segments = <CaptureSegment>[
      ...imported.segments,
    ];
    for (final PickedMedia media in files.skip(1)) {
      segments.add(
        await _importer.importSegment(
          parentId: id,
          index: segments.length,
          type: type,
          source: media.file,
          mimeType: media.mimeType,
          createdAt: DateTime.now(),
        ),
      );
    }
    final Recording saved = imported.copyWith(
      segments: segments,
      projectId: activeProjectId,
      projectAuto: activeProjectId != null,
    );

    // Critical invariant: index only after every source is copied and verified.
    _recordings = <Recording>[saved, ..._recordings];
    await _persistAll();
    for (final CaptureSegment segment in segments) {
      unawaited(_computeContentHash(saved.id, segmentIndex: segment.index));
    }
    unawaited(_gamificationController?.onCaptureCreated(_recordings.length));
    _logSink.log(
      'Files imported as one capture · ${type.name} · '
      '${segments.length} fragments · ${saved.totalSizeBytes} B',
      recordingId: saved.id,
    );

    await _enqueueAfterPersist(saved.id);
  }

  /// Copy one picked file in as the next fragment of [parentId].
  Future<void> _appendImportedFile(
    String parentId,
    CaptureType type,
    PickedMedia media,
  ) async {
    final int? next = _nextSegmentIndexFor(parentId);
    if (next == null) {
      throw StateError('The capture this file belongs to is gone.');
    }
    await _attachSegment(
      parentId,
      await _importer.importSegment(
        parentId: parentId,
        index: next,
        type: type,
        source: media.file,
        mimeType: media.mimeType,
        createdAt: DateTime.now(),
      ),
    );
  }

  /// Import existing files (audio, image or video) as new items. Mirrors the
  /// ordering of [stopRecording]: pick, copy the source into the app directory
  /// and verify it (via [MediaImporter]), index with status `saved`, and only
  /// then process. A cancelled pick is a no-op; a copy or processing failure
  /// never deletes the source.
  ///
  /// With [appendTo] every picked file becomes a fragment of that capture.
  /// Otherwise more than one file is grouped as [chooseGrouping] answers;
  /// without a chooser, or for a single file, each file is its own capture.
  Future<void> addUpload(
    CaptureType type, {
    String? appendTo,
    UploadGroupingChooser? chooseGrouping,
  }) async {
    // Before the first load the list is empty, not right: persisting now would
    // overwrite recordings.json with just this capture (see addTextNote).
    if (!_initialized) {
      if (!_indexUnreadable) {
        _error = 'Captures are still loading — try again.';
        notifyListeners();
      }
      return;
    }
    if (_isRecording || _isBusy) return;
    _isBusy = true;
    _error = null;
    notifyListeners();

    try {
      final List<PickedMedia> picked = await _mediaPicker.pick(type);
      if (picked.isEmpty) return; // user cancelled

      if (appendTo != null) {
        for (final PickedMedia media in picked) {
          await _appendImportedFile(appendTo, type, media);
        }
        return;
      }

      UploadGrouping grouping = UploadGrouping.separate;
      if (picked.length > 1 && chooseGrouping != null) {
        final UploadGrouping? chosen = await chooseGrouping(picked.length);
        if (chosen == null) return; // question dismissed: nothing imported
        grouping = chosen;
      }

      switch (grouping) {
        case UploadGrouping.separate:
          for (final PickedMedia media in picked) {
            await _admitNewImportedFile(
              source: media.file,
              type: type,
              mimeType: media.mimeType,
              hashImmediately: true,
            );
          }
        case UploadGrouping.single:
          await _admitNewImportedFilesAsOne(files: picked, type: type);
      }
    } catch (exception) {
      _error = exception.toString();
      _logSink.log('Failed to import file: $exception', level: LogLevel.error);
    } finally {
      _isBusy = false;
      notifyListeners();
    }
  }

  /// Whether [captureScreenshot] has a platform tool behind it.
  bool get canCaptureScreenshot => _screenshotTaker.isAvailable;

  /// Take a region or window screenshot as a new image capture, optionally
  /// followed by a spoken comment recorded into the same capture.
  ///
  /// The five capture steps, with the platform tool as step 1: it writes the
  /// PNG straight to `<id>.png` in the recordings directory, the file is
  /// verified present and non-empty, the row is built `saved`, persisted, and
  /// only then queued for OCR. An OCR failure therefore leaves the image where
  /// it is, `failed` and retryable.
  ///
  /// A cancelled selection — no file, or an empty one — is not an error: the
  /// queue is left untouched, nothing is logged as a failure, and an empty file
  /// is removed so it is not adopted as an orphan on the next launch.
  ///
  /// With [withVoiceComment] the microphone opens only after the image row is
  /// persisted, through the ordinary append path, so the comment lands as the
  /// capture's second segment and is transcribed beside the OCR text.
  ///
  /// Returns the new capture's id, or null when nothing was captured.
  Future<String?> captureScreenshot({bool withVoiceComment = false}) async {
    // Before the first load the list is empty, not right: persisting now would
    // overwrite recordings.json with just this capture (see addTextNote).
    if (!_initialized) {
      if (!_indexUnreadable) {
        _error = 'Captures are still loading — try again.';
        notifyListeners();
      }
      return null;
    }
    if (_isRecording || _isBusy) return null;
    _isBusy = true;
    _error = null;
    notifyListeners();

    String? captured;
    File? destination;
    try {
      final String id = const Uuid().v4();
      const String mimeType = 'image/png';
      destination = await _repository.createSourceFile(
        id,
        RecordingsRepository.extensionFor(
          CaptureType.image,
          sourceMimeType: mimeType,
        ),
      );
      await _screenshotTaker.capture(destination);

      final int sizeBytes = await destination.exists()
          ? await destination.length()
          : 0;
      if (sizeBytes == 0) {
        await _removeEmptyScreenshot(destination);
        _logSink.log('Screenshot cancelled.');
        return null;
      }

      final Recording saved = Recording(
        id: id,
        filePath: destination.path,
        createdAt: DateTime.now(),
        durationMs: 0,
        sizeBytes: sizeBytes,
        status: RecordingStatus.saved,
        type: CaptureType.image,
        sourceMimeType: mimeType,
        projectId: activeProjectId,
        projectAuto: activeProjectId != null,
      );

      // Critical invariant: index only after the source is verified.
      _recordings = <Recording>[saved, ..._recordings];
      await _persistAll();
      _scheduleEditSync();
      captured = id;
      unawaited(_computeContentHash(id));
      unawaited(_gamificationController?.onCaptureCreated(_recordings.length));
      _logSink.log('Screenshot saved · $sizeBytes B', recordingId: id);

      await _enqueueProcessing(id);
    } catch (exception) {
      if (captured == null) {
        if (destination != null) await _removeEmptyScreenshot(destination);
        _error = exception.toString();
        _logSink.log('Screenshot failed: $exception', level: LogLevel.error);
      } else {
        // The capture exists and is on disk; only queuing it failed. Saying
        // "Screenshot failed" here would tell the user the image is gone when
        // it is in the queue, `saved`, waiting for a retry.
        _error =
            'Screenshot saved, but it could not be queued for '
            'processing: $exception';
        _logSink.log(
          'Screenshot saved but not queued for processing: $exception',
          level: LogLevel.error,
          recordingId: captured,
        );
      }
    } finally {
      _isBusy = false;
      notifyListeners();
    }

    if (captured != null && withVoiceComment) {
      await startRecording(appendTo: captured);
    }
    return captured;
  }

  /// Whether [capturePhoto] and [captureVideo] have a camera behind them.
  bool get canCaptureCamera => _cameraCapture.isAvailable;

  /// Take a photo as a new image capture, queued for OCR.
  ///
  /// Returns the new capture's id, or null when nothing was captured.
  Future<String?> capturePhoto() => _captureFromCamera(
    type: CaptureType.image,
    mimeType: 'image/jpeg',
    label: 'Photo',
    take: _cameraCapture.takePhoto,
  );

  /// Record a video with sound as a new video capture, queued for the video
  /// processor, which transcribes its audio track. [fromVoice] marks a voice
  /// note recorded with the camera on; the capture is the same either way.
  ///
  /// Returns the new capture's id, or null when nothing was captured.
  Future<String?> captureVideo({bool fromVoice = false}) => _captureFromCamera(
    type: CaptureType.video,
    mimeType: 'video/mp4',
    label: fromVoice ? 'Voice note with camera' : 'Video',
    take: _cameraCapture.startVideo,
  );

  /// The five capture steps, as [captureScreenshot] runs them, with the camera
  /// as step 1: it writes straight to `<id>.<ext>` in the recordings directory,
  /// the file is verified present and non-empty, the row is built `saved`,
  /// persisted, and only then queued. A cancelled take — no file, or an empty
  /// one — changes nothing and the empty file is removed.
  Future<String?> _captureFromCamera({
    required CaptureType type,
    required String mimeType,
    required String label,
    required Future<String?> Function(File destination) take,
  }) async {
    if (!_initialized) {
      if (!_indexUnreadable) {
        _error = 'Captures are still loading — try again.';
        notifyListeners();
      }
      return null;
    }
    if (_isRecording || _isStartingRecording) {
      _error = 'Stop the current recording first.';
      notifyListeners();
      return null;
    }
    if (_isBusy) return null;
    _isBusy = true;
    _cameraCaptureActive = true;
    _error = null;
    notifyListeners();

    String? captured;
    File? destination;
    // True once the camera handed back a finished take. Before that, whatever
    // sits at [destination] is a half-written file; after it, the file is the
    // user's capture and stays for `recoverOrphans` even if indexing fails.
    bool taken = false;
    try {
      final String id = const Uuid().v4();
      destination = await _repository.createSourceFile(
        id,
        RecordingsRepository.extensionFor(type, sourceMimeType: mimeType),
      );
      await take(destination);
      taken = true;

      final int sizeBytes = await destination.exists()
          ? await destination.length()
          : 0;
      if (sizeBytes == 0) {
        await _removeEmptyScreenshot(destination);
        _logSink.log('$label cancelled.');
        return null;
      }

      final Recording saved = Recording(
        id: id,
        filePath: destination.path,
        createdAt: DateTime.now(),
        durationMs: 0,
        sizeBytes: sizeBytes,
        status: RecordingStatus.saved,
        type: type,
        sourceMimeType: mimeType,
        projectId: activeProjectId,
        projectAuto: activeProjectId != null,
      );

      // Critical invariant: index only after the source is verified.
      _recordings = <Recording>[saved, ..._recordings];
      await _persistAll();
      _scheduleEditSync();
      captured = id;
      unawaited(_computeContentHash(id));
      unawaited(_gamificationController?.onCaptureCreated(_recordings.length));
      _logSink.log('$label saved · $sizeBytes B', recordingId: id);

      await _enqueueProcessing(id);
    } on CameraPermissionDeniedException catch (exception) {
      _error = exception.message;
      _logSink.log('Camera access refused.', level: LogLevel.error);
      if (destination != null) await _deletePartialTake(destination);
    } catch (exception) {
      if (captured == null) {
        if (destination != null) {
          if (taken) {
            await _removeEmptyScreenshot(destination);
          } else {
            await _deletePartialTake(destination);
          }
        }
        _error = exception.toString();
        _logSink.log('$label failed: $exception', level: LogLevel.error);
      } else {
        // On disk and in the queue, `saved`; only queuing it failed.
        _error =
            '$label saved, but it could not be queued for '
            'processing: $exception';
        _logSink.log(
          '$label saved but not queued for processing: $exception',
          level: LogLevel.error,
          recordingId: captured,
        );
      }
    } finally {
      _isBusy = false;
      _cameraCaptureActive = false;
      // Set by the guard in `startRecording` while this capture was open.
      if (_error == _cameraOpenError) _error = null;
      // The take may settle after dispose: the page kills ffmpeg on quit.
      if (!_disposed) notifyListeners();
    }
    return captured;
  }

  /// Deletes a take the camera never finished, whatever its size: a truncated
  /// video is non-empty, and `recoverOrphans` would index it as a capture.
  Future<void> _deletePartialTake(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Best-effort, like [_removeEmptyScreenshot].
    }
  }

  /// Deletes [file] only when it holds nothing. A non-empty file is a
  /// screenshot that landed — if indexing it failed, it stays on disk for
  /// `recoverOrphans()` rather than being destroyed here.
  Future<void> _removeEmptyScreenshot(File file) async {
    try {
      if (await file.exists() && await file.length() == 0) {
        await file.delete();
      }
    } catch (_) {
      // Best-effort: a zero-byte file is skipped by `findOrphans` anyway.
    }
  }

  /// Direct file import (e.g. from clipboard image or system drop).
  Future<void> addImportedFile(
    File file,
    CaptureType type, {
    String? appendTo,
    String? mimeType,
  }) async {
    // Before the first load the list is empty, not right: persisting now would
    // overwrite recordings.json with just this capture (see addTextNote).
    if (!_initialized) {
      if (!_indexUnreadable) {
        _error = 'Captures are still loading — try again.';
        notifyListeners();
      }
      return;
    }
    if (_isRecording || _isBusy) return;
    _isBusy = true;
    _error = null;
    notifyListeners();

    try {
      if (appendTo != null) {
        final int? next = _nextSegmentIndexFor(appendTo);
        if (next == null) {
          throw StateError('The capture this file belongs to is gone.');
        }
        await _attachSegment(
          appendTo,
          await _importer.importSegment(
            parentId: appendTo,
            index: next,
            type: type,
            source: file,
            mimeType: mimeType,
            createdAt: DateTime.now(),
          ),
        );
        return;
      }

      await _admitNewImportedFile(
        source: file,
        type: type,
        mimeType: mimeType,
        hashImmediately: false,
      );
    } catch (exception) {
      _error = exception.toString();
      _logSink.log('Failed to import file: $exception', level: LogLevel.error);
    } finally {
      _isBusy = false;
      notifyListeners();
    }
  }

  /// Combine at least two captures into one new, independently durable item.
  ///
  /// The originals are never changed. Every source artifact is copied and
  /// verified before the new row is persisted, in capture-time order and then
  /// in each capture's own segment order. Rewrite runs only after that persist,
  /// so a model failure can cost the derived instruction but never the merge.
  ///
  /// With [closeOriginals] every source taken *whole* is marked done afterwards,
  /// through [toggleProcessed]. Either way each contributing original gets
  /// `mergedInto`.
  Future<String?> mergeRecordings(
    Iterable<String> ids, {
    bool closeOriginals = false,
  }) async {
    if (!_initialized || _indexUnreadable || _isRecording || _isBusy) {
      return null;
    }
    final Set<String> wanted = ids.toSet();
    if (wanted.length < 2) {
      _error = 'Select at least two captures to merge.';
      notifyListeners();
      return null;
    }
    return mergeSegments(
      wanted.map((String id) => SegmentRef(id)).toList(),
      closeOriginals: closeOriginals,
    );
  }

  /// Merge whole captures and/or single fragments into one new capture.
  ///
  /// Order is the source capture's `createdAt`, then fragment order. A whole
  /// ref beats a fragment ref of the same capture. At least two distinct
  /// fragments must result (two of one capture are fine). Any unknown capture
  /// or fragment fails the whole call before anything is copied. Same durability
  /// order as [mergeRecordings]; the originals' files are only ever read.
  Future<String?> mergeSegments(
    List<SegmentRef> refs, {
    bool closeOriginals = false,
  }) async {
    if (!_initialized || _indexUnreadable || _isRecording || _isBusy) {
      // Said rather than left to whatever an earlier action set: a caller
      // shows `error` when this returns null.
      _error = _indexUnreadable
          ? 'The library index could not be read, so nothing can be merged.'
          : 'Merging waits until the current recording or import finishes.';
      notifyListeners();
      return null;
    }
    final Set<String> wholeIds = <String>{
      for (final SegmentRef ref in refs)
        if (ref.segmentIndex == null) ref.recordingId,
    };
    final Map<String, Set<int>> fragments = <String, Set<int>>{};
    for (final SegmentRef ref in refs) {
      final int? index = ref.segmentIndex;
      if (index == null || wholeIds.contains(ref.recordingId)) continue;
      (fragments[ref.recordingId] ??= <int>{}).add(index);
    }
    final Set<String> wanted = <String>{...wholeIds, ...fragments.keys};
    final List<Recording> selected = _recordings
        .where((Recording item) => wanted.contains(item.id))
        .toList()
      ..sort(
        (Recording a, Recording b) => a.createdAt.compareTo(b.createdAt),
      );
    if (selected.length != wanted.length) {
      _error = 'One or more selected captures no longer exist.';
      notifyListeners();
      return null;
    }
    int total = 0;
    for (final Recording item in selected) {
      final Set<int>? only = fragments[item.id];
      if (only == null) {
        total += item.segments.length;
        continue;
      }
      final Set<int> have = item.segments
          .map((CaptureSegment segment) => segment.index)
          .toSet();
      if (!have.containsAll(only)) {
        _error = 'One or more selected fragments no longer exist.';
        notifyListeners();
        return null;
      }
      total += only.length;
    }
    if (total < 2) {
      _error = 'Select at least two fragments to merge.';
      notifyListeners();
      return null;
    }
    _isBusy = true;
    _error = null;
    notifyListeners();
    final String id = const Uuid().v4();
    final List<CaptureSegment> copied = <CaptureSegment>[];
    final List<String> copiedPaths = <String>[];
    try {
      for (int group = 0; group < selected.length; group++) {
        final Recording item = selected[group];
        for (final CaptureSegment source in _segmentsForMerge(
          item,
          group,
          only: fragments[item.id],
        )) {
          final File sourceFile = File(source.filePath);
          if (!await sourceFile.exists() || await sourceFile.length() == 0) {
            throw FileSystemException(
              'A selected source file is missing or empty.',
              source.filePath,
            );
          }
          final int index = copied.length;
          if (index == 0) {
            final Recording imported = await _importer.importFile(
              id: id,
              type: source.type,
              source: sourceFile,
              mimeType: source.sourceMimeType,
              createdAt: source.createdAt,
            );
            final CaptureSegment copy = imported.segments.single;
            copiedPaths.add(copy.filePath);
            copied.add(
              _copiedSegment(
                copy,
                source,
                index,
                await _contentHasher.hash(File(copy.filePath)),
              ),
            );
          } else {
            final CaptureSegment imported = await _importer.importSegment(
              parentId: id,
              index: index,
              type: source.type,
              source: sourceFile,
              mimeType: source.sourceMimeType,
              createdAt: source.createdAt,
            );
            copiedPaths.add(imported.filePath);
            copied.add(
              _copiedSegment(
                imported,
                source,
                index,
                await _contentHasher.hash(File(imported.filePath)),
              ),
            );
          }
        }
      }

      final CaptureSegment first = copied.first;
      final String transcript = _mergedTranscript(copied);
      final bool needsProcessing = copied.any(
        (CaptureSegment segment) => segment.isPending,
      );
      final Set<String?> projects = selected
          .map((Recording item) => item.projectId)
          .toSet();
      final Recording merged = Recording(
        id: id,
        filePath: first.filePath,
        createdAt: selected.first.createdAt,
        durationMs: first.durationMs,
        sizeBytes: first.sizeBytes,
        contentHash: first.contentHash,
        status: needsProcessing
            ? RecordingStatus.saved
            : RecordingStatus.completed,
        type: first.type,
        sourceMimeType: first.sourceMimeType,
        transcript: transcript.isEmpty ? null : transcript,
        projectId: projects.length == 1 ? projects.single : null,
        projectAuto: false,
        isMerged: true,
        segments: copied,
      );
      _recordings = <Recording>[merged, ..._recordings];
      try {
        await _persistAll();
      } catch (_) {
        // Remove only this failed mutation. Another queue update may have
        // landed while saveAll was awaiting IO, and restoring a whole stale
        // snapshot here would erase it from memory before its own save runs.
        _recordings = _recordings
            .where((Recording item) => item.id != id)
            .toList();
        rethrow;
      }
    } catch (exception) {
      for (final String path in copiedPaths) {
        final File file = File(path);
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
      _error = 'Could not merge captures: $exception';
      _logSink.log(_error!, level: LogLevel.error);
      return null;
    } finally {
      _isBusy = false;
      if (!_disposed) notifyListeners();
    }

    _addedCapture.value = (seq: ++_addedCaptureSeq, id: id);
    _logSink.log(
      'Captures merged · ${selected.length} notes · '
      '${copied.length} fragments',
      recordingId: id,
    );
    unawaited(_gamificationController?.onCaptureCreated(_recordings.length));
    // The merge is already durable. Linking or closing an original is a
    // convenience on top of it: a failure is logged and never undoes the merge.
    for (final Recording source in selected) {
      try {
        await _update(
          source.id,
          (Recording item) => item.copyWith(mergedInto: id),
          source: RevisionSource.user,
        );
        if (closeOriginals &&
            wholeIds.contains(source.id) &&
            !(_recordings
                .firstWhere((Recording item) => item.id == source.id)
                .isProcessedByUser)) {
          await toggleProcessed(source.id);
        }
      } catch (exception) {
        _logSink.log(
          'Could not link or close a merged original: $exception',
          level: LogLevel.warn,
          recordingId: source.id,
        );
      }
    }
    // After the link loop, not right after the persist: each link is itself a
    // user edit that schedules a push, and the merge row rides the same one.
    _scheduleEditSync();
    final Recording? saved = _recordings.where((item) => item.id == id).firstOrNull;
    if (saved == null) return null;
    if (saved.segments.any((CaptureSegment segment) => segment.isPending)) {
      await _enqueueProcessing(id);
    } else {
      unawaited(writeInstruction(id));
    }
    return id;
  }

  static CaptureSegment _copiedSegment(
    CaptureSegment imported,
    CaptureSegment source,
    int index,
    String contentHash,
  ) {
    return CaptureSegment(
      index: index,
      filePath: imported.filePath,
      type: source.type,
      sourceMimeType: source.sourceMimeType,
      createdAt: source.createdAt,
      durationMs: source.durationMs,
      sizeBytes: imported.sizeBytes,
      contentHash: contentHash,
      text: source.text,
      error: source.error,
      mergeSourceGroup: source.mergeSourceGroup,
      mergeSourceTranscript: source.mergeSourceTranscript,
      mergeSourceAmbiguous: source.mergeSourceAmbiguous,
      mergePendingAtCreation: source.mergePendingAtCreation,
    );
  }

  static List<CaptureSegment> _segmentsForMerge(
    Recording item,
    int sourceGroup, {
    Set<int>? only,
  }) {
    final List<CaptureSegment> segments = <CaptureSegment>[
      for (final CaptureSegment segment in item.segments)
        if (only == null || only.contains(segment.index)) segment,
    ];
    final String native = segments
        .map((CaptureSegment segment) => (segment.text ?? '').trim())
        .where((String text) => text.isNotEmpty)
        .join('\n\n');
    // A hand-edited capture transcript describes the whole capture; a chosen
    // subset of its fragments has no such text, only its own.
    final String? sourceTranscript = only == null
        ? item.transcript?.trim()
        : null;
    final bool ambiguous =
        sourceTranscript != null && sourceTranscript != native;
    return <CaptureSegment>[
      for (int index = 0; index < segments.length; index++)
        CaptureSegment(
          index: segments[index].index,
          filePath: segments[index].filePath,
          type: segments[index].type,
          sourceMimeType: segments[index].sourceMimeType,
          createdAt: segments[index].createdAt,
          durationMs: segments[index].durationMs,
          sizeBytes: segments[index].sizeBytes,
          contentHash: segments[index].contentHash,
          text: segments[index].text,
          error: segments[index].error,
          mergeSourceGroup: sourceGroup,
          mergeSourceTranscript: index == 0 && ambiguous
              ? sourceTranscript
              : null,
          mergeSourceAmbiguous: index == 0 && ambiguous,
          mergePendingAtCreation: segments[index].isPending,
        ),
    ];
  }

  static String _mergedTranscript(List<CaptureSegment> segments) {
    final Map<int, List<CaptureSegment>> groups = <int, List<CaptureSegment>>{};
    for (final CaptureSegment segment in segments) {
      (groups[segment.mergeSourceGroup ?? 0] ??= <CaptureSegment>[]).add(
        segment,
      );
    }
    final List<String> sourceNotes = <String>[];
    for (final List<CaptureSegment> group in groups.values) {
      final CaptureSegment metadata = group.firstWhere(
        (CaptureSegment segment) => segment.mergeSourceAmbiguous,
        orElse: () => group.first,
      );
      if (metadata.mergeSourceAmbiguous) {
        final List<String> parts = <String>[];
        final String edited = metadata.mergeSourceTranscript ?? '';
        if (edited.isNotEmpty) parts.add(edited);
        for (final CaptureSegment segment in group) {
          final String recovered = (segment.text ?? '').trim();
          if (segment.mergePendingAtCreation && recovered.isNotEmpty) {
            parts.add('[Recovered fragment]\n$recovered');
          }
        }
        final String note = parts.join('\n\n');
        if (note.isNotEmpty) sourceNotes.add(note);
        continue;
      }
      final String note = group
          .map((CaptureSegment segment) => (segment.text ?? '').trim())
          .where((String text) => text.isNotEmpty)
          .join('\n\n');
      if (note.isNotEmpty) sourceNotes.add(note);
    }
    return sourceNotes.join('\n\n');
  }

  Duration get playbackPosition => _playbackPosition;
  Duration get playbackDuration => _playbackDuration;
  double get playbackSpeed => _playbackSpeed;

  Future<void> seekPlayback(Duration position) async {
    final Duration bounded = position < Duration.zero
        ? Duration.zero
        : (_playbackDuration > Duration.zero && position > _playbackDuration
              ? _playbackDuration
              : position);
    _playbackPosition = bounded;
    if (_playbackSegments.length <= 1) {
      notifyListeners();
      try {
        await _player.seek(bounded);
      } catch (_) {}
      return;
    }
    Duration offset = Duration.zero;
    for (int index = 0; index < _playbackSegments.length; index++) {
      final CaptureSegment segment = _playbackSegments[index];
      final Duration end = offset + Duration(milliseconds: segment.durationMs);
      if (bounded < end || index == _playbackSegments.length - 1) {
        final Duration local = bounded - offset;
        if (index != _playbackSegmentIndex) {
          _playbackSegmentIndex = index;
          _playbackSegmentOffset = offset;
          await _playCurrentSegment(position: local);
        } else {
          try {
            await _player.seek(local);
          } catch (_) {}
        }
        notifyListeners();
        return;
      }
      offset = end;
    }
  }

  Future<void> setPlaybackSpeed(double speed) async {
    _playbackSpeed = speed;
    notifyListeners();
    try {
      await _player.setPlaybackRate(speed);
    } catch (_) {}
  }

  /// Play the recording's audio, or stop it if it is already playing.
  /// Independent of the transcription pipeline and the `_isBusy` lock.
  Future<void> togglePlayback(String id) async {
    _error = null;
    try {
      if (_playingId == id) {
        await _player.stop();
        _clearPlayback();
        notifyListeners();
        return;
      }

      final Recording recording = _recordings.firstWhere(
        (Recording item) => item.id == id,
      );
      final List<CaptureSegment> playable = recording.segments
          .where((CaptureSegment segment) => segment.type.isPlayableAudio)
          .toList();
      if (playable.isEmpty) {
        throw StateError('The capture has no playable audio.');
      }
      for (final CaptureSegment segment in playable) {
        final File file = File(segment.filePath);
        if (!await file.exists()) {
          throw FileSystemException('Source file is missing.', segment.filePath);
        }
      }

      await _player.stop();
      _playingId = id;
      _playbackSegments = playable;
      _playbackSegmentIndex = 0;
      _playbackSegmentOffset = Duration.zero;
      _playbackPosition = Duration.zero;
      _playbackDuration = Duration(
        milliseconds: playable.fold(
          0,
          (int total, CaptureSegment segment) => total + segment.durationMs,
        ),
      );
      notifyListeners();
      await _playCurrentSegment();
    } catch (exception) {
      _clearPlayback();
      _error = exception.toString();
      _logSink.log(
        'Playback failed: $exception',
        level: LogLevel.error,
        recordingId: id,
      );
      notifyListeners();
    }
  }

  Future<void> _advancePlayback() async {
    if (_playingId == null || _playbackSegments.isEmpty) return;
    final CaptureSegment finished = _playbackSegments[_playbackSegmentIndex];
    if (_playbackSegmentIndex + 1 >= _playbackSegments.length) {
      _clearPlayback();
      notifyListeners();
      return;
    }
    _playbackSegmentOffset += Duration(milliseconds: finished.durationMs);
    _playbackSegmentIndex++;
    _playbackPosition = _playbackSegmentOffset;
    notifyListeners();
    try {
      await _playCurrentSegment();
    } catch (exception) {
      final String? id = _playingId;
      _clearPlayback();
      _error = exception.toString();
      _logSink.log(
        'Playback failed: $exception',
        level: LogLevel.error,
        recordingId: id,
      );
      notifyListeners();
    }
  }

  Future<void> _playCurrentSegment({Duration? position}) async {
    final CaptureSegment segment = _playbackSegments[_playbackSegmentIndex];
    await _player.play(DeviceFileSource(segment.filePath), position: position);
    if (_playbackSpeed != 1.0) {
      try {
        await _player.setPlaybackRate(_playbackSpeed);
      } catch (_) {}
    }
  }

  void _clearPlayback() {
    _playingId = null;
    _playbackSegments = const <CaptureSegment>[];
    _playbackSegmentIndex = 0;
    _playbackSegmentOffset = Duration.zero;
    _playbackPosition = Duration.zero;
  }

  /// Overwrite an item's processor-output text (transcript / OCR / note body)
  /// with a user edit. Distinct from [retryTranscription], which re-runs the
  /// processor. A blank edit is ignored so an item is never left textless.
  Future<void> editTranscript(String id, String text) async {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return;
    await _update(
      id,
      (Recording item) => item.copyWith(transcript: trimmed),
      source: RevisionSource.user,
    );
    _logSink.log('Text updated.', recordingId: id);
    await _reembed(id);
  }

  /// Set or clear an item's display title. An empty value clears it, and the
  /// card falls back to naming the item by type and time — see
  /// `displayNameFor`. Clearing is also how you ask enrichment to fill it on
  /// the next processing run.
  Future<void> setTitle(String id, String? title) async {
    final String trimmed = (title ?? '').trim();
    await _update(
      id,
      (Recording item) => item.copyWith(
        title: trimmed.isEmpty ? null : trimmed,
        clearTitle: trimmed.isEmpty,
      ),
      source: RevisionSource.user,
    );
    _logSink.log(
      trimmed.isEmpty ? 'Title cleared.' : 'Title set.',
      recordingId: id,
    );
  }

  /// Set or clear an item's summary. An empty value clears it.
  Future<void> setSummary(String id, String? summary) async {
    final String trimmed = (summary ?? '').trim();
    await _update(
      id,
      (Recording item) => item.copyWith(
        summary: trimmed.isEmpty ? null : trimmed,
        clearSummary: trimmed.isEmpty,
      ),
      source: RevisionSource.user,
    );
    _logSink.log(
      trimmed.isEmpty ? 'Summary cleared.' : 'Summary updated.',
      recordingId: id,
    );
  }

  /// Set the rank by hand, or clear it with null — which asks the next
  /// enrichment run to rank the item again. The model's reason is dropped
  /// either way: it argued for a rank that is no longer the one shown.
  Future<void> setPriority(String id, CapturePriority? priority) async {
    await _update(
      id,
      (Recording item) => item.copyWith(
        priority: priority,
        clearPriority: priority == null,
        clearPriorityReason: true,
        // A hand-set rank was judged against no profile at all.
        clearPriorityBasis: true,
      ),
      source: RevisionSource.user,
    );
    _logSink.log(
      priority == null ? 'Priority cleared.' : 'Priority set to ${priority.label}.',
      recordingId: id,
    );
  }

  /// Record the user's answer to one of a capture's commitments, found by its
  /// [key] (`Commitment.keyFor`). `done` and `dismissed` are user-owned: a
  /// later enrichment run keeps them. [CommitmentState.open] reopens one. An
  /// unknown capture or key is a no-op.
  Future<void> setCommitmentState(
    String id,
    String key,
    CommitmentState state,
  ) async {
    final String wanted = Commitment.keyFor(key);
    final Recording? current = _recordings
        .where((Recording item) => item.id == id)
        .firstOrNull;
    final List<Commitment>? list = current?.commitments;
    if (list == null ||
        !list.any((Commitment c) => c.key == wanted && c.state != state)) {
      return;
    }
    await _update(
      id,
      (Recording item) => item.copyWith(
        commitments: <Commitment>[
          for (final Commitment c in item.commitments ?? const <Commitment>[])
            c.key == wanted ? c.copyWith(state: state) : c,
        ],
      ),
      source: RevisionSource.user,
    );
    _logSink.log('Commitment ${state.name}.', recordingId: id);
  }

  /// Run [exporter] (an `.ics` share or save) for one commitment and log the
  /// outcome. Read-only towards the capture: nothing here writes the row, and
  /// a failing export is a log line, never an exception into the UI.
  Future<void> exportCommitment(
    String id,
    Commitment commitment,
    Future<void> Function(Recording recording, Commitment commitment) exporter,
  ) async {
    final Recording? item = _recordings
        .where((Recording r) => r.id == id)
        .firstOrNull;
    if (item == null) return;
    try {
      await exporter(item, commitment);
      _logSink.log('Commitment exported.', recordingId: id);
    } catch (exception) {
      _logSink.log(
        'Commitment export failed: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
    }
  }

  /// Overwrite the model's verdict. Null clears it back to "unclassified" — a
  /// wrong category is worse than none, because an export will read this field.
  Future<void> setCategory(String id, CaptureCategory? category) async {
    await _update(
      id,
      (Recording item) =>
          item.copyWith(category: category, clearCategory: category == null),
      source: RevisionSource.user,
    );
    _logSink.log(
      category == null
          ? 'Category cleared.'
          : 'Category set \u00b7 ${category.name}',
      recordingId: id,
    );
  }

  Future<void> setProject(String id, String? projectId) async {
    final String? normalized = projectId?.trim();
    await _update(
      id,
      (Recording item) => item.copyWith(
        projectId: normalized,
        clearProjectId: normalized == null || normalized.isEmpty,
        projectAuto: false,
        // A model's reason describes the old project; a dismissal is the
        // user's and stays.
        clearSuggestedRoute: item.suggestedRoute?.auto == true,
      ),
      source: RevisionSource.user,
    );
    _logSink.log(
      normalized == null || normalized.isEmpty
          ? 'Project cleared.'
          : 'Project assigned.',
      recordingId: id,
    );
  }

  /// Replaces the human-owned layer while preserving AI suggestions. Values
  /// are normalized and de-duplicated; a human value wins an AI duplicate.
  Future<void> setTags(String id, Iterable<String> tags) async {
    // Authoritative, not additive: the list that arrives is the list that is
    // stored. This is what lets the user delete a tag the model proposed —
    // under the old provenance model the editor could only rewrite its own
    // layer, so a model tag was undeletable by construction.
    final List<String> normalized = RecordingTags.normalize(tags);
    await _update(
      id,
      (Recording item) => item.copyWith(tags: normalized),
      source: RevisionSource.user,
    );
    _logSink.log(
      normalized.isEmpty ? 'Tags cleared.' : 'Tags updated.',
      recordingId: id,
    );
  }

  Future<void> toggleProcessed(String id) async {
    final Recording recording = _recordings.firstWhere(
      (Recording item) => item.id == id,
    );
    final int? every = recording.repeatEveryDays;
    if (!recording.isProcessedByUser && every != null) {
      // An occurrence counts only once it is due. DONE on one still waiting
      // would log a closure for work that was not due yet and push the date
      // further out, so it does nothing; ending the series is unschedule.
      if (recording.isScheduledAt(DateTime.now())) {
        _logSink.log(
          'Not due yet · the next occurrence is still waiting.',
          recordingId: id,
        );
        return;
      }
      await _completeOccurrence(recording, every);
      return;
    }
    final bool nextValue = !recording.isProcessedByUser;

    await _update(
      id,
      (Recording item) => item.copyWith(
        isProcessedByUser: nextValue,
        processedAt: nextValue ? DateTime.now() : null,
        clearProcessedAt: !nextValue,
      ),
      // How the capture left the desk is where it last went: an assistant
      // send leaves the item open, so "Mark done" afterwards is a handoff and
      // not a bare review. No routes at all still answers review.
      closure: _closureKindFor(recording),
    );
    // The tally is raised inside `_update`, which is the only place that can
    // tell a first closure from a re-tick — see [CaptureHistory].
  }

  /// DONE on a repeating capture (#383): it stays open and goes back to wait,
  /// [every] days from now, and this occurrence is logged as a closure.
  ///
  /// The next date is computed from the clock at the moment of DONE, never
  /// accumulated: an occurrence finished late does not leave the next one
  /// already overdue. Calendar days rather than a fixed `Duration`, so a
  /// daily item keeps its hour across a DST change.
  ///
  /// An agent's `done` passes the [route] that says so and the [closure] it
  /// is logged under; the user's DONE passes neither.
  Future<void> _completeOccurrence(
    Recording recording,
    int every, {
    RouteRecord? route,
    ClosureKind? closure,
    bool requireWritable = false,
  }) async {
    final DateTime now = DateTime.now();
    final DateTime next = DateTime(
      now.year,
      now.month,
      now.day + every,
      now.hour,
      now.minute,
    );
    await _update(
      recording.id,
      (Recording item) => item.copyWith(
        resurfaceAt: next,
        routes: route == null
            ? item.routes
            : <RouteRecord>[...item.routes, route],
      ),
      source: RevisionSource.user,
      requireWritable: requireWritable,
    );
    // After the persist, like every closure: the log may only lag the index.
    await _history.recordOccurrence(
      recording,
      closure ?? _closureKindFor(recording),
      now,
    );
    _logSink.log(
      'Occurrence done · returns ${next.toIso8601String()}.',
      recordingId: recording.id,
    );
  }

  /// Take a capture off the desk until [at] (#383), optionally repeating
  /// every [repeatEveryDays] days after each DONE.
  ///
  /// Scheduling a capture that was already off the desk reopens it to wait:
  /// a schedule is a promise to see it again, which a closed item cannot keep.
  /// Nothing here touches `status`, a source file or the pipeline.
  Future<void> schedule(String id, DateTime at, {int? repeatEveryDays}) async {
    if (repeatEveryDays != null && repeatEveryDays <= 0) {
      throw ArgumentError.value(
        repeatEveryDays,
        'repeatEveryDays',
        'must be positive',
      );
    }
    await _update(
      id,
      (Recording item) => item.copyWith(
        resurfaceAt: at,
        repeatEveryDays: repeatEveryDays,
        clearRepeatEveryDays: repeatEveryDays == null,
        isProcessedByUser: false,
        clearProcessedAt: true,
      ),
      source: RevisionSource.user,
    );
    _logSink.log(
      repeatEveryDays == null
          ? 'Scheduled for ${at.toIso8601String()}.'
          : 'Scheduled for ${at.toIso8601String()}, '
                'repeating every $repeatEveryDays d.',
      recordingId: id,
    );
  }

  /// Drop a capture's schedule and repeat; it is back on the desk at once.
  Future<void> unschedule(String id) async {
    await _update(
      id,
      (Recording item) =>
          item.copyWith(clearResurfaceAt: true, clearRepeatEveryDays: true),
      source: RevisionSource.user,
    );
    _logSink.log('Schedule cleared.', recordingId: id);
  }

  /// Whether [route] has anywhere to send this capture. Synchronous because the
  /// card gates its button on it during `build`.
  bool canRoute(Recording recording) =>
      _captureRouter.canRoute(recording.projectId);

  /// Send a capture to its destination, record where it went, and close it.
  ///
  /// **The order matters and mirrors the capture pipeline's.** The delivery
  /// happens first and everything else is conditional on it: a capture that was
  /// ticked off as routed but never actually written is strictly worse than one
  /// that was never routed, because the first is invisible and the second is
  /// still in the inbox. So a throw leaves the item exactly as it was — open,
  /// unrouted, retryable — and only the error surfaces.
  ///
  /// Closing the item is the point. `isProcessedByUser` was a chore the user
  /// performed *in addition* to doing something with the capture; here it is
  /// the consequence of having done it, which is what lets the queue drain
  /// as a side effect of the work instead of as a separate pass over it.
  Future<void> route(String id) async {
    await _deliverAndClose(id);
  }

  /// The core of [route], reusable by [applyAgentDecision]. Returns the
  /// delivery error text, or null once the capture is routed and closed.
  ///
  /// The user path ([by] null) sets `_error`, logs and notifies, exactly as
  /// [route] always did. The agent path touches none of the controller's
  /// user-facing state: nobody pressed anything, so there is nobody to show
  /// an error to. Its failure goes back to the caller as the return value.
  Future<String?> _deliverAndClose(String id, {AgentDecision? by}) async {
    final Recording recording = _recordings.firstWhere(
      (Recording item) => item.id == id,
    );

    // One in-progress guard shared with handoff and send: a second delivery
    // of the same capture while one is awaiting its router or its save would
    // deliver twice. The agent path checked this before getting here, so only
    // a user tap reaches the silent no-op - the holder closes the row.
    if (!_handoffsInProgress.add(id)) {
      _logSink.log(
        'Route ignored: a delivery of this capture is already in progress.',
        recordingId: id,
      );
      return null;
    }
    try {
      return await _deliverGuarded(id, recording, by);
    } finally {
      _handoffsInProgress.remove(id);
    }
  }

  Future<String?> _deliverGuarded(
    String id,
    Recording recording,
    AgentDecision? by,
  ) async {
    final RouteRecord record;
    try {
      // Through the same flattener the handoff sheet uses. Inlining a second
      // copy is what `_routedCapture`'s own comment warns about: two builders
      // that must agree, and no reason they would notice when they stop.
      record = await _captureRouter.route(_routedCapture(recording));
    } catch (exception) {
      _logSink.log(
        'Routing failed: $exception',
        level: LogLevel.error,
        recordingId: id,
      );
      if (by == null) {
        _error = exception.toString();
        notifyListeners();
      }
      return exception.toString();
    }

    // The delivery awaited; a re-initialize may have found the index torn
    // meanwhile. Throw so the drainer keeps the file; the retry re-delivers.
    if (by != null) _requireWritable();

    if (by != null && !_recordings.any((Recording item) => item.id == id)) {
      // `_update` would silently do nothing for a missing row. The delivery
      // really happened, so say so rather than report a clean apply.
      _logSink.log(
        'Agent decision ${by.decisionId}: capture deleted during delivery '
        '(already delivered to ${record.target}).',
        level: LogLevel.warn,
        recordingId: id,
      );
      return 'deleted during delivery';
    }

    if (by == null) _error = null;
    await _update(
      id,
      (Recording item) => item.copyWith(
        routes: <RouteRecord>[
          ...item.routes,
          by == null ? _stamped(item, record) : _agentStamped(item, record, by),
        ],
        isProcessedByUser: true,
        processedAt: record.at,
      ),
      closure: ClosureKind.route,
      requireWritable: by != null,
    );
    _logSink.log('Routed to ${record.target}.', recordingId: id);
    return null;
  }

  /// Applies a decision an external agent filed over MCP. The only writer of
  /// agent decisions: everything goes through [_update], never a second path.
  ///
  /// Returns `applied` only after a persist that actually landed. When that
  /// cannot be promised - not initialized, index unreadable (`_persistAll`
  /// would return silently), or the repository throws - it throws, so the
  /// drainer keeps the file and retries. A delivery that fails or is not
  /// possible is a `rejected` outcome instead: retrying would not change it.
  ///
  /// If delivery succeeds and the persist then fails, the retry delivers
  /// again. That window is accepted and documented.
  Future<DecisionOutcome> applyAgentDecision(AgentDecision d) async {
    if (!_initialized) {
      throw StateError('Recordings are not loaded yet.');
    }
    _requireWritable();
    // Before the closed and stale checks: a user route in flight has closed
    // the row in memory without saving it, and an agent must not read that.
    // Transient, so throw (the drainer keeps the file) rather than reject.
    if (d.action != AgentDecisionAction.skip &&
        _handoffsInProgress.contains(d.captureId)) {
      throw StateError('A delivery of this capture is in progress.');
    }
    final int index = _recordings.indexWhere(
      (Recording item) => item.id == d.captureId,
    );
    if (index < 0) return const DecisionOutcome.rejected('capture not found');
    final Recording recording = _recordings[index];

    // Replay is idempotent by decision id, even if the user reopened it.
    final bool seen = recording.routes.any(
      (RouteRecord r) => r.decision?.decisionId == d.decisionId,
    );
    if (seen || recording.isProcessedByUser) {
      return const DecisionOutcome.alreadyClosed();
    }
    if (d.version != recordingVersion(recording)) {
      return const DecisionOutcome.rejected('stale version');
    }
    if (recording.isScheduledAt(DateTime.now())) {
      return const DecisionOutcome.rejected('scheduled for later');
    }

    switch (d.action) {
      case AgentDecisionAction.skip:
        _logSink.log(
          'Agent skipped (${d.agent}): ${d.reason}',
          recordingId: recording.id,
        );
        return const DecisionOutcome.applied();
      case AgentDecisionAction.done:
        final RouteRecord route = RouteRecord(
          at: DateTime.now(),
          kind: RouteKind.external,
          target: d.agent,
          decision: _agentDecision('agent', d),
        );
        final int? every = recording.repeatEveryDays;
        if (every != null) {
          await _completeOccurrence(
            recording,
            every,
            route: route,
            closure: ClosureKind.agent,
            requireWritable: true,
          );
        } else {
          await _update(
            recording.id,
            (Recording item) => item.copyWith(
              routes: <RouteRecord>[...item.routes, route],
              isProcessedByUser: true,
              processedAt: route.at,
            ),
            closure: ClosureKind.agent,
            requireWritable: true,
          );
        }
        _logSink.log(
          'Closed by ${d.agent}: ${d.reason}',
          recordingId: recording.id,
        );
        return const DecisionOutcome.applied();
      case AgentDecisionAction.routeFile:
      case AgentDecisionAction.routeCommand:
        // `routeCommand` means the project's agent control plane, which is
        // Hermes for a Hermes-bound project.
        final RouteKind? resolved = _captureRouter.resolvedKind(
          _routedCapture(recording),
        );
        final bool ok = d.action == AgentDecisionAction.routeFile
            ? resolved == RouteKind.file
            : resolved == RouteKind.command || resolved == RouteKind.hermes;
        if (!ok) {
          return const DecisionOutcome.rejected('kind unavailable');
        }
        final String? error = await _deliverAndClose(recording.id, by: d);
        return error == null
            ? const DecisionOutcome.applied()
            : DecisionOutcome.rejected(error);
    }
  }

  void _requireWritable() {
    if (_indexUnreadable) {
      throw StateError('The recordings index is unreadable; not writing.');
    }
  }

  RouteDecision _agentDecision(String ruleId, AgentDecision d) => RouteDecision(
    ruleId: ruleId,
    reason: d.reason,
    decidedBy: 'agent:${d.agent}',
    did: d.did,
    decisionId: d.decisionId,
  );

  /// [record] carrying an agent's decision. The Switchboard rule is borrowed
  /// only when the agent did exactly what it proposed (the [_stamped] test);
  /// every other case is the agent's own call and says so.
  RouteRecord _agentStamped(
    Recording item,
    RouteRecord record,
    AgentDecision d,
  ) {
    final SuggestedRoute? suggestion = item.suggestedRoute;
    final bool followed =
        suggestion != null &&
        suggestion.auto &&
        suggestion.ruleId != null &&
        suggestion.kind == _suggestedKindFor(record.kind);
    return record.withDecision(
      _agentDecision(followed ? suggestion.ruleId! : 'agent', d),
    );
  }

  /// The suggestion kind that proposes delivering as [kind], or null for a
  /// kind no suggestion names. Hermes is a Command-shaped destination — the
  /// project's agent control plane — so it reuses [SuggestedRouteKind.command]
  /// rather than adding a value an older build could not read.
  static SuggestedRouteKind? _suggestedKindFor(RouteKind? kind) => switch (kind) {
    RouteKind.file => SuggestedRouteKind.file,
    RouteKind.command || RouteKind.hermes => SuggestedRouteKind.command,
    RouteKind.agent => SuggestedRouteKind.agent,
    _ => null,
  };

  /// The destinations a suggestion for [recording] may name: what [route] would
  /// really do for it right now (one kind, never both file and Command), plus
  /// the agent handoff when the project has one. Read at the item's current
  /// project and category, so a caller that changes either asks again.
  List<SuggestedRouteKind> availableRouteKinds(Recording recording) {
    final RouteKind? resolved = _captureRouter.resolvedKind(
      _routedCapture(recording),
    );
    return <SuggestedRouteKind>[
      if (_suggestedKindFor(resolved) case final SuggestedRouteKind kind) kind,
      if (canHandoff(recording)) SuggestedRouteKind.agent,
    ];
  }

  /// The suggestion's action, or null when the card must draw nothing: no
  /// suggestion, `none`, one the user dismissed, an item that already has a
  /// route or is done, or a destination that is no longer available (Command
  /// unbound, repo path cleared). Synchronous because the card calls it during
  /// `build`.
  SuggestedRouteAction? suggestedRouteAction(Recording recording) {
    final SuggestedRoute? suggestion = recording.suggestedRoute;
    if (suggestion == null ||
        !suggestion.auto ||
        suggestion.kind == SuggestedRouteKind.none ||
        recording.routes.isNotEmpty ||
        recording.isProcessedByUser ||
        !availableRouteKinds(recording).contains(suggestion.kind)) {
      return null;
    }
    final List<HandoffAgent> agents = handoffAgents(recording);
    // The suggested agent only while this capture can still go there; the
    // row may have synced from a device that offered another.
    final HandoffAgent? agent = suggestion.kind == SuggestedRouteKind.agent
        ? agents
                  .where((HandoffAgent a) => a.id == suggestion.agent)
                  .firstOrNull ??
              agents.where((HandoffAgent a) => a.isDefault).firstOrNull ??
              agents.first
        : null;
    return SuggestedRouteAction(
      kind: suggestion.kind,
      reason: suggestion.reason,
      agentLabel: agent?.label,
      agentId: agent?.id,
      ruleId: suggestion.ruleId,
      delivers: suggestion.kind == SuggestedRouteKind.command
          ? _captureRouter.resolvedKind(_routedCapture(recording))
          : null,
    );
  }

  /// The user turned the suggestion down. It stays on the row, owned by the
  /// user, so a later enrichment run cannot bring it back.
  Future<void> dismissSuggestedRoute(String id) => _update(
    id,
    (Recording item) => item.suggestedRoute == null
        ? item
        : item.copyWith(suggestedRoute: item.suggestedRoute!.dismissed()),
    source: RevisionSource.user,
  );

  /// Agents this capture can be handed to. Empty means the control is hidden,
  /// the same rule [canRoute] follows.
  List<HandoffAgent> handoffAgents(Recording recording) =>
      handoffAgentsFor(recording, recording.projectId);

  /// [handoffAgents] as if [recording] already belonged to [projectId]: the
  /// sheet's PROJECT picker asks this before it assigns anything.
  List<HandoffAgent> handoffAgentsFor(Recording recording, String? projectId) =>
      // An id that cannot name a file is refused by the handoff itself; hiding
      // the control here saves the user a failure they could not act on.
      isSafeCaptureId(recording.id)
      ? _agentHandoff.agentsFor(projectId)
      : const <HandoffAgent>[];

  /// Where a windowed handoff opens its session; the sheet and the project
  /// cards label their modes after it.
  SessionHost get sessionHost =>
      _sessionHostResolver?.call() ?? SessionHost.herdr;

  /// The projects a handoff can run in: a repository on this machine, and not
  /// bound to Command (that path never reaches the local launcher).
  List<Project> handoffProjects() => <Project>[
    for (final Project project in _projectsResolver?.call() ?? const <Project>[])
      if (project.repoPath.trim().isNotEmpty && !project.isBoundToCommand)
        project,
  ];

  /// Whether the handoff sheet may offer a PROJECT picker for [recording].
  ///
  /// There has to be a project to pick, and the capture must not be bound to
  /// Command: the local launcher refuses such a project ([handoffAgents] is
  /// empty for it) and assigning a local repository here would route a Command
  /// capture around the control plane. A capture with no project, or one that
  /// today runs in a scratch folder (deleted, or without a repository), may
  /// choose.
  bool canPickHandoffProject(Recording recording) {
    final List<Project> options = handoffProjects();
    if (options.isEmpty) return false;
    final String? current = recording.projectId?.trim();
    if (current == null || current.isEmpty) return true;
    if (options.any((Project project) => project.id == current)) return true;
    return handoffAgents(recording).isNotEmpty;
  }

  bool canHandoff(Recording recording) => handoffAgents(recording).isNotEmpty;

  /// Where the brief for [id] will be written, relative to the repository, and
  /// the prompt the agent will be started with. Both are synchronous so the
  /// handoff sheet can show exactly what it is about to do before anything is
  /// written.
  String handoffTaskPath(String id) => _agentHandoff.taskPathFor(id);

  /// The scratch folder the handoff will run in, or null when it uses a
  /// project's repository. Shown by the sheet before anything is created.
  String? handoffWorkspace(Recording recording) =>
      handoffWorkspaceFor(recording, recording.projectId);

  /// [handoffWorkspace] as if [recording] already belonged to [projectId].
  String? handoffWorkspaceFor(Recording recording, String? projectId) =>
      _agentHandoff.workspacePathFor(recording.id, projectId);

  /// Read through [capturePrompt] rather than the handoff seam, so a capture
  /// with no project — whose handoff is `DisabledAgentHandoff` — still seeds
  /// the sheet's prompt field.
  String handoffPrompt(Recording recording) =>
      capturePrompt(_routedCapture(recording));

  /// Whether the **Send to…** sheet has anything to send: the capture has text
  /// of its own. Deliberately *not* `capturePrompt` non-empty — that falls back
  /// to the card's title, which is never empty (`Voice note · 17:09`), and a
  /// capture still transcribing must keep the control hidden.
  bool canSend(Recording recording) =>
      (recording.transcript ?? '').trim().isNotEmpty ||
      (recording.summary ?? '').trim().isNotEmpty;

  /// Targets the platform can reach, for the sheet's groups.
  Future<List<SendTarget>> sendTargets() => _captureSender.availableTargets();

  /// The one place a `Recording` is flattened for a destination, so the prompt
  /// the sheet shows and the prompt the launch uses cannot drift apart.
  RoutedCapture _routedCapture(Recording recording) => RoutedCapture(
    id: recording.id,
    projectId: recording.projectId,
    // Resolved here so a destination never has to reimplement the card's
    // fallback cascade — and never writes a uuid as a heading.
    title: displayNameFor(recording),
    rawTitle: recording.title,
    deliveries: recording.routes.length,
    body: recording.transcript ?? '',
    sourceFiles: <String>[
      for (final CaptureSegment segment in recording.segments) segment.filePath,
    ],
    capturedAt: recording.createdAt,
    type: recording.type,
    summary: recording.summary,
    // Only a current one: a stale instruction would send text the user has
    // since corrected.
    instruction: recording.instruction?.matches(recording.transcript) == true
        ? recording.instruction!.text
        : null,
    category: recording.category,
    tags: recording.tags,
  );

  /// A handoff is in flight for this capture.
  ///
  /// In memory only, like `_enrichingIds` and `_postersInFlight`: starting a
  /// session is not a state anything resumes, so it would be a compatibility
  /// change to persist for no gain. It also single-flights the launch — a
  /// double tap must not open two sessions racing on one repository.
  bool isHandingOff(String id) => _handoffsInProgress.contains(id);

  final Set<String> _handoffsInProgress = <String>{};

  /// Write the capture's brief into its repository, start the chosen agent, and
  /// close the item — the agent-session counterpart of [route].
  ///
  /// **Same order and the same reason.** The brief and the session come first,
  /// and only a launch that actually happened is allowed to mark the capture as
  /// dealt with. A throw leaves the item open, unrouted and retryable, which is
  /// the honest state: the user can see the work is still theirs.
  ///
  /// Returns null when the handoff failed; [error] carries why. Success returns
  /// the result so the caller can tell the user whether a *new* session was
  /// started or an existing one merely reattached — a running agent does not
  /// receive the new prompt, so that difference is the user's next action.
  Future<AgentHandoffResult?> handoff(
    String id, {
    required String agentId,
    String? instruction,
    bool detached = false,
  }) async {
    final int index = _recordings.indexWhere((Recording item) => item.id == id);
    if (index < 0) return null;
    final Recording recording = _recordings[index];
    if (!_handoffsInProgress.add(id)) return null;
    notifyListeners();

    final AgentHandoffResult result;
    final RoutedCapture capture = _routedCapture(recording);
    try {
      result = await _agentHandoff.handoff(
        AgentHandoffRequest(
          capture: capture,
          agentId: agentId,
          instruction: instruction?.trim().isNotEmpty == true
              ? instruction!.trim()
              : _agentHandoff.promptFor(capture),
          detached: detached,
        ),
      );
    } catch (exception) {
      _error = exception.toString();
      _logSink.log(
        'Agent handoff failed: $exception',
        level: LogLevel.error,
        recordingId: id,
      );
      _handoffsInProgress.remove(id);
      notifyListeners();
      return null;
    }
    _handoffsInProgress.remove(id);

    _error = null;
    await _update(
      id,
      (Recording item) => item.copyWith(
        routes: <RouteRecord>[...item.routes, _stamped(item, result.record)],
        isProcessedByUser: true,
        processedAt: result.record.at,
      ),
      closure: ClosureKind.handoff,
    );
    _logSink.log(
      result.attachedToExistingSession
          ? '${result.detached ? 'Found running' : 'Attached to'} '
                '${result.record.target} · brief at ${result.taskPath}'
          : result.detached
          ? 'Started ${result.record.target} in the background · '
                '${result.attachCommand ?? attachCommandFor(result.sessionName)}'
                ' · '
                'brief at ${result.taskPath}'
          : 'Handed off to ${result.record.target} · brief at ${result.taskPath}',
      recordingId: id,
    );
    unawaited(refreshArtifacts(id));
    return result;
  }

  /// Open a terminal on the agent session [sessionName] — the way back into a
  /// session [handoff] started detached, or found already running.
  ///
  /// Nothing about the capture changes: the route was recorded when the
  /// session started, and looking at it is not a second delivery. Returns
  /// false with [error] set when the session is not running or no terminal
  /// can open.
  Future<bool> attachSession(String sessionName) async {
    try {
      await _agentHandoff.attach(sessionName);
    } catch (exception) {
      _error = exception.toString();
      _logSink.log('Attach failed: $exception', level: LogLevel.error);
      notifyListeners();
      return false;
    }
    _error = null;
    notifyListeners();
    return true;
  }

  /// Send a capture's text to an assistant, the share sheet or the clipboard —
  /// the project-free counterpart of [handoff], and it shares its single-flight
  /// set so a double tap cannot open two tabs.
  ///
  /// **Delivery first, as everywhere:** a throw records nothing and leaves the
  /// item open, with only [error] set. **Unlike [handoff] a success does not
  /// close the capture.** A browser opening is not a prompt sent, a share sheet
  /// confirms little and a clipboard write confirms nothing, so the route is
  /// recorded — the capture says where it went — and closing stays the user's
  /// call ("Mark done" in the sheet, which goes through [toggleProcessed]).
  ///
  /// Returns null on failure, on a dismissed share sheet, when a send is
  /// already in flight for [id], and when there is nothing to send. [prompt] is
  /// the sheet's editable text; a blank one falls back to the capture's own
  /// text, and a capture with none is refused with [error] rather than sent as
  /// its stand-in title.
  ///
  /// **A delivered send is always returned, even when recording it failed.** If
  /// the route cannot be persisted the text has still left this device, so
  /// returning null would tell the user nothing was sent and invite a second
  /// send. The outcome comes back, nothing is recorded, and [error] says the
  /// send was not recorded — a non-null [error] after a non-null return is
  /// that state.
  Future<SendOutcome?> send(String id, SendTarget target, String prompt) async {
    final int index = _recordings.indexWhere((Recording item) => item.id == id);
    if (index < 0) return null;
    final Recording recording = _recordings[index];
    if (!_handoffsInProgress.add(id)) return null;
    // Cleared up front so a failure from an earlier send is not read as this
    // one's: a dismissed share sets nothing, and the sheet shows [error].
    _error = null;
    notifyListeners();

    final RoutedCapture capture = _routedCapture(recording);
    final String text = prompt.trim().isNotEmpty
        ? prompt.trim()
        : canSend(recording)
        ? capturePrompt(capture)
        : '';
    if (text.isEmpty) {
      _error = 'The prompt is empty — there is nothing to send.';
      _handoffsInProgress.remove(id);
      notifyListeners();
      return null;
    }

    final SendOutcome? outcome;
    try {
      outcome = await _captureSender.send(capture, target, text);
    } catch (exception) {
      _error = exception.toString();
      _logSink.log(
        'Send failed: $exception',
        level: LogLevel.error,
        recordingId: id,
      );
      _handoffsInProgress.remove(id);
      notifyListeners();
      return null;
    }
    _handoffsInProgress.remove(id);
    if (outcome == null) {
      // A dismissed share sheet: the user's own answer, not an error.
      notifyListeners();
      return null;
    }

    try {
      await _update(
        id,
        (Recording item) => item.copyWith(
          routes: <RouteRecord>[...item.routes, outcome!.record],
        ),
      );
    } catch (exception) {
      _error = 'Sent to ${outcome.record.target}, but not recorded on this '
          'capture: $exception';
      _logSink.log(
        'Send to ${outcome.record.target} was not recorded: $exception',
        level: LogLevel.error,
        recordingId: id,
      );
      notifyListeners();
      return outcome;
    }
    _logSink.log('Sent to ${outcome.record.target}.', recordingId: id);
    return outcome;
  }

  /// Scans project repository and note vault for any artifacts or results
  /// generated for capture [id], updating the capture's artifact list.
  ///
  /// Where it looks: the project's repository; or, for a capture with no
  /// repository, its scratch folder when the handoff has one; and the vault.
  /// A capture with no project and no scratch folder returns its current list
  /// untouched.
  Future<List<AgentArtifact>> refreshArtifacts(String id) async {
    final int index = _recordings.indexWhere((Recording item) => item.id == id);
    if (index < 0) return const <AgentArtifact>[];
    final Recording recording = _recordings[index];
    final String? projectId = recording.projectId;
    Project? project = projectId == null || projectId.isEmpty
        ? null
        : _projectById?.call(projectId);
    if (project == null || project.repoPath.trim().isEmpty) {
      // A capture handed off with no repository ran in a scratch folder, and
      // that folder is where its results are. Scanned as a repository root so
      // the scanner needs no second code path.
      final String? workspace = _agentHandoff.workspacePathFor(id, projectId);
      if (workspace != null) {
        project = Project(
          id: 'capture-$id',
          name: 'Capture',
          repoPath: workspace,
        );
      } else if (project == null) {
        // No project and no scratch folder: nothing to scan, not even the vault.
        return recording.artifacts;
      }
      // Otherwise a project with an empty `repoPath` and no scratch root is
      // scanned as it always was — only the vault can match.
    }

    final Directory? vaultDir = _vaultDirectory?.call();

    final List<AgentArtifact> found = await _artifactScanner.scanForCapture(
      recording: recording,
      project: project,
      vaultDirectory: vaultDir,
    );

    if (!_areArtifactsEqual(recording.artifacts, found)) {
      await _update(id, (Recording item) => item.copyWith(artifacts: found));
    }
    return found;
  }

  /// Manually attaches a file/note as a connected artifact to capture [id].
  Future<void> attachArtifact(String id, String filePath) async {
    final int index = _recordings.indexWhere((Recording item) => item.id == id);
    if (index < 0) return;
    final Recording recording = _recordings[index];
    final File file = File(filePath);
    if (!await file.exists()) return;

    final FileStat stat = await file.stat();
    final String title = p.basenameWithoutExtension(filePath);
    final AgentArtifact artifact = AgentArtifact(
      id: filePath,
      captureId: id,
      title: title,
      path: filePath,
      updatedAt: stat.modified,
      kind: AgentArtifactKind.connectedNote,
    );

    final List<AgentArtifact> updated = <AgentArtifact>[
      ...recording.artifacts.where((AgentArtifact a) => a.path != filePath),
      artifact,
    ];

    await _update(id, (Recording item) => item.copyWith(artifacts: updated));
  }

  static bool _areArtifactsEqual(List<AgentArtifact> a, List<AgentArtifact> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i].path != b[i].path || a[i].updatedAt != b[i].updatedAt) {
        return false;
      }
    }
    return true;
  }

  /// Whether captures are being copied to a second location as markdown.
  /// Synchronous, like [canRoute], because it is configuration rather than
  /// state and the Config tab reads it during `build`.
  bool get mirrorsToVault => _noteVault.isConfigured;

  /// Copy every capture that has text into the vault.
  ///
  /// The backfill half of the feature, and not optional: mirroring only new
  /// captures would leave the queue the user already has permanently outside
  /// the vault, with no way in short of re-recording it. Runs sequentially on
  /// purpose — it is a user-initiated sweep over the user's own disk, and a
  /// hundred concurrent writes into a directory their notes application is
  /// watching buys nothing but a stampede of file events.
  /// Refreshes what the control plane says about every capture it holds.
  ///
  /// **Called on foreground and on pull-to-refresh, never on a timer.** Nothing
  /// here is worth a wake-up, and a phone polling a homelab on a schedule is a
  /// battery cost with nobody waiting on the answer.
  ///
  /// Best-effort under the `ClipboardSink` contract, and more strongly so: an
  /// outcome is a *cache* of somebody else's state, so a failed refresh must
  /// cost nothing at all. In particular an unreachable aggregator **keeps the
  /// last outcome and its `checkedAt`** rather than clearing it — the stale
  /// answer plus the time it was true is strictly more than a blank line, and
  /// clearing would turn "nobody has looked lately" into "nothing has
  /// happened".
  Future<int> refreshCommandOutcomes() async {
    if (_refreshingOutcomes || _indexUnreadable) return 0;
    _refreshingOutcomes = true;
    int updated = 0;
    try {
      // A snapshot: the list is rewritten by `_update` inside the loop, and an
      // item can be deleted while a request is in flight.
      for (final String id
          in _recordings
              .map((Recording item) => item.id)
              .toList(growable: false)) {
        final Recording? item = _recordingOrNull(id);
        final RouteRecord? route = item?.routes.isNotEmpty == true
            ? item!.routes.last
            : null;
        final RouteOutcome? known = route?.outcome;
        if (route == null || known == null) continue;
        final bool hermes = route.kind == RouteKind.hermes;
        if (route.kind != RouteKind.command && !hermes) continue;
        // A finished Hermes task cannot become unfinished: stop asking.
        if (hermes && known.state == CommandState.done) continue;
        if (_abandonedBriefs.contains(known.briefId)) continue;

        final RouteOutcome next;
        try {
          if (hermes) {
            final HermesTaskStatus status = await _hermesStatusClient.status(
              known.briefId,
            );
            next = known.copyWith(
              state: status.state ?? known.state,
              // An absent summary does not blank one already known.
              summary: status.summary,
              checkedAt: DateTime.now(),
            );
          } else {
            final CommandBriefStatus status = await _commandClient.briefStatus(
              known.briefId,
            );
            next = known.copyWith(
              // A state this build cannot read keeps the one it had: the poll
              // is a cache refresh, and a newer label must not blank out a
              // known answer.
              state: status.state ?? known.state,
              issues: status.issues.isEmpty ? known.issues : status.issues,
              prUrl: status.prUrl ?? known.prUrl,
              checkedAt: DateTime.now(),
            );
          }
        } on CommandBriefGoneException catch (error) {
          // The one failure that will not come right by waiting.
          _abandonedBriefs.add(known.briefId);
          _logSink.log('$error', level: LogLevel.warn, recordingId: id);
          continue;
        } on HermesTaskGoneException catch (error) {
          _abandonedBriefs.add(known.briefId);
          _logSink.log('$error', level: LogLevel.warn, recordingId: id);
          continue;
        } catch (exception) {
          _logSink.log(
            'Could not refresh the ${hermes ? 'Hermes' : 'Command'} outcome: '
            '$exception',
            level: LogLevel.warn,
            recordingId: id,
          );
          continue;
        }
        if (_disposed) return updated;

        // The request awaited: the capture may have been routed again or
        // deleted meanwhile. The answer belongs to the delivery it was asked
        // about and to no other.
        final RouteRecord? latest = _recordingOrNull(id)?.routes.lastOrNull;
        if (latest == null ||
            latest.kind != route.kind ||
            latest.outcome?.briefId != known.briefId) {
          continue;
        }

        updated++;
        await _update(
          id,
          (Recording current) => current.copyWith(
            routes: <RouteRecord>[
              ...current.routes.sublist(0, current.routes.length - 1),
              current.routes.last.withOutcome(next),
            ],
          ),
        );
        // Only after the outcome is on disk, and only on a *change* into a
        // state worth a look: asking again about a brief that is still `done`
        // must not ring a second time.
        if (next.state != known.state && outcomeNeedsAttention(next.state)) {
          final Recording? saved = _recordingOrNull(id);
          if (saved != null && saved.routes.isNotEmpty) {
            _announceOutcome(id, saved.routes.last);
          }
        }
      }
    } finally {
      _refreshingOutcomes = false;
    }
    return updated;
  }

  /// Hands one outcome change to the notifier under the `ClipboardSink`
  /// contract: after the persist, unawaited, every failure swallowed. A
  /// notifier that answers false — no permission, no platform support — leaves
  /// the outcome on the card, which is where it was always shown.
  void _announceOutcome(String id, RouteRecord route) {
    final RouteOutcome? outcome = route.outcome;
    if (outcome == null) return;
    final OutcomeAnnouncement announcement = OutcomeAnnouncement(
      recordingId: id,
      state: outcome.state,
      summary: spokenOutcomeSummary(route),
    );
    late final Future<void> job;
    job = _notifyOutcome(
      id,
      announcement,
    ).whenComplete(() => _outcomeAnnouncements.remove(job));
    _outcomeAnnouncements.add(job);
  }

  Future<void> _notifyOutcome(
    String id,
    OutcomeAnnouncement announcement,
  ) async {
    try {
      await _outcomeNotifier.notify(announcement);
    } catch (exception) {
      _logSink.log(
        'Could not announce the Command outcome: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
    }
  }

  /// Completes once every outcome announcement started so far has settled.
  @visibleForTesting
  Future<void> waitForOutcomeAnnouncements() async {
    while (_outcomeAnnouncements.isNotEmpty) {
      await Future.wait(_outcomeAnnouncements.toList(growable: false));
    }
  }

  /// Asks the speaker once whether it can talk. A probe that throws reads as
  /// "no speaker": the card is the whole feature without one.
  Future<void> _probeOutcomeSpeaker() async {
    try {
      _canListenToOutcome = await _outcomeSpeaker.isAvailable();
    } catch (exception) {
      _canListenToOutcome = false;
      _logSink.log(
        'Text-to-speech is unavailable: $exception',
        level: LogLevel.warn,
      );
    }
  }

  /// Whether the Listen control is offered at all — a property of the install,
  /// not of a capture. Pair it with [hasOutcome] per row.
  bool get canListenToOutcome => _canListenToOutcome;

  /// Whether [id]'s latest delivery carries an outcome to listen or reply to.
  bool hasOutcome(String id) => _outcomeRoute(id) != null;

  /// The latest delivery of [id], when it carries an outcome.
  RouteRecord? _outcomeRoute(String id) {
    final Recording? item = _recordingOrNull(id);
    if (item == null || item.routes.isEmpty) return null;
    final RouteRecord route = item.routes.last;
    return route.outcome == null ? null : route;
  }

  /// What [listenToOutcome] would say about [id], or null when it has no
  /// outcome. Built from the outcome alone — never the capture's own text.
  String? outcomeSummaryFor(String id) {
    final RouteRecord? route = _outcomeRoute(id);
    return route == null ? null : spokenOutcomeSummary(route);
  }

  /// Reads [id]'s outcome summary aloud.
  ///
  /// False when there is nothing to say or nothing to say it with — no
  /// outcome, no text-to-speech, or the engine failed — and the card view,
  /// which already shows the outcome, is then the whole feature.
  Future<bool> listenToOutcome(String id) async {
    final String? summary = outcomeSummaryFor(id);
    if (summary == null) return false;
    try {
      if (!await _outcomeSpeaker.isAvailable()) return false;
      await _outcomeSpeaker.speak(summary);
      return true;
    } catch (exception) {
      _logSink.log(
        'Could not read the outcome aloud: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
      return false;
    }
  }

  /// Starts a spoken reply to [id]'s outcome.
  ///
  /// Nothing but [startRecording] with `appendTo`: the reply becomes a new
  /// segment of the same capture through the one append path, so it is on
  /// disk and verified before the parent row changes, and it re-opens the
  /// capture for a follow-up handoff. Nothing is sent anywhere — acting on the
  /// reply stays an explicit handoff. False when [id] has no outcome to reply
  /// to or the recording did not start.
  Future<bool> replyToOutcome(String id) async {
    if (_outcomeRoute(id) == null) return false;
    await startRecording(appendTo: id);
    return _isRecording && _appendTargetId == id;
  }

  /// Opens a delivery's page on the control plane, or its pull request.
  ///
  /// The pull request wins when there is one: it is the thing the user actually
  /// wants to look at by then, and the brief page is a step on the way to it.
  Future<void> openCommandOutcome(RouteOutcome outcome) async {
    final Uri? url = commandOutcomeUrl(outcome);
    if (url == null) return;
    try {
      await _mediaOpener.open(url.toString());
      _error = null;
    } catch (exception) {
      _error = 'Could not open $url: $exception';
      _logSink.log('$_error', level: LogLevel.error);
    }
    notifyListeners();
  }

  /// Null when nothing can be opened — no pull request and no configured
  /// address — which the card renders as a dimmed line rather than hiding it.
  Uri? commandOutcomeUrl(RouteOutcome outcome) {
    final String? pr = outcome.prUrl;
    if (pr != null) return Uri.tryParse(pr);
    final String base = _commandBaseUrl?.call()?.trim() ?? '';
    if (base.isEmpty) return null;
    final Uri? parsed = Uri.tryParse(base);
    if (parsed == null || !parsed.hasScheme) return null;
    return parsed.replace(
      pathSegments: <String>[
        ...parsed.pathSegments.where((String segment) => segment.isNotEmpty),
        'briefs',
        outcome.briefId,
      ],
    );
  }

  Recording? _recordingOrNull(String id) {
    for (final Recording item in _recordings) {
      if (item.id == id) return item;
    }
    return null;
  }

  Future<VaultMirrorSummary> mirrorAll() async {
    VaultMirrorSummary summary = const VaultMirrorSummary();
    if (!_noteVault.isConfigured) return summary;

    // Snapshotted: the drain can complete an item mid-sweep, and iterating the
    // live list while it is replaced wholesale by `_update` would throw.
    for (final Recording item in List<Recording>.of(_recordings)) {
      if ((item.transcript ?? '').trim().isEmpty) continue;
      try {
        summary = summary.plus(await _mirrorOne(item));
      } catch (exception) {
        summary = summary.withFailure();
        _logSink.log(
          'Vault mirror failed: $exception',
          level: LogLevel.warn,
          recordingId: item.id,
        );
      }
      if (_disposed) break;
    }
    _logSink.log(
      'Vault sweep · ${summary.created} new, ${summary.updated} updated, '
      '${summary.unchanged} unchanged, ${summary.foreign} left alone, '
      '${summary.failed} failed',
    );
    return summary;
  }

  /// Computes how many recordings exist in the queue and how many of them
  /// have been mirrored to the configured note vault.
  Future<VaultSyncStats> vaultStats() async {
    final List<Recording> list = List<Recording>.of(_recordings);
    final int total = list.length;
    if (!_noteVault.isConfigured || total == 0) {
      return VaultSyncStats(total: total, mirrored: 0);
    }
    final int mirrored = await _noteVault.countMirrored(
      list.map((Recording item) => item.id),
    );
    return VaultSyncStats(total: total, mirrored: mirrored);
  }

  /// Manually sync/retry mirroring a single capture to the configured note vault.
  Future<VaultOutcome?> retryVaultMirror(String id) async {
    if (!_noteVault.isConfigured) return null;
    final int index = _recordings.indexWhere((Recording item) => item.id == id);
    if (index < 0) return null;
    final Recording item = _recordings[index];
    if ((item.transcript ?? '').trim().isEmpty) return null;

    try {
      final VaultOutcome outcome = await _mirrorOne(item);
      notifyListeners();
      return outcome;
    } catch (exception) {
      _logSink.log(
        'Vault mirror failed: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
      return null;
    }
  }

  /// Whether a specific capture is currently mirrored in the note vault.
  Future<bool> isCaptureMirrored(String id) async {
    if (!_noteVault.isConfigured) return false;
    return _noteVault.hasNote(id);
  }

  /// Re-queue a failed (or any) item for processing. Like capture, this only
  /// enqueues — it does not hold the `_isBusy` capture lock, so a retry never
  /// blocks starting a new recording.
  Future<void> retryTranscription(String id) async {
    _logSink.log('Retrying processing.', level: LogLevel.warn, recordingId: id);
    await _enqueueProcessing(id);
  }

  /// How long the currently in-flight processing job has been running, or null
  /// if [id] is not currently processing or has not started.
  Duration? processingElapsedFor(String id) {
    if (_processingId == id && _processingStartTime != null) {
      return DateTime.now().difference(_processingStartTime!);
    }
    return null;
  }

  /// Cancel an in-flight or queued processing job for [id].
  ///
  /// Marks the capture as `failed` with error "Cancelled by user" and stops
  /// in-flight timers or queues. The source file remains intact on disk and
  /// retryable via [retryTranscription].
  Future<void> cancelProcessing(String id) async {
    _logSink.log('Cancelling processing.', level: LogLevel.warn, recordingId: id);
    if (_processingQueue.contains(id)) {
      _processingQueue.remove(id);
      await _update(
        id,
        (Recording item) => item.copyWith(
          status: RecordingStatus.failed,
          error: 'Cancelled by user',
        ),
      );
      _logSink.log('Queued processing cancelled by user.', recordingId: id);
      if (!_disposed) notifyListeners();
      return;
    }
    if (_processingId == id) {
      _cancelledProcessingIds.add(id);
      _rerunAfterCurrent.remove(id);
      _processingTickerTimer?.cancel();
      _processingTickerTimer = null;
      _processingStartTime = null;
      await _update(
        id,
        (Recording item) => item.copyWith(
          status: RecordingStatus.failed,
          error: 'Cancelled by user',
        ),
      );
      _logSink.log('Processing cancelled by user.', recordingId: id);
      if (!_disposed) notifyListeners();
    }
  }

  /// Re-run only the optional LLM stage against the text already on disk.
  ///
  /// This is intentionally separate from [retryTranscription]: enrichment can
  /// fail (or the app can stop) after processing has already completed, and
  /// re-running an expensive transcription/OCR pass would add cost and risk
  /// overwriting a corrected transcript for no benefit.
  Future<void> retryEnrichment(String id) async {
    final int index = _recordings.indexWhere((Recording item) => item.id == id);
    if (index < 0 || _enrichingIds.contains(id)) return;

    final String text = _recordings[index].transcript ?? '';
    if (text.trim().isEmpty) {
      _logSink.log(
        'Enrichment skipped — this capture has no text.',
        level: LogLevel.warn,
        recordingId: id,
      );
      return;
    }

    // Claimed before the first await, like `_postersInFlight`: below this point
    // the call can wait for the scope, and a second tap in that window would
    // otherwise buy the same capture a second model call.
    if (!_enrichmentRetries.add(id)) return;

    _logSink.log('Retrying enrichment.', level: LogLevel.warn, recordingId: id);
    try {
      // The usage sink's scope is ambient (see `UsageSink`): only one job may
      // be open at a time, or its events land against whichever capture the
      // *other* open job named. This *waits* for the drain — or an earlier
      // retry — rather than refusing, so the button is never a no-op, and it
      // holds the scope for its own job so the drain cannot land on top of it.
      final void Function() releaseUsageScope = await _acquireUsageScope();
      try {
        // The wait can outlive the page. Nothing below is worth starting for a
        // controller that is gone, and `_enrich` would notify a dead notifier.
        if (_disposed) return;
        // Re-read: the capture can be deleted, or its text edited, while this
        // call waits its turn. Enriching the text that was on screen when the
        // button was pressed would overwrite a newer correction's summary.
        final int now = _recordings.indexWhere((Recording i) => i.id == id);
        if (now < 0) return;
        final String current = _recordings[now].transcript ?? '';
        if (current.trim().isEmpty) return;

        _beginUsageJob(id, UsageStage.enrichment);
        try {
          await _enrich(id, current);
        } finally {
          _endUsageJob();
        }
        // Same tail as the processing path: a better title is only half the
        // point if the copy in the vault keeps the old one.
        await _mirrorToVault(id);
      } finally {
        releaseUsageScope();
      }
    } finally {
      _enrichmentRetries.remove(id);
    }
  }

  /// The fingerprint of the profile ("soul") the next capture would be sent —
  /// what a rank is stale against. Resolved through the same context source
  /// as enrichment, so a `SOUL.md` and its fallback count exactly as they do
  /// there. Null when no profile would be sent.
  Future<String?> currentProfileBasis() async {
    try {
      return (await _enrichmentContextSource.contextFor(null)).profileBasis;
    } catch (_) {
      return null;
    }
  }

  /// How many captures on the desk were ranked under an older soul.
  Future<int> staleRankCount() async =>
      staleRanks(_recordings, await currentProfileBasis()).length;

  /// Non-null while [rerankStale] runs. In memory only, like
  /// `_enrichingIds`: a re-rank is not a state anything resumes.
  RerankProgress? get rerankProgress => _rerankProgress;
  RerankProgress? _rerankProgress;
  bool _rerankCancelled = false;

  /// Stop a running [rerankStale] after the item in flight. The rank that
  /// item is getting still lands; nothing after it is called.
  void cancelRerank() {
    if (_rerankProgress != null) _rerankCancelled = true;
  }

  /// Re-rank every capture on the desk whose priority was judged against an
  /// older soul (see [isStaleRank]).
  ///
  /// A **ranking pass, not a re-enrichment**: only `priority`,
  /// `priorityReason` and `priorityBasis` change. Title, category, summary and
  /// tags stay as they are — the soul changing says nothing about what a
  /// capture is called.
  ///
  /// Sequential, one model call per capture, each inside the usage scope like
  /// [retryEnrichment], so the cost lands against the right capture. An item
  /// is re-checked when its turn comes, and again inside the write: a rank the
  /// user set by hand meanwhile clears its basis, stops being stale, and wins.
  /// One failure is logged and the pass moves on. Single-flight: a second call
  /// while one runs returns at once.
  Future<RerankSummary> rerankStale() async {
    if (_rerankProgress != null) return const RerankSummary();
    final String? basis = await currentProfileBasis();
    final List<String> ids = <String>[
      for (final Recording item in staleRanks(_recordings, basis)) item.id,
    ];
    if (ids.isEmpty || _disposed) return const RerankSummary();

    _rerankCancelled = false;
    _rerankProgress = RerankProgress(done: 0, total: ids.length);
    notifyListeners();
    _logSink.log('Re-ranking ${ids.length} captures against the current soul.');

    int reranked = 0;
    int skipped = 0;
    int failed = 0;
    bool cancelled = false;
    try {
      for (final String id in ids) {
        if (_disposed || _rerankCancelled) {
          cancelled = _rerankCancelled;
          break;
        }
        final void Function() releaseUsageScope = await _acquireUsageScope();
        try {
          if (_disposed) break;
          final int index = _recordings.indexWhere((Recording i) => i.id == id);
          final Recording? item = index < 0 ? null : _recordings[index];
          final String text = item?.transcript ?? '';
          // `add` is also the mutex against a retry or the drain enriching the
          // same capture right now — the card's ANALYZING pill shows it too.
          if (item == null ||
              !isStaleRank(item, basis) ||
              text.trim().isEmpty ||
              !_enrichingIds.add(id)) {
            skipped++;
            continue;
          }
          if (!_disposed) notifyListeners();
          try {
            final EnrichmentContext context = await _resolveEnrichmentContext(
              id,
            );
            _beginUsageJob(id, UsageStage.enrichment);
            final EnrichmentResult result;
            try {
              result = await _enrichmentService.enrich(text, context: context);
            } finally {
              _endUsageJob();
            }
            final CapturePriority? priority = result.priority;
            if (priority == null) {
              skipped++;
              continue;
            }
            bool wrote = false;
            await _update(id, (Recording current) {
              if (!isStaleRank(current, basis)) return current;
              wrote = true;
              return current.copyWith(
                priority: priority,
                priorityReason: result.priorityReason,
                clearPriorityReason: result.priorityReason == null,
                priorityBasis: context.profileBasis,
                clearPriorityBasis: context.profileBasis == null,
              );
            }, source: RevisionSource.enrichment);
            if (wrote) {
              reranked++;
              _logSink.log('Re-ranked · ${priority.label}', recordingId: id);
            } else {
              skipped++;
            }
          } finally {
            _enrichingIds.remove(id);
          }
        } catch (exception) {
          failed++;
          _logSink.log(
            'Re-rank failed: $exception',
            level: LogLevel.warn,
            recordingId: id,
          );
        } finally {
          releaseUsageScope();
          _rerankProgress = _rerankProgress?.advance();
          if (!_disposed) notifyListeners();
        }
      }
    } finally {
      _rerankProgress = null;
      _rerankCancelled = false;
      if (!_disposed) notifyListeners();
      _logSink.log(
        'Re-rank ${cancelled ? 'cancelled' : 'done'} · $reranked re-ranked, '
        '$skipped skipped, $failed failed',
      );
    }
    return RerankSummary(
      reranked: reranked,
      skipped: skipped,
      failed: failed,
      cancelled: cancelled,
    );
  }

  /// Resume jobs left non-terminal or interrupted (e.g. by app termination,
  /// background suspension, timeout or crash).
  ///
  /// Scans [_recordings] for captures in [RecordingStatus.pendingTranscription],
  /// [RecordingStatus.transcribing], or matching [Recording.awaitsProcessing].
  /// Re-enqueues them idempotently.
  Future<void> resumeInterruptedProcessing() async {
    if (_indexUnreadable || _disposed) return;
    final List<String> stuck = _recordings
        .where(
          (Recording item) =>
              item.status == RecordingStatus.pendingTranscription ||
              item.status == RecordingStatus.transcribing ||
              item.awaitsProcessing,
        )
        .map((Recording item) => item.id)
        .toList();
    for (final String id in stuck) {
      await _enqueueProcessing(id);
    }
  }

  /// Enqueues a capture that is already persisted. Never throws: a failed
  /// enqueue leaves the item `saved` on disk, so the caller must still report
  /// Whether every segment's source file is on this device. A pulled row
  /// can arrive before its media; processing must wait for it.
  bool _allSourcesLocal(Recording item) => item.segments.every(
    (CaptureSegment s) =>
        p.isAbsolute(s.filePath) && File(s.filePath).existsSync(),
  );

  /// the capture as persisted (a retry on `false` would save it twice).
  Future<void> _enqueueAfterPersist(String id) async {
    // Before the try: the push must not depend on the enqueue succeeding.
    _scheduleEditSync();
    try {
      await _enqueueProcessing(id);
    } catch (exception) {
      _error = 'Saved, but it could not be queued for processing: $exception';
      _logSink.log(
        'Enqueue failed after persist: $exception',
        level: LogLevel.error,
        recordingId: id,
      );
    }
  }

  /// Mark an already-persisted item `pendingTranscription`, add it to the
  /// processing queue, and kick the drain loop if it is idle. Returns once the
  /// queued state is persisted; the actual processing runs in the background.
  /// De-dupes so a double capture/retry cannot enqueue the same item twice.
  ///
  /// The single funnel behind [resumeInterruptedProcessing], [retryTranscription]
  /// and every capture entry point — which is why the file-existence guard
  /// below lives here rather than in each caller. It requires every
  /// segment's source, not only segment 0's. A capture path always calls
  /// this right after verifying its own source file, so the guard never
  /// trips for a local capture. A row pulled by sync, though, arrives
  /// as metadata whose media has not synced yet: its `filePath` may be a
  /// bare name the Storage slot has not re-rooted yet, or an absolute path
  /// to a file it has not downloaded yet (see [_rerootSyncedPaths]). Enqueuing it anyway would let `resumeInterruptedProcessing` or
  /// the RETRY sweep hand the processor a file that does not exist, sweeping
  /// the capture to `failed` for a transcription that already succeeded on
  /// the device that made it — see `docs/architecture/sync.md` and
  /// `docs/architecture/capture-pipeline.md`.
  Future<void> _enqueueProcessing(String id) async {
    // Idempotent: don't re-enqueue an item that is already queued or currently
    // running — that would process it twice (the UI only ever retries `failed`
    // items, so this is a defensive guard).
    if (_processingQueue.contains(id)) return;
    _copiedIds.remove(id);
    if (id == _processingId) {
      _rerunAfterCurrent.add(id);
      return;
    }
    final Recording? item = _recordings
        .where((Recording r) => r.id == id)
        .cast<Recording?>()
        .firstOrNull;
    // Every segment, not only segment 0: a pulled multi-fragment row can
    // have fragment 0 downloaded while a later one is still waiting.
    if (item != null && !_allSourcesLocal(item)) {
      _logSink.log(
        'source not on this device yet — waiting for media sync',
        recordingId: id,
      );
      return;
    }
    _processingQueue.add(id);
    await _update(
      id,
      (Recording item) => item.copyWith(
        status: RecordingStatus.pendingTranscription,
        clearError: !_isCaptureWarning(item.error),
      ),
    );
    _logSink.log('Queued for processing.', recordingId: id);
    unawaited(_drainProcessingQueue());
  }

  /// Test helper: await until the background queue has fully drained. Processing
  /// is now asynchronous — capture returns before jobs finish — so tests that
  /// assert a `completed` status must await this first.
  @visibleForTesting
  Future<void> waitForProcessing({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    // Startup poster/hash backfills and capture-time hashing run unawaited, so
    // they are part of "the background work has settled" for test purposes.
    await _posterBackfill;
    await _hashBackfill;

    // **The bound is a backstop, not a schedule, and it must be loud.** This
    // used to give up after 10,000 microtask turns and return as though the
    // work had finished — so on a machine busy enough that the real IO had not
    // landed yet, every assertion after the call read pre-completion state.
    // That is what made `vault_mirror_test` report `Bad state: No element` on
    // a CI runner and pass on every idle one: the note was not missing, it had
    // simply not been written yet, and nothing said so. A turn count measures
    // how busy the machine is; it says nothing about whether the work is done.
    //
    // Now it waits on the condition alone and throws when the backstop
    // expires, naming what was still outstanding. A hang is still bounded —
    // it just can no longer be mistaken for success.
    final DateTime deadline = DateTime.now().add(timeout);
    while (_isDraining ||
        pendingProcessingCount > 0 ||
        _postersInFlight.isNotEmpty ||
        _hashesInFlight.isNotEmpty) {
      if (DateTime.now().isAfter(deadline)) {
        throw StateError(
          'waitForProcessing timed out after $timeout with work outstanding: '
          'draining=$_isDraining, queued=$pendingProcessingCount, '
          'posters=${_postersInFlight.length}, hashes=${_hashesInFlight.length}.',
        );
      }
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// Drain the processing queue one job at a time, in the background. Runs
  /// independently of the `_isBusy` capture lock so captures proceed while jobs
  /// run; `_isDraining` keeps it single-flight so at most one job runs at once.
  Future<void> _drainProcessingQueue() async {
    if (_isDraining) return;
    _isDraining = true;
    notifyListeners();
    try {
      while (_processingQueue.isNotEmpty && !_disposed) {
        final String id = _processingQueue.removeAt(0);
        // The item could have been dropped between enqueue and now; skip it.
        if (!_recordings.any((Recording item) => item.id == id)) continue;
        await _processOne(id);
        // Through the funnel, so the row goes back to `pendingTranscription`
        // and the loop picks it up; segments that already have text are
        // skipped by `_processOne`.
        if (_rerunAfterCurrent.remove(id) && !_disposed) {
          try {
            await _enqueueProcessing(id);
          } catch (exception) {
            // This loop runs unawaited; a throw here would be unhandled. The
            // row stays as the job left it and RETRY picks the fragment up.
            _logSink.log(
              'Could not re-queue an appended fragment: $exception',
              level: LogLevel.error,
              recordingId: id,
            );
          }
        }
      }
    } finally {
      _isDraining = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// Run the processor for one item: `transcribing` → `completed`/`failed`, then
  /// the clipboard hand-off. Same state machine for every [CaptureType]; only
  /// the processor differs. Never touches the source file.
  Future<void> _processOne(String id) async {
    // Claimed synchronously, before the await below: the id has already left
    // `_processingQueue`, so a `retryTranscription` landing in that gap would
    // otherwise queue it a second time and process it twice.
    _processingId = id; // marks this id in-flight so it can't be re-enqueued
    _processingStartTime = DateTime.now();
    _processingTicker.value = Duration.zero;
    _processingTickerTimer?.cancel();
    // Ticks into `processingTicker` rather than a controller-wide
    // notification: the elapsed time repaints one label, while notifying the
    // controller rebuilds the whole page. The status transitions above and
    // below still notify.
    _processingTickerTimer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) {
        if (!_disposed &&
            _processingId != null &&
            _processingStartTime != null) {
          _processingTicker.value = DateTime.now().difference(
            _processingStartTime!,
          );
        }
      },
    );
    // Waits out an enrichment retry that is already holding the ambient usage
    // scope open. Taken here rather than around the `beginJob` pairs below so
    // the whole job owns the scope: the ordering inside is fixed (see the
    // comments there) and must not gain an await point in the middle of it.
    final void Function() releaseUsageScope = await _acquireUsageScope();
    try {
      if (_disposed || _cancelledProcessingIds.contains(id)) return;
      await _update(
        id,
        (Recording item) => item.copyWith(status: RecordingStatus.transcribing),
      );
      _logSink.log('Processing started.', recordingId: id);

      // Re-read rather than trust the id: the item can be deleted in the await
      // above, and `firstWhere` would then throw out of a loop that runs
      // unawaited — an unhandled async error with the queue left mid-flight.
      final int index = _recordings.indexWhere(
        (Recording item) => item.id == id,
      );
      if (index < 0 || _cancelledProcessingIds.contains(id)) return;
      final Recording recording = _recordings[index];

      // Deliberately outside the try below, and before any processor runs. A
      // video whose transcription fails — no active profile, an audio codec
      // ffmpeg cannot read — is exactly the item the user most needs to
      // recognise in the queue, so the poster must not be collateral damage of
      // that failure. The reverse holds too: `_extractPoster` swallows
      // everything, so a missing ffmpeg costs a thumbnail and never a status.
      await _extractPoster(recording.id);

      if (_cancelledProcessingIds.contains(id)) return;

      try {
        final List<CaptureSegment> pending = recording.segments
            .where((CaptureSegment segment) => segment.isPending)
            .toList();
        if (pending.isEmpty) {
          // Every segment already has text. Reached by a retry of a capture
          // that is not failed; re-sending would spend a provider call on text
          // the app already holds.
          _logSink.log('Nothing left to process.', recordingId: id);
          await _update(
            id,
            (Recording item) => item.copyWith(
              status: RecordingStatus.completed,
              clearError: !_isCaptureWarning(item.error),
            ),
          );
          return;
        }

        String? failure;
        for (final CaptureSegment segment in pending) {
          if (_disposed || _cancelledProcessingIds.contains(id)) return;
          // Re-read at every step: the list is rewritten inside this loop, and
          // the capture can be deleted between two segments.
          if (!_recordings.any((Recording item) => item.id == id)) return;

          // Pinned per segment: a runtime swap (Models tab) during an await
          // must not redirect a job that already started, and two segments of
          // one capture can resolve to different processors.
          final Processor processor = _registry.forType(segment.type);
          // Scope the events this segment produces to this capture. The pair
          // is safe here and only here: the drain is single-flight, so exactly
          // one job is ever open. `durationMs` is 0 on uploads, which the sink
          // reads as "no fallback" rather than as zero-length audio.
          _beginUsageJob(
            id,
            _stageFor(segment.type),
            audioSeconds: segment.durationMs > 0
                ? segment.durationMs / 1000
                : null,
          );
          // The last moment before the bytes are read, and the first one at
          // which a file the encoder finished late can be seen.
          await _refreshSegmentIdentity(id, segment);
          String? text;
          try {
            // Segment 0 of a live take may already have its text. Awaited
            // bounded, and only a non-empty answer is used; anything else
            // (empty, unusable session, timeout) runs the processor on the
            // WAV exactly as for a take that was never live.
            _LiveResult? liveUsed;
            if (segment.index == 0) {
              (text, liveUsed) = await _takeLiveText(id);
            }
            if (_cancelledProcessingIds.contains(id)) return;
            // Billed only once the capture is known to still exist and not to
            // be cancelled: a delete or cancel during the wait for the live
            // text must not leave a usage row for a take nobody keeps.
            if (liveUsed != null &&
                _recordings.any((Recording item) => item.id == id)) {
              _recordLiveUsage(liveUsed, segment.durationMs);
            }
            text ??= await processor.process(segment);
          } catch (exception) {
            if (_cancelledProcessingIds.contains(id)) return;
            failure = exception.toString();
            await _updateSegment(
              id,
              segment.index,
              (CaptureSegment current) =>
                  current.copyWith(error: exception.toString()),
            );
            _logSink.log(
              'Segment ${segment.index} failed: $exception',
              level: LogLevel.error,
              recordingId: id,
            );
          } finally {
            _endUsageJob();
          }
          if (_cancelledProcessingIds.contains(id)) return;
          if (text == null) continue;

          final String captured = text;
          await _update(
            id,
            (Recording item) {
              final List<CaptureSegment> updatedSegments = <CaptureSegment>[
                for (final CaptureSegment current in item.segments)
                  if (current.index == segment.index)
                    current.copyWith(text: captured, clearError: true)
                  else
                    current,
              ];
              return item.copyWith(
                segments: updatedSegments,
                // Ordinary captures accumulate because their aggregate may be
                // hand-edited. Merged captures carry explicit source-note
                // grouping, so rebuilding from that metadata is lossless.
                transcript: item.isMerged
                    ? _mergedTranscript(updatedSegments)
                    : appendSegmentText(item.transcript, captured),
              );
            },
          );
          _logSink.log(
            'Segment ${segment.index} processed · ${captured.length} characters',
            recordingId: id,
          );
        }

        if (_cancelledProcessingIds.contains(id)) return;

        if (failure != null) {
          await _update(
            id,
            (Recording item) =>
                item.copyWith(status: RecordingStatus.failed, error: failure),
          );
          return;
        }

        final int processed = _recordings.indexWhere(
          (Recording item) => item.id == id,
        );
        if (processed >= 0 && _recordings[processed].isMerged) {
          await _update(
            id,
            (Recording item) => item.copyWith(
              transcript: _mergedTranscript(item.segments),
            ),
          );
        }

        // Completed, not failed: the prefix transcript is real text and a retry
        // would only transcribe the same prefix again. The card and the focus
        // view show `error` whatever the status, so the cut is not silent.
        final int? truncated = _truncatedBatch.remove(id);
        final int? truncatedLive = _truncatedLive.remove(id);
        final int? gaps = _gapBatch.remove(id);
        final String? gapWarning = gaps == null
            ? null
            : '$_gapPrefix ($gaps) while recording; the audio may have gaps '
                  'and the transcript may be missing those stretches.';
        if (autoInstruction || recording.isMerged) _rewritePendingIds.add(id);
        await _update(id, (Recording item) {
          final String? warning = truncated != null
              ? '$_truncationPrefix$truncated s (disk write failed); '
                    'the transcript covers only the saved part.'
              : truncatedLive != null
              ? '$_truncationPrefix$truncatedLive s (disk write '
                    'failed); the transcript is complete but the audio '
                    'covers only the saved part.'
              : null;
          final String? combined = warning == null
              ? gapWarning
              : gapWarning == null
              ? warning
              : '$warning $gapWarning';
          return combined != null
              ? item.copyWith(
                  status: RecordingStatus.completed,
                  error: combined,
                )
              : item.copyWith(
                  status: RecordingStatus.completed,
                  clearError: !_isCaptureWarning(item.error),
                );
        });
        // Re-read *after* the write, never across it: `_update` awaits the
        // persist, and a delete landing in that window shrinks the list — an
        // index taken beforehand then points past the end. The same rule the
        // rest of this method follows, and the reason none of it uses
        // `firstWhere`.
        final int done = _recordings.indexWhere(
          (Recording item) => item.id == id,
        );
        if (done < 0 || _cancelledProcessingIds.contains(id)) return;
        final String transcript = _recordings[done].transcript ?? '';
        // Deliberately last: the item is already `completed` and persisted, so a
        // refusing clipboard cannot undo a successful capture.
        if (recording.type != CaptureType.text) {
          await _copyToClipboard(transcript, id);
        }
        if (_cancelledProcessingIds.contains(id)) return;
        // Straight after the raw copy, before enrichment: the instruction is
        // what the user is waiting to paste, and it replaces the raw text on
        // the clipboard as soon as it lands. Best-effort like everything
        // after the `completed` write.
        if (autoInstruction || recording.isMerged) {
          await _writeInstruction(id);
          _rewritePendingIds.remove(id);
          if (!_disposed) notifyListeners();
          if (_cancelledProcessingIds.contains(id)) return;
        }
        // Deliberately after the `completed` write as well: the item is already
        // durable, so a model outage, a malformed response or a kill in this
        // window costs a title, never a capture.
        _beginUsageJob(id, UsageStage.enrichment);
        try {
          await _enrich(id, transcript);
        } finally {
          _endUsageJob();
        }
        if (_cancelledProcessingIds.contains(id)) return;
        // Last of all, and after enrichment rather than before it, so the note
        // reaches the vault already named and classified. Mirroring first would
        // create a file called `…-recording-1432-…` and then have to live with
        // that name for good — see `MarkdownNoteVault` on why the name is never
        // changed again. It runs whether or not enrichment succeeded: an
        // install with no profile still wants its captures copied.
        await _mirrorToVault(id);
        // After everything the capture needs: a proposal is optional and
        // reviewed later, so it waits behind the title and the vault copy.
        if (autoCleanup && !_cancelledProcessingIds.contains(id)) {
          await _proposeCleanup(id);
        }
        // Last: a vector only feeds the RELATED section, and it is made from
        // the transcript as processing left it.
        if (!_cancelledProcessingIds.contains(id)) await _embed(id);
      } catch (exception) {
        if (_cancelledProcessingIds.contains(id)) {
          await _update(
            id,
            (Recording item) => item.copyWith(
              status: RecordingStatus.failed,
              error: 'Cancelled by user',
            ),
          );
        } else {
          await _update(
            id,
            (Recording item) => item.copyWith(
              status: RecordingStatus.failed,
              error: exception.toString(),
            ),
          );
          _logSink.log(
            'Processing failed: $exception',
            level: LogLevel.error,
            recordingId: id,
          );
        }
      }
    } finally {
      _rewritePendingIds.remove(id);
      _processingTickerTimer?.cancel();
      _processingTickerTimer = null;
      _processingStartTime = null;
      _cancelledProcessingIds.remove(id);
      releaseUsageScope();
      _processingId = null;
      if (!_disposed) notifyListeners();
    }
  }

  /// Forgets [id]'s pending live result and closes its session.
  void _dropLiveResult(String id) {
    final _LiveResult? pending = _liveResults.remove(id);
    if (pending != null) unawaited(pending.cancel());
  }

  /// The live text for [id], consumed once, or null to run the processor. The
  /// result is the take's pinned identity, handed back so the caller bills
  /// it after its own cancel checks.
  Future<(String?, _LiveResult?)> _takeLiveText(String id) async {
    // Left in the map while awaited, so a delete or a dispose during the wait
    // can still reach the session and close its socket.
    final _LiveResult? pending = _liveResults[id];
    if (pending == null) return (null, null);
    String? text;
    try {
      text = await pending.text.timeout(
        _liveResultTimeout,
        onTimeout: () {
          unawaited(pending.cancel());
          return null;
        },
      );
    } catch (_) {
      text = null;
    } finally {
      _liveResults.remove(id);
    }
    if (text == null || text.trim().isEmpty) {
      final int? saved = pending.truncatedSeconds;
      if (saved != null) _truncatedBatch[id] = saved;
      if (pending.audioErrors > 0) _gapBatch[id] = pending.audioErrors;
      _logSink.log(
        'No usable live transcript — transcribing the recording.',
        recordingId: id,
      );
      return (null, null);
    }
    final int? savedLive = pending.truncatedSeconds;
    if (savedLive != null) _truncatedLive[id] = savedLive;
    _logSink.log(
      'Live transcript used · ${text.length} characters.',
      recordingId: id,
    );
    return (text, pending);
  }

  /// One event for a live take whose text was used, inside the drain's open
  /// job so the sink files it under this capture and the transcription stage.
  /// Only the used-text path calls this: a fallback is billed by the batch
  /// HTTP class, so counting it here too would bill the audio twice. Best-effort
  /// like every sink call: the capture is already persisted and a throwing
  /// sink costs a cost row, never the take.
  void _recordLiveUsage(_LiveResult pending, int durationMs) {
    try {
      _usageSink.record(
        provider: pending.provider,
        model: pending.model,
        usage: MeasuredUsage(
          audioSeconds: durationMs > 0 ? durationMs / 1000 : null,
        ),
      );
    } catch (exception) {
      _logSink.log(
        'Live take cost not recorded: $exception',
        level: LogLevel.warn,
      );
    }
  }

  /// Which stage a capture's processor bills under. Derived from the item's
  /// type rather than asked of the processor, because `Processor` has no such
  /// question and adding one would widen a contract this design deliberately
  /// leaves alone.
  static UsageStage _stageFor(CaptureType type) => switch (type) {
    CaptureType.image => UsageStage.ocr,
    CaptureType.audioRecording ||
    CaptureType.audioUpload ||
    CaptureType.video ||
    CaptureType.text ||
    CaptureType.file => UsageStage.transcription,
  };

  /// Take the ambient usage scope, waiting for whoever holds it, and return the
  /// release. Call it from a `finally`; calling it twice is harmless.
  ///
  /// `UsageSink.beginJob`/`endJob` are ambient state — one open job at a time,
  /// or an event lands against whichever capture the *other* job named — so
  /// every path that opens one has to be serialized against every other. There
  /// are three: [_processOne] (the drain), [retryEnrichment] (the ENRICH
  /// button), and connection assessment. `_isDraining` covers only the first.
  ///
  /// A `Completer` chain rather than a flag, because a refusal here is a silent
  /// no-op on a control the user just pressed: whoever asks second waits and
  /// then runs, in the order they asked.
  ///
  /// **It cannot deadlock**, and the argument is that nothing held inside it
  /// ever asks for it. [_processOne] holds it across the processor, `_enrich`,
  /// the clipboard and the vault mirror; [retryEnrichment] across `_enrich` and
  /// the vault mirror. None of those call back into `_processOne`,
  /// `retryEnrichment` or `_drainProcessingQueue` — `_enqueueProcessing` only
  /// appends to a list and kicks the drain *unawaited*, so a capture taken
  /// while a job runs never blocks on the holder. All call sites release from
  /// a `finally`, so a throw cannot strand the chain either; a waiter that
  /// resumes after [dispose] checks `_disposed` and leaves.
  Future<void Function()> _acquireUsageScope() async {
    final Future<void>? ahead = _usageScope;
    final Completer<void> mine = Completer<void>();
    // Published before the await, which is what makes this a queue rather than
    // a check: whoever asks next chains onto `mine` instead of finding it free.
    _usageScope = mine.future;
    if (ahead != null) await ahead;
    return () {
      if (mine.isCompleted) return;
      // Only the tail clears the field. Clearing it unconditionally would hand
      // the scope to a third caller while the second is still waiting on us.
      if (identical(_usageScope, mine.future)) _usageScope = null;
      mine.complete();
    };
  }

  /// The sink is best-effort at this boundary too: a store that throws costs a
  /// cost row, never the capture the row was about.
  void _beginUsageJob(String id, UsageStage stage, {double? audioSeconds}) {
    try {
      _usageSink.beginJob(id, stage, fallbackAudioSeconds: audioSeconds);
    } catch (exception) {
      _logSink.log(
        'Cost scope failed to open: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
    }
  }

  void _endUsageJob() {
    try {
      _usageSink.endJob();
    } catch (_) {
      // Deliberately silent: the job is over either way.
    }
  }

  /// Pull a poster frame off a video so the queue can show what the clip is.
  ///
  /// Best-effort by construction, the same contract as [_enrich] and
  /// [_copyToClipboard]: it never touches `status`, it swallows every error
  /// into the log, and the poster it writes is a derived artifact the app is
  /// free to lose. Non-video items are a no-op, and so is a video that already
  /// has a poster still on disk — a retry must not re-shell ffmpeg for a frame
  /// that has not changed. A `thumbPath` whose file has since gone *does*
  /// re-extract: the path is only ever a claim that a frame was written.
  ///
  /// Takes an id rather than a [Recording] because both callers hold a snapshot
  /// the other one can invalidate, and the guards below are only worth anything
  /// when they read the item as it is now.
  Future<void> _extractPoster(String id) async {
    final int index = _recordings.indexWhere((Recording item) => item.id == id);
    if (index < 0) return;
    final Recording item = _recordings[index];
    // The video need not be segment 0 — a clip appended to an audio note is
    // still what the card has to show.
    final CaptureSegment? video = item.segments
        .where((CaptureSegment segment) => segment.type == CaptureType.video)
        .firstOrNull;
    if (video == null) return;

    final String? existing = item.thumbPath;
    if (existing != null && await File(existing).exists()) return;

    // Claimed synchronously, before the first await below, so this is a real
    // mutex between the drain loop and the startup backfill rather than a
    // narrower race onto the same `<id>.thumb.jpg`.
    if (!_postersInFlight.add(id)) return;
    try {
      final File destination = await _repository.createSourceFile(
        item.id,
        'thumb.jpg',
      );
      final File poster = await _videoPosterExtractor.extractPoster(
        File(video.filePath),
        destination,
      );
      if (_disposed) return;
      await _update(
        item.id,
        (Recording current) => current.copyWith(thumbPath: poster.path),
      );
      _logSink.log('Poster frame extracted.', recordingId: item.id);
    } catch (exception) {
      _logSink.log(
        'Poster extraction failed: $exception',
        level: LogLevel.warn,
        recordingId: item.id,
      );
    } finally {
      _postersInFlight.remove(id);
    }
  }

  /// Hand the item's source file to the platform's own player/viewer. Used for
  /// video and generic file attachments, which use the system viewer.
  ///
  /// Deliberately not gated on [CaptureType] here — the card decides what is
  /// openable, exactly as it does for [togglePlayback] — but a missing source
  /// is refused, because handing a dead path to `xdg-open` would either do
  /// nothing or raise someone else's error dialog.
  Future<void> openSource(String id) async {
    _error = null;
    try {
      final Recording recording = _recordings.firstWhere(
        (Recording item) => item.id == id,
      );
      if (!await File(recording.filePath).exists()) {
        throw FileSystemException(
          'Source file is missing.',
          recording.filePath,
        );
      }

      await _mediaOpener.open(recording.filePath);
      _logSink.log('Opened source externally.', recordingId: id);
      // The `_error = null` above only reaches the banner if something tells
      // the view to rebuild. `togglePlayback` gets that for free from the
      // `_playingId` notify; an external open has no state of its own, so
      // without this a failed open stays on screen after the retry that worked.
      notifyListeners();
    } catch (exception) {
      _error = exception.toString();
      _logSink.log(
        'Opening the source failed: $exception',
        level: LogLevel.error,
        recordingId: id,
      );
      notifyListeners();
    }
  }

  /// Hand freshly derived text to the clipboard so a clipboard manager records
  /// it as a history entry. The transcript call site skips text notes: their
  /// processor output is the body the user just typed, so nothing was derived
  /// worth handing back. A rewrite is always derived, so it is never skipped
  /// on the capture's type (#437).
  ///
  /// Swallows every error, on the same rule as logging — this runs after the
  /// item is already `completed` on disk and must never fail the pipeline.
  Future<void> _copyToClipboard(String text, String id) async {
    if (text.trim().isEmpty) return;
    try {
      await _clipboardSink.copy(text);
      _copiedIds.add(id);
      _logSink.log('Result copied to clipboard.', recordingId: id);
      if (!_disposed) notifyListeners();
    } catch (exception) {
      _logSink.log(
        'Clipboard copy failed: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
    }
  }

  /// Copy one capture into the vault, if there is a vault and there is text.
  ///
  /// Best-effort under the `ClipboardSink` contract, and for a stronger reason
  /// than the clipboard has: the copy is a *second* location, so failing to
  /// write it costs the user nothing they had before — while letting it throw
  /// into the pipeline would cost them the capture the mirror exists to
  /// protect. An unconfigured vault is not even attempted, so an install that
  /// mirrors nothing pays no log line per capture.
  Future<void> _mirrorToVault(String id) async {
    if (!_noteVault.isConfigured) return;
    final int index = _recordings.indexWhere((Recording item) => item.id == id);
    if (index < 0) return;
    final Recording item = _recordings[index];
    if ((item.transcript ?? '').trim().isEmpty) return;

    try {
      await _mirrorOne(item, analyze: true);
    } catch (exception) {
      _logSink.log(
        'Vault mirror failed: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
    }
  }

  /// The write itself. Throws, so [mirrorAll] can count a failure and
  /// [_mirrorToVault] can swallow one — the two callers disagree about what a
  /// failure is worth, and neither should have to infer it from a null.
  Future<VaultOutcome> _mirrorOne(Recording item, {bool analyze = false}) async {
    final VaultNote note = VaultNote(
      id: item.id,
      // The same resolved name the card and the router use, so a note in the
      // vault can never disagree with the row it came from.
      title: displayNameFor(item),
      body: item.transcript ?? '',
      capturedAt: item.createdAt,
      type: item.type,
      summary: item.summary,
      category: item.category,
      tags: item.tags,
      projectId: item.projectId,
      durationMs: item.durationMs,
      // Every segment, in order. A text segment attaches nothing — it is the
      // body printed above it, so attaching it puts the same words in the
      // vault twice.
      sourcePaths: <String>[
        for (final CaptureSegment segment in item.segments)
          if (segment.type != CaptureType.text) segment.filePath,
      ],
    );
    final VaultWrite write = await _noteVault.mirror(note);

    switch (write.outcome) {
      case VaultOutcome.created:
        _logSink.log('Mirrored to vault.', recordingId: item.id);
      case VaultOutcome.updated:
        _logSink.log('Vault note updated.', recordingId: item.id);
      case VaultOutcome.foreign:
        // The one outcome that looks like a failure and is the feature working:
        // say so, because a note that silently stops tracking its capture is
        // indistinguishable from a mirror that has quietly broken.
        _logSink.log(
          'Vault note left alone — it has been edited outside the app.',
          level: LogLevel.warn,
          recordingId: item.id,
        );
      case VaultOutcome.unchanged:
        break; // Nothing happened; a log line per pipeline tick would be noise.
    }
    final Directory? vault = _connectionVaultRoot?.call();
    if (analyze && vault != null && write.path != null) {
      _startConnectionAnalysis(item, note, vault, write.path!);
    }
    return write.outcome;
  }

  void _startConnectionAnalysis(
    Recording item, VaultNote note, Directory vault, String sourcePath,
  ) {
    if (!_analyzingConnections.add(item.id)) return;
    _connectionErrors.remove(item.id);
    if (!_disposed) notifyListeners();
    late final Future<void> job;
    job = () async {
      try {
        final EnrichmentContext context = await _resolveEnrichmentContext(item.id);
        final AgentArtifact artifact = await _connectionAnalyzer.analyze(
          vault: vault,
          note: note,
          sourcePath: sourcePath,
          reasoner: _UsageScopedConnectionReasoner(
            delegate: _connectionReasoner,
            acquire: _acquireUsageScope,
            begin: () => _beginUsageJob(item.id, UsageStage.enrichment),
            end: _endUsageJob,
          ),
          context: context,
          priority: item.priority,
          priorityReason: item.priorityReason,
        );
        if (_disposed || !_recordings.any((Recording row) => row.id == item.id)) {
          return;
        }
        await _update(
          item.id,
          (Recording current) => current.copyWith(
            artifacts: <AgentArtifact>[
              ...current.artifacts.where(
                (AgentArtifact old) => old.path != artifact.path,
              ),
              artifact,
            ],
          ),
        );
        _logSink.log('Connection analysis saved to vault.', recordingId: item.id);
      } catch (error) {
        _connectionErrors[item.id] = error.toString();
        _logSink.log(
          'Connection analysis failed: $error',
          level: LogLevel.warn,
          recordingId: item.id,
        );
      } finally {
        _analyzingConnections.remove(item.id);
        _connectionJobs.remove(job);
        if (!_disposed) notifyListeners();
      }
    }();
    _connectionJobs.add(job);
  }

  Future<void> retryConnectionAnalysis(String id) => _mirrorToVault(id);

  /// Ask the enrichment model to name and classify freshly derived text.
  ///
  /// Best-effort by construction: it runs after the item is `completed` on
  /// disk, it never touches `status`, and it swallows every error into the log
  /// — the same contract as [_copyToClipboard]. An unconfigured install throws
  /// `EnrichmentNotConfiguredException` here on every item, which is why that
  /// case is logged at `warn` rather than `error`.
  Future<void> _enrich(String id, String text) async {
    if (text.trim().isEmpty) return;
    // Resolved *before* the ANALYZING flag goes up, and that ordering is
    // load-bearing. Looking the context up can touch the filesystem — a
    // project's CLAUDE.md — and raising the flag first would put a scan line on
    // screen for an install whose enrichment is disabled, which is the one case
    // the disabled service takes care to fail without ever building a frame.
    final EnrichmentContext context = await _resolveEnrichmentContext(
      id,
      forEnrichment: true,
    );
    if (_disposed) return;
    // Marked before the call and cleared in `finally`, so the card's scan line
    // cannot outlive the request — including on the throwing paths below, which
    // are the common case until a profile is configured.
    // `add` is also the mutex. Two fast taps can both resolve context before a
    // frame disables the button; only the first is allowed to reach the model.
    if (!_enrichingIds.add(id)) return;
    if (!_disposed) notifyListeners();
    try {
      final EnrichmentResult result = await _enrichmentService.enrich(
        text,
        context: context,
      );
      if (_disposed) return;
      // Only a run that was shown a project list may judge the stamp: with no
      // list (none configured, or the context failed) the model had nothing
      // to choose from, so neither its answer nor its silence says anything.
      // An answer must be an id that was actually offered *and* still exists.
      final Set<String> offeredIds = <String>{
        for (final EnrichmentProjectOption o in context.normalized().projects)
          o.id,
      };
      final bool listOffered = offeredIds.isNotEmpty && result.projectAnswered;
      final String? answered = result.projectId;
      final String? chosenProject =
          answered != null &&
              offeredIds.contains(answered) &&
              _projectById?.call(answered) != null
          ? answered
          : null;
      final Set<SuggestedRouteKind> offeredRoutes = context
          .normalized()
          .routeKinds
          .toSet();
      ({Decision decision, bool applied, String? skipReason})? decided;
      // Mapped once, from the context already resolved: `_update` must do no
      // IO, and enrichment never imports the switchboard, so this is the seam.
      final PrioritiesNote? note = context.priorities;
      final ContextFacts contextFacts = note == null
          ? ContextFacts.none
          : ContextFacts(
              priorities: note.items,
              tier: note.tier,
              status: note.status,
            );
      await _update(
        id,
        (Recording item) => _withSwitchboard(
          item.copyWith(
            // User-editable fields are fill-only: a retry must not undo a manual
            // correction. Clearing a field asks enrichment to fill it again.
            title: (item.title ?? '').trim().isEmpty ? result.title : null,
            category: item.category ?? result.category,
            summary: result.summary,
            // Fill-only, like `category`: a rank the user set is theirs. The
            // reason travels with the rank it argues for, never alone.
            priority: item.priority ?? result.priority,
            priorityReason: item.priority == null ? result.priorityReason : null,
            // Which soul the rank was judged against. Only when this run is the
            // one supplying the rank — a kept rank keeps its own basis.
            priorityBasis: item.priority == null && result.priority != null
                ? context.profileBasis
                : null,
            // Fill-only, like `title` and `category`, now that a tag carries no
            // owner: with nothing marking which tags came from a model, a refresh
            // could only refresh *all* of them, and a re-run would keep
            // resurrecting tags the user had deleted. Clearing the list is how
            // you ask for a fresh set. Re-resolving `item` inside the update is
            // what makes an edit landing mid-request win over this.
            tags: item.tags.isEmpty ? RecordingTags.normalize(result.tags) : null,
            // Only a stamp nobody chose is the model's to move. An id that is no
            // longer in the list (deleted mid-request, or invented) clears it
            // rather than keeping a guess the model did not make. Stays auto so
            // a retry may refine it; any user edit flips that off.
            projectId: item.projectAuto && chosenProject != null
                ? chosenProject
                : null,
            clearProjectId:
                item.projectAuto &&
                listOffered &&
                chosenProject == null &&
                offeredIds.contains(item.projectId),
            // Overwritten whenever this run answered, kept otherwise: it is the
            // model's latest word, not a user-owned field.
            proposedAction: result.proposedActionAnswered
                ? result.proposedAction
                : null,
            proposedActionReason: result.proposedActionAnswered
                ? result.proposedActionReason
                : null,
            proposedActionConfidence: result.proposedActionAnswered
                ? result.proposedActionConfidence
                : null,
            // Due phrases resolve against when the capture was made, not when
            // this run happens; the user's done/dismissed answers survive.
            commitments: mergeCommitments(
              existing: item.commitments,
              extracted: result.commitments,
              anchor: item.createdAt,
            ),
          ),
          result,
          offeredRoutes,
          contextFacts,
          (decision, applied, skipReason) => decided = (
            decision: decision,
            applied: applied,
            skipReason: skipReason,
          ),
        ),
        // The reason this feature exists: `summary` has no editor and is
        // refreshed wholesale on every re-run, so without a record the previous
        // one is simply gone.
        source: RevisionSource.enrichment,
      );
      // Only after the persist, and never when it was refused: a log row for
      // a suggestion that never reached the index would describe nothing.
      if (decided != null && !_indexUnreadable) {
        unawaited(
          _logDecision(
            id,
            decided!.decision,
            decided!.applied,
            decided!.skipReason,
          ),
        );
      }
      // The context source is named in the log because it is otherwise
      // invisible: a title that improved after a CLAUDE.md was written is not
      // something the queue can show, and this is the only place that says
      // which file the model was actually given.
      final String? layers = context.sourceSummary;
      final String source = layers == null ? '' : ' \u00b7 context: $layers';
      final String projectNote = chosenProject == null
          ? ''
          : ' \u00b7 project: ${_projectById?.call(chosenProject)?.name}';
      _logSink.log(
        'Enriched \u00b7 ${result.category.name}$projectNote$source',
        recordingId: id,
      );
    } on EnrichmentNotConfiguredException {
      // Expected on every item until a profile is configured; not an error.
      _logSink.log(
        'Enrichment skipped \u2014 no profile configured.',
        level: LogLevel.warn,
        recordingId: id,
      );
    } catch (exception) {
      _logSink.log(
        'Enrichment failed: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
    } finally {
      _enrichingIds.remove(id);
      if (!_disposed) notifyListeners();
    }
  }

  /// Asks the [_capturePolicy] about [item], as enrichment left it, and writes
  /// its proposal into `suggestedRoute`; [onDecided] receives the decision for
  /// the log. Never throws: a policy that fails or decides nothing leaves
  /// [_withSuggestedRoute] to apply the model's own answer, as before.
  ///
  /// Written only while the suggestion is still the policy's to write: no route
  /// yet and no user dismissal. R90 (`none`, nothing matched) is logged only,
  /// so a projectless capture gains no new key and an earlier model suggestion
  /// is not erased.
  Recording _withSwitchboard(
    Recording item,
    EnrichmentResult result,
    Set<SuggestedRouteKind> offered,
    ContextFacts contextFacts,
    void Function(Decision decision, bool applied, String? skipReason)
    onDecided,
  ) {
    final Decision? decision;
    try {
      decision = _capturePolicy.decide(
        CaptureFacts(
          category: item.category,
          projectId: item.projectId,
          availableRouteKinds: availableRouteKinds(item),
          modelRoute: _offeredAnswer(result, offered),
          // This run's answer only; the stored value is history.
          proposedAction: result.proposedActionAnswered
              ? result.proposedAction
              : null,
          proposedActionConfidence: result.proposedActionAnswered
              ? result.proposedActionConfidence
              : null,
          offeredRouteKinds: offered.toList(),
          preferredAgent: handoffAgents(
            item,
          ).where((HandoffAgent a) => a.isDefault).firstOrNull?.id,
        ),
        contextFacts,
      );
    } catch (exception) {
      _logSink.log(
        'Capture policy failed: $exception',
        level: LogLevel.warn,
        recordingId: item.id,
      );
      return _withSuggestedRoute(item, result, offered);
    }
    if (decision == null) return _withSuggestedRoute(item, result, offered);

    final String? skipReason = item.routes.isNotEmpty
        ? 'routed'
        : item.suggestedRoute?.auto == false
        ? 'dismissed'
        : decision.ruleId == 'R90'
        ? 'none'
        : null;
    onDecided(decision, skipReason == null, skipReason);
    if (skipReason != null) return item;
    return item.copyWith(
      suggestedRoute: SuggestedRoute(
        kind: decision.kind,
        reason: decision.reason,
        ruleId: decision.ruleId,
        agent: decision.agent,
      ),
    );
  }

  /// The model's route answer, only when routes were offered and it named one
  /// of them (`none` always counts), as [_withSuggestedRoute] requires. A kind
  /// that became available after the offer was never the model's to choose.
  SuggestedRouteKind? _offeredAnswer(
    EnrichmentResult result,
    Set<SuggestedRouteKind> offered,
  ) {
    final SuggestedRouteKind? kind = result.routeKind;
    if (offered.isEmpty || !result.routeAnswered || kind == null) return null;
    return kind == SuggestedRouteKind.none || offered.contains(kind)
        ? kind
        : null;
  }

  /// Best-effort, like every sink: the decision is already persisted.
  Future<void> _logDecision(
    String id,
    Decision decision,
    bool applied,
    String? skipReason,
  ) async {
    try {
      await _decisionLog.append(
        at: DateTime.now(),
        captureId: id,
        decision: decision,
        applied: applied,
        skipReason: skipReason,
      );
    } catch (exception) {
      _logSink.log(
        'Decision log failed: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
    }
  }

  /// [record] carrying the Switchboard rule behind [item]'s suggestion, when
  /// the user accepted exactly what it proposed: an automatic suggestion with
  /// a rule, for the kind that was actually delivered.
  RouteRecord _stamped(Recording item, RouteRecord record) {
    final SuggestedRoute? suggestion = item.suggestedRoute;
    if (suggestion == null ||
        !suggestion.auto ||
        suggestion.ruleId == null ||
        suggestion.kind != _suggestedKindFor(record.kind)) {
      return record;
    }
    return record.withDecision(
      RouteDecision(ruleId: suggestion.ruleId!, reason: suggestion.reason),
    );
  }

  /// Applies the model's route answer to [item], already carrying this run's
  /// category and project, so the kind is validated for the item as it ends up
  /// rather than as it started.
  ///
  /// Written only when the model was offered routes, answered usably, the item
  /// has no route yet, and nothing user-owned is there to overwrite (a
  /// dismissal is `auto: false`). The kind must be both one that was offered
  /// and one the entry point would perform now; `none` is always allowed. An
  /// invented or unavailable kind stores nothing and leaves what was there.
  Recording _withSuggestedRoute(
    Recording item,
    EnrichmentResult result,
    Set<SuggestedRouteKind> offered,
  ) {
    final SuggestedRouteKind? kind = _offeredAnswer(result, offered);
    final SuggestedRoute? current = item.suggestedRoute;
    if (kind == null ||
        item.routes.isNotEmpty ||
        (current != null && !current.auto)) {
      return item;
    }
    if (kind != SuggestedRouteKind.none &&
        !availableRouteKinds(item).contains(kind)) {
      return item;
    }
    return item.copyWith(
      suggestedRoute: SuggestedRoute(kind: kind, reason: result.routeReason),
    );
  }

  /// Resolve the user profile and the item's project description.
  ///
  /// Swallows everything into the log under the `ClipboardSink` contract: a
  /// repository that has been moved, renamed or unmounted must cost a worse
  /// title, never the enrichment — and certainly never the capture.
  ///
  /// [forEnrichment] is true only for [_enrich]: it alone withholds an auto
  /// stamp's project context and offers the project list. Every other caller
  /// (clean-up, connection analysis, re-rank) gets the item's project context
  /// as it always did, and no list.
  Future<EnrichmentContext> _resolveEnrichmentContext(
    String id, {
    bool forEnrichment = false,
  }) async {
    final int index = _recordings.indexWhere((Recording item) => item.id == id);
    // An auto stamp is a guess, not a fact about the capture: its project's
    // CLAUDE.md would pull the model toward the default it is meant to
    // second-guess, so the model sees the project list and nothing else.
    final String? projectId =
        index < 0 || (forEnrichment && _recordings[index].projectAuto)
        ? null
        : _recordings[index].projectId;
    try {
      final EnrichmentContext context = await _enrichmentContextSource
          .contextFor(projectId);
      if (index < 0) return context;
      final Recording item = _recordings[index];
      if (!forEnrichment) {
        return context.withProjects(const <EnrichmentProjectOption>[]);
      }
      // A route is asked for only while it is still the model's to write: not
      // once the item is routed, nor over a dismissal the user made.
      final bool routeOpen =
          item.routes.isEmpty &&
          (item.suggestedRoute == null || item.suggestedRoute!.auto);
      // One request, so the kinds cannot wait for the reply to learn which
      // project it picks: offer the union across the current project and, for
      // a stamp the model may move, every project in the list. The answer is
      // checked again against the item as it ends up (`_withSuggestedRoute`).
      final Set<SuggestedRouteKind> kinds = <SuggestedRouteKind>{
        ...availableRouteKinds(item),
        if (item.projectAuto)
          for (final EnrichmentProjectOption option in context.projects)
            ...availableRouteKinds(item.copyWith(projectId: option.id)),
      };
      final EnrichmentContext withRoutes = context.withRouteKinds(
        routeOpen ? kinds.toList() : const <SuggestedRouteKind>[],
      );
      // A list is offered only to a stamp the model may still move: names and
      // descriptions go to the provider for nothing otherwise, since a
      // user-owned or legacy item discards the answer. The stamped project
      // goes first so the 50-project cap can never cut it off.
      if (!item.projectAuto) {
        return withRoutes.withProjects(const <EnrichmentProjectOption>[]);
      }
      final List<EnrichmentProjectOption> options = context.projects;
      return withRoutes.withProjects(<EnrichmentProjectOption>[
        ...options.where((EnrichmentProjectOption o) => o.id == item.projectId),
        ...options.where((EnrichmentProjectOption o) => o.id != item.projectId),
      ]);
    } catch (exception) {
      _logSink.log(
        'Enrichment context unavailable: $exception',
        level: LogLevel.warn,
        recordingId: id,
      );
      return EnrichmentContext.none;
    }
  }

  /// Diff the five user-meaningful fields and append what actually changed.
  ///
  /// Only these five: `status`, `error` and `thumbPath` are pipeline mechanics
  /// that already have the Logs tab, and recording them here would bury the two
  /// questions this feature exists to answer — *what did the model rename this
  /// to, and what did the transcript say before the re-run* — under a wall of
  /// `saved → transcribing → completed`.
  ///
  /// **A change out of an empty value is not recorded.** Filling a blank title
  /// or writing a transcript for the first time overwrites nothing, so there is
  /// nothing to preserve; the current value already lives in `recordings.json`.
  /// This is also what keeps the file small: the common case — every capture's
  /// first transcript — never reaches it, and only a re-run that genuinely
  /// replaces text pays for a copy.
  ///
  /// Best-effort on the [_copyToClipboard] contract: a failed history write is
  /// logged and swallowed, never allowed to fail the capture it describes.
  /// Whether anything the vault actually prints has changed.
  ///
  /// The same five fields the change history diffs, plus the project — status
  /// transitions and poster paths are pipeline mechanics that appear nowhere in
  /// a note, and mirroring on them would rewrite every file in the vault on
  /// every drain.
  static bool _mirrorsField(Recording before, Recording after) =>
      before.title != after.title ||
      before.category != after.category ||
      before.summary != after.summary ||
      before.transcript != after.transcript ||
      before.projectId != after.projectId ||
      !listEquals(before.tags, after.tags);

  /// Writes a closure for every capture that was already closed before the log
  /// existed.
  ///
  /// **Not optional, for the reason `mirrorAll()` is not.** Recording only new
  /// closures would leave an existing queue permanently outside the history:
  /// an install with a hundred captures already off the desk opens the panel on
  /// "Nothing closed yet" and a target of 1, which is a history starting at zero
  /// for someone whose work is all behind them. There is no way in short of
  /// re-closing everything by hand.
  ///
  /// **Each row is dated by its own `processedAt`, never by now.** The file's
  /// worth is that its timeline is true; stamping the sweep with the current
  /// time would pile a hundred closures onto one day and leave the pace
  /// meaningless for a fortnight afterwards. A row closed before that field
  /// existed is therefore **skipped and counted**, not invented — an
  /// append-only file must not be given a fact that never happened.
  ///
  /// The kind is read from where the capture actually went, so a backfilled
  /// history splits by destination exactly as a live one does.
  ///
  /// Idempotent through [CaptureHistory], so pressing it twice is free.
  Future<ClosureBackfill> backfillClosures() async {
    ClosureBackfill summary = const ClosureBackfill();

    // Snapshotted and sorted oldest-first: the drain can finish an item
    // mid-sweep, and appending in chronological order keeps the file readable
    // by eye — the same courtesy `revisions.jsonl` gets for free by being
    // written as changes happen.
    final List<Recording> closed =
        List<Recording>.of(
            _recordings,
          ).where((Recording item) => item.isProcessedByUser).toList()
          ..sort((Recording a, Recording b) {
            final DateTime? left = a.processedAt;
            final DateTime? right = b.processedAt;
            if (left == null || right == null) return 0;
            return left.compareTo(right);
          });

    for (final Recording item in closed) {
      if (_history.hasClosed(item.id)) {
        summary = summary.plus(alreadyKnown: 1);
        continue;
      }
      final DateTime? at = item.processedAt;
      if (at == null) {
        summary = summary.plus(undatable: 1);
        continue;
      }

      final String? projectId = item.projectId;
      final bool written = await _history.recordBackfilled(
        ClosureEvent(
          recordingId: item.id,
          at: at,
          kind: _closureKindFor(item),
          type: item.type,
          projectId: projectId,
          projectName: projectId == null
              ? null
              : _projectById?.call(projectId)?.name,
        ),
      );
      summary = written ? summary.plus(recorded: 1) : summary.plus(failed: 1);
      if (_disposed) break;
    }

    _logSink.log(
      'Closure backfill · ${summary.recorded} recorded, '
      '${summary.alreadyKnown} already known, ${summary.undatable} undatable, '
      '${summary.failed} failed',
    );
    return summary;
  }

  /// How a capture left the desk, read back from its delivery record.
  ///
  /// The last route wins: routing twice is two real deliveries, and the most
  /// recent one is what the capture's state reflects. No routes at all means it
  /// was ticked off by hand.
  static ClosureKind _closureKindFor(Recording item) {
    if (item.routes.isEmpty) return ClosureKind.review;
    return switch (item.routes.last.kind) {
      RouteKind.file => ClosureKind.route,
      // Both hand the capture to something that executes it, and the momentum
      // history counts *how it left the desk* rather than which wire carried
      // it — a separate kind here would split one habit across two bars.
      RouteKind.agent ||
      RouteKind.command ||
      RouteKind.assistant ||
      RouteKind.hermes => ClosureKind.handoff,
      RouteKind.external => ClosureKind.agent,
    };
  }

  /// Populates the session's closed-id set from the log.
  ///
  /// Called by the shell after `initialize`, never from inside it — the rule
  /// `recoverOrphans` follows, and for the same reason: it is IO that an
  /// in-memory repository fake cannot stand in for, and running it from
  /// `initialize` would make every widget test reach the developer's real disk.
  Future<void> loadClosures() => _history.loadClosures();

  /// Attach an already-written, already-verified file to an existing capture.
  ///
  /// **The one rule this path adds to the capture lifecycle:** the parent row
  /// is not touched until the fragment's file has been verified, so a failed
  /// append leaves the capture byte for byte as it was. Everything after that
  /// is the familiar order — persist, then enqueue.
  Future<void> _attachSegment(String parentId, CaptureSegment segment) async {
    final int index = _recordings.indexWhere(
      (Recording item) => item.id == parentId,
    );
    if (index < 0) {
      // The capture was deleted while the fragment was being captured. There
      // is nothing to attach to, and inventing a row would file the fragment
      // somewhere the user never asked for.
      throw StateError('The capture this fragment belongs to is gone.');
    }

    await _update(
      parentId,
      (Recording item) => item.copyWith(
        segments: <CaptureSegment>[...item.segments, segment],
        // Back on the desk: the text that may already have been routed is now
        // incomplete, so the decision to send it again belongs to the user.
        // `routes` is deliberately untouched — the delivery happened.
        isProcessedByUser: false,
        clearProcessedAt: true,
      ),
      // The append is the user's action, not the pipeline's. No tracked field
      // changes here today, so nothing is recorded either way — the
      // attribution is stated so it stays right if `segments` ever becomes
      // one of the fields the history diffs.
      source: RevisionSource.user,
    );
    _logSink.log(
      'Fragment ${segment.index} added · ${segment.type.name} · '
      '${segment.sizeBytes} B',
      recordingId: parentId,
    );
    unawaited(_computeContentHash(parentId, segmentIndex: segment.index));
    await _enqueueAfterPersist(parentId);
  }

  Future<void> _bindDraftAudio(String id) async {
    try {
      await captureDraft?.bindAudio(id);
    } catch (_) {}
  }

  /// Turn the draft into further segments of [parentId], in the draft's
  /// order, with **one** index write and no enqueue — the caller enqueues
  /// once, so the drain sees the whole capture. The text field counts too: a
  /// line typed but never added is still something the user meant to keep.
  ///
  /// Never throws. An item that cannot be copied in is logged and stays in
  /// the draft; one that made it is removed from the draft only after the
  /// segments are persisted. [skip] names items the caller already used.
  Future<void> _attachDraft(String parentId, {Set<String> skip = const <String>{}}) async {
    final CaptureDraftController? draft = captureDraft;
    if (draft == null) return;
    try {
      await draft.commitPendingText();
      final List<CaptureDraftItem> items = <CaptureDraftItem>[
        for (final CaptureDraftItem item in draft.items)
          if (!skip.contains(item.id)) item,
      ];
      final Set<String> used = <String>{...skip};
      final List<CaptureSegment> added = <CaptureSegment>[];
      int? next = _nextSegmentIndexFor(parentId);
      if (next == null) return;
      for (final CaptureDraftItem item in items) {
        try {
          added.add(await _segmentFromDraftItem(parentId, next!, item));
          used.add(item.id);
          next++;
        } catch (exception) {
          _logSink.log(
            'Draft item not attached, kept in the draft: $exception',
            level: LogLevel.warn,
            recordingId: parentId,
          );
        }
      }
      if (added.isNotEmpty) {
        await _update(
          parentId,
          (Recording item) => item.copyWith(
            segments: <CaptureSegment>[...item.segments, ...added],
          ),
          source: RevisionSource.user,
        );
        for (final CaptureSegment segment in added) {
          unawaited(_computeContentHash(parentId, segmentIndex: segment.index));
        }
        _logSink.log(
          '${added.length} draft item(s) attached',
          recordingId: parentId,
        );
      }
      await draft.removeItems(used);
      if (draft.items.isEmpty) await draft.bindAudio(null);
    } catch (exception) {
      _logSink.log(
        'Draft not attached, kept for later: $exception',
        level: LogLevel.warn,
        recordingId: parentId,
      );
    }
  }

  /// Copy one draft item in as segment [index] of [parentId], verified.
  Future<CaptureSegment> _segmentFromDraftItem(
    String parentId,
    int index,
    CaptureDraftItem item,
  ) async {
    if (item.kind == CaptureDraftItemKind.file) {
      return _importer.importSegment(
        parentId: parentId,
        index: index,
        type: item.type ?? CaptureType.file,
        source: File(item.filePath!),
        mimeType: item.mimeType,
        createdAt: item.createdAt,
      );
    }
    final File fragment = await _repository.createSegmentFile(
      parentId,
      index,
      'txt',
    );
    await fragment.writeAsString(item.text!, flush: true);
    final int bytes = await fragment.exists() ? await fragment.length() : 0;
    if (bytes == 0) {
      throw FileSystemException(
        'Draft note was not persisted correctly.',
        fragment.path,
      );
    }
    return CaptureSegment(
      index: index,
      filePath: fragment.path,
      type: CaptureType.text,
      sourceMimeType: 'text/plain',
      createdAt: item.createdAt,
      sizeBytes: bytes,
    );
  }

  /// SAVE for a draft with no recording running — the queue's DRAFT banner.
  ///
  /// When the draft was gathered beside a take the app did not get to save,
  /// and `recoverOrphans` has since re-adopted that audio under the same id,
  /// the draft joins it: the re-enqueue reruns the tail with the full text.
  /// Otherwise the first item becomes a new capture and the rest its further
  /// segments. Same order as every capture path: verify, persist, then
  /// enqueue once. Returns whether anything was saved.
  Future<bool> saveDraft() async {
    final CaptureDraftController? draft = captureDraft;
    if (draft == null) return false;
    if (!_initialized || _indexUnreadable || _isRecording || _isBusy) {
      return false;
    }
    await draft.commitPendingText();
    if (draft.items.isEmpty) return false;
    _isBusy = true;
    _error = null;
    notifyListeners();
    try {
      final String? audioId = draft.draft.audioId;
      if (audioId != null && _nextSegmentIndexFor(audioId) != null) {
        await _attachDraft(audioId);
        await _update(
          audioId,
          (Recording item) => item.copyWith(
            isProcessedByUser: false,
            clearProcessedAt: true,
          ),
          source: RevisionSource.user,
        );
        await _enqueueAfterPersist(audioId);
        return true;
      }

      final CaptureDraftItem first = draft.items.first;
      final String id = const Uuid().v4();
      final Recording saved;
      if (first.kind == CaptureDraftItemKind.file) {
        final Recording imported = await _importer.importFile(
          id: id,
          type: first.type ?? CaptureType.file,
          source: File(first.filePath!),
          mimeType: first.mimeType,
          createdAt: DateTime.now(),
        );
        saved = imported.copyWith(
          projectId: activeProjectId,
          projectAuto: activeProjectId != null,
        );
      } else {
        final File file = await _repository.createSourceFile(id, 'txt');
        await file.writeAsString(first.text!, flush: true);
        final int sizeBytes = await file.exists() ? await file.length() : 0;
        if (sizeBytes == 0) {
          throw FileSystemException(
            'Note file was not persisted correctly.',
            file.path,
          );
        }
        saved = Recording(
          id: id,
          filePath: file.path,
          createdAt: DateTime.now(),
          durationMs: 0,
          sizeBytes: sizeBytes,
          status: RecordingStatus.saved,
          type: CaptureType.text,
          sourceMimeType: 'text/plain',
          projectId: activeProjectId,
          projectAuto: activeProjectId != null,
        );
      }
      _recordings = <Recording>[saved, ..._recordings];
      await _persistAll();
      unawaited(_computeContentHash(saved.id));
      unawaited(_gamificationController?.onCaptureCreated(_recordings.length));
      _logSink.log('Draft saved as a capture', recordingId: saved.id);
      _addedCapture.value = (seq: ++_addedCaptureSeq, id: saved.id);
      await _attachDraft(saved.id, skip: <String>{first.id});
      await _enqueueAfterPersist(saved.id);
      return true;
    } catch (exception) {
      _error = exception.toString();
      _logSink.log('Failed to save draft: $exception', level: LogLevel.error);
      return false;
    } finally {
      _isBusy = false;
      notifyListeners();
    }
  }

  /// The index the next fragment of [parentId] should take, or null when that
  /// capture is gone.
  int? _nextSegmentIndexFor(String parentId) {
    final int index = _recordings.indexWhere(
      (Recording item) => item.id == parentId,
    );
    return index < 0 ? null : _recordings[index].nextSegmentIndex;
  }

  /// Rewrite one segment of one capture, through the same funnel every other
  /// mutation uses — which is what keeps the change history impossible to
  /// bypass by adding a new setter.
  Future<void> _updateSegment(
    String id,
    int index,
    CaptureSegment Function(CaptureSegment) transform,
  ) {
    return _update(
      id,
      (Recording item) => item.copyWith(
        segments: <CaptureSegment>[
          for (final CaptureSegment segment in item.segments)
            if (segment.index == index) transform(segment) else segment,
        ],
      ),
    );
  }

  Future<void> _update(
    String id,
    Recording Function(Recording) transform, {
    RevisionSource source = RevisionSource.processor,
    ClosureKind closure = ClosureKind.review,
    bool requireWritable = false,
  }) async {
    // Captured before the map so the diff below compares the same item across
    // the transform. Every mutation in this class funnels through here, which
    // is what makes the history impossible to bypass by adding a new setter.
    final int index = _recordings.indexWhere((Recording item) => item.id == id);
    // Updating an id that is no longer in the list is a no-op, not a write. The
    // case is real: a job can be deleted while it is running, and persisting an
    // unchanged list here would cost a disk write per pipeline step of an item
    // nobody is waiting for.
    if (index < 0) return;
    final Recording before = _recordings[index];
    final List<Recording> beforeUpdate = _recordings;

    _recordings = _recordings
        .map((Recording item) => item.id == id ? transform(item) : item)
        .toList();

    // Persist even after dispose: the drain can be mid-job when the shell tears
    // the page down, and the status it just computed still belongs on disk.
    try {
      await _persistAll(requireWritable: requireWritable);
    } catch (_) {
      // A failed write is not a completed mutation. Restore the in-memory
      // snapshot so a rebuild cannot show state that never reached disk.
      _recordings = beforeUpdate;
      rethrow;
    }

    // Deliberately *after* the persist, never before. `_persistAll` can refuse
    // (an unreadable index) or throw (a full disk), and a history entry for a
    // change that never reached `recordings.json` would describe a state no
    // file ever held. Recording it here means the history can only ever lag the
    // index, never lead it.
    await _history.recordRevisions(before, _recordings[index], source);
    if (await _history.recordClosure(before, _recordings[index], closure)) {
      // Raised from the funnel rather than from the three call sites that can
      // close a capture — see [CaptureHistory] for the bug that came of doing
      // it the other way. Cosmetic by construction, so it is never awaited.
      unawaited(
        _gamificationController?.onCaptureDone(
          _recordings.where((Recording item) => item.isProcessedByUser).length,
        ),
      );
    }
    // A hand edit is the one change that reaches the vault from here. The
    // processing and enrichment paths mirror explicitly at their own tails
    // (see `_processOne`), and doing it from this funnel as well would write
    // the same note two or three times per capture — every one of those writes
    // landing as a file event in whatever is watching the vault.
    if (source == RevisionSource.user &&
        _mirrorsField(before, _recordings[index])) {
      await _mirrorToVault(id);
    }
    if (source == RevisionSource.user) _scheduleEditSync();
    // Notifying does not. `_processOne` awaits a processor, so dispose can land
    // inside that gap; a disposed ChangeNotifier throws from notifyListeners,
    // and the drain runs unawaited, so the error would surface as an unhandled
    // async exception with the queue left mid-flight.
    if (!_disposed) notifyListeners();
  }

  /// Serialized write of the whole index. `RecordingsRepository.saveAll` writes
  /// a single shared `.tmp` file, so two concurrent calls would corrupt it — and
  /// with processing now off the `_isBusy` lock, a capture/retry save can race a
  /// drain save. Wait for any in-flight write, then persist the latest state.
  ///
  /// [expectShrink] announces a deliberate deletion to the repository's
  /// shrinking-index guard. Set *after* the wait below, so an older, longer
  /// list finishing its write cannot reset the expectation we just declared.
  ///
  /// [requireWritable] (the agent path only) turns the silent refusal into a
  /// [StateError], checked again after the wait, so the caller's rollback runs
  /// and nobody reports an apply that never landed.
  Future<void> _persistAll({
    bool expectShrink = false,
    bool requireWritable = false,
  }) async {
    // The one place a refusal is worth more than a write. Every mutation in
    // this class funnels through here, so this single guard is what makes the
    // "unreadable index is never overwritten" promise unbypassable.
    if (_indexUnreadable) {
      if (requireWritable) _requireWritable();
      _logSink.log(
        'Write refused — the recordings index could not be read; '
        'existing history is left untouched.',
        level: LogLevel.error,
      );
      return;
    }
    while (_saveInFlight != null) {
      try {
        await _saveInFlight;
      } catch (_) {
        // The owner of the failed mutation rolls back only its own change.
        // A later writer must still get a turn to persist newer queue state.
      }
    }
    if (requireWritable) _requireWritable();
    if (expectShrink) _repository.expectRowCount(_recordings.length);
    final Future<void> mine = _repository.saveAll(_recordings);
    _saveInFlight = mine;
    try {
      await mine;
    } finally {
      if (identical(_saveInFlight, mine)) _saveInFlight = null;
    }
  }

  @override
  void dispose() {
    _disposed = true; // lets an in-flight drain loop exit at the next boundary
    _timer?.cancel();
    _editSyncTimer?.cancel();
    _dispatcherPollTimer?.cancel();
    _processingTickerTimer?.cancel();
    _processingTickerTimer = null;
    unawaited(_amplitudeSub?.cancel());
    _elapsedTicker.dispose();
    _processingTicker.dispose();
    _addedCapture.dispose();
    _levelTicker.dispose();
    final _LiveTake? liveTake = _liveTake;
    _liveTake = null;
    // Synchronously: `_abandonLiveTake` cancels this after awaiting the audio
    // stream's teardown, and an update landing in that gap would hit the
    // notifier disposed on the next line.
    unawaited(liveTake?.updatesSub?.cancel());
    if (liveTake != null) unawaited(_abandonLiveTake(liveTake));
    for (final _LiveResult pending in _liveResults.values) {
      unawaited(pending.cancel());
    }
    _liveResults.clear();
    _liveTicker.dispose();
    _playerCompleteSub?.cancel();
    _playerPositionSub?.cancel();
    _playerDurationSub?.cancel();
    _player.dispose();
    if (_isRecording && Platform.isLinux) {
      // Also queue resume when pause is still in flight: record serialises its
      // native calls, so disposal must follow that resume rather than pause.
      unawaited(
        _resumeLinuxRecorder()
            .then((_) => _recorder.dispose())
            .catchError((Object exception) {
              _logSink.log(
                'Could not dispose recorder: $exception',
                level: LogLevel.warn,
              );
            }),
      );
    } else {
      _recorder.dispose();
    }
    // A controller disposed mid-capture — a hot restart, the activity being
    // torn down — leaves the service running with no one to stop it, and the
    // notification outlives the app that posted it.
    if (_isRecording) _endCaptureSession();
    super.dispose();
  }
}

/// A finished take's pending live text, with the session that will produce it
/// so that dropping the result can also close the socket.
class _LiveResult {
  _LiveResult(
    this.truncatedSeconds,
    this.session,
    this.provider,
    this.model,
    this.text, {
    this.audioErrors = 0,
  });

  /// Errors the PCM stream reported during the take.
  final int audioErrors;

  /// Seconds saved when the WAV write failed; null for a complete file.
  final int? truncatedSeconds;
  final LiveTranscriptionSession session;

  /// Identity of the live service that heard the take, pinned at its start.
  final String provider;
  final String model;
  final Future<String?> text;

  Future<void> cancel() async {
    try {
      await session.cancel();
    } catch (_) {}
  }
}

/// Everything one live take owns. A new instance per take, so a late callback
/// from a finished take can only ever touch its own state.
class _LiveTake {
  _LiveTake({
    required this.session,
    required this.writer,
    required this.file,
    required this.sampleRate,
    required this.provider,
    required this.model,
  });

  final int sampleRate;
  final String provider;
  final String model;

  final LiveTranscriptionSession session;
  final WavStreamWriter writer;
  final File file;
  final Completer<void> audioDone = Completer<void>();
  StreamSubscription<Uint8List>? audioSub;
  StreamSubscription<LiveTranscript>? updatesSub;
  bool writeFailureLogged = false;
  bool sessionFailureLogged = false;
  bool deathLogged = false;

  /// Errors on the PCM stream; each may have cost the WAV a chunk.
  int audioErrors = 0;

  /// The session was finished or cancelled by whoever took it from here.
  bool handedOff = false;
}

class _UsageScopedConnectionReasoner implements ConnectionReasoner {
  const _UsageScopedConnectionReasoner({
    required this.delegate,
    required this.acquire,
    required this.begin,
    required this.end,
  });

  final ConnectionReasoner delegate;
  final Future<void Function()> Function() acquire;
  final void Function() begin;
  final void Function() end;

  @override
  Future<ConnectionAdvice> assess({
    required String title,
    required String text,
    required List<ConnectionCandidate> candidates,
    required EnrichmentContext context,
    CapturePriority? priority,
    String? priorityReason,
  }) async {
    final void Function() release = await acquire();
    try {
      begin();
      return await delegate.assess(
        title: title,
        text: text,
        candidates: candidates,
        context: context,
        priority: priority,
        priorityReason: priorityReason,
      );
    } finally {
      end();
      release();
    }
  }
}

/// Capture date of a file brought in from outside: its modification time, or
/// now when that cannot be read or lies in the future (a wrong clock).
Future<DateTime> _captureTimeOf(File source) async {
  final DateTime now = DateTime.now();
  try {
    final DateTime modified = await source.lastModified();
    return modified.isAfter(now.add(const Duration(minutes: 1)))
        ? now
        : modified;
  } catch (_) {
    return now;
  }
}
