import 'dart:async';
import 'dart:io';

// `setEquals` lives in foundation and is NOT among the handful of symbols
// material re-exports from it.
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../app/ui_kit.dart';
import '../../../core/database/app_database.dart';
import '../../../core/security/owner_only_file.dart';
import '../../calls/data/http_call_chat_service.dart';
import '../../calls/data/http_web_search_service.dart';
import '../../calls/data/local_calls_repository.dart';
import '../../calls/data/sqlite_call_chat_repository.dart';
import '../../calls/domain/call_chat_repository.dart';
import '../../calls/presentation/calls_controller.dart';
import '../../calls/presentation/calls_tab.dart';
import '../../auth/domain/auth_gateway.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../backup/data/file_picker_archive_location.dart';
import '../../backup/data/zip_capture_archive.dart';
import '../../backup/domain/capture_archive.dart';
import '../../backup/presentation/backup_coordinator.dart';
import '../../command/data/system_outcome_review.dart';
import '../../clipboard/data/clipboard_repository.dart';
import '../../clipboard/data/clipboard_capture_reader.dart';
import '../../clipboard/data/xdotool_auto_paste.dart';
import '../../clipboard/domain/auto_paste.dart';
import '../../clipboard/domain/clipboard_watcher_service.dart';
import '../../clipboard/presentation/clipboard_history_sheet.dart';
import '../../clipboard/presentation/clipboard_tab.dart';
import '../../costs/data/litellm_price_service.dart';
import '../../costs/data/recording_usage_sink.dart';
import '../../costs/data/usage_repository.dart';
import '../../costs/domain/model_price.dart';
import '../../costs/domain/price_book.dart';
import '../../costs/domain/usage_event.dart';
import '../../costs/domain/usage_model_keys.dart';
import '../../connections/data/file_triage_log.dart';
import '../../connections/data/http_daily_connections_service.dart';
import '../../connections/data/http_daily_triage_service.dart';
import '../../connections/presentation/daily_triage_controller.dart';
import '../../connections/presentation/daily_triage_dialog.dart';
import '../../switchboard/data/file_decision_log.dart';
import '../../switchboard/data/rule_table_capture_policy.dart';
import '../../enrichment/domain/transcript_cleaner.dart';
import '../../enrichment/domain/instruction_writer.dart';
import '../../enrichment/data/composed_enrichment_context_source.dart';
import '../domain/connection_reasoner.dart';
import '../domain/upload_grouping.dart';
import '../../logs/data/log_store.dart';
import '../../logs/domain/log_event.dart';
import '../../logs/presentation/logs_tab.dart';
import '../../processing/data/native_media_processor.dart';
import '../../processing/data/video_audio_extractor.dart';
import '../../processing/data/video_poster_extractor.dart';
import '../../projects/data/terminal_launcher.dart';
import '../../projects/data/hybrid_agent_session_launcher.dart';
import '../../projects/data/native_agent_jobs.dart';
import '../../projects/data/herdr_agent_session_launcher.dart';
import '../../projects/data/zellij_agent_session_launcher.dart';
import '../../projects/data/projects_repository.dart';
import '../../projects/domain/agent_session_launcher.dart';
import '../../projects/domain/project.dart';
import '../../settings/data/aes_gcm_token_cipher.dart';
import '../../settings/data/file_master_key_store.dart';
import '../../settings/data/migrating_master_key_store.dart';
import '../../settings/data/secure_storage_master_key_store.dart';
import '../../settings/data/settings_repository.dart';
import '../../settings/domain/animation_speed.dart';
import '../../settings/domain/app_settings.dart';
import '../../settings/domain/app_theme_mode.dart';
import '../../settings/domain/provider_profile.dart';
import '../../settings/domain/session_host.dart';
import '../../projects/presentation/projects_controller.dart';
import '../../projects/presentation/projects_tab.dart';
import '../../settings/presentation/config_tab.dart';
import '../../settings/presentation/models_tab.dart';
import '../../settings/presentation/settings_controller.dart';
import '../../sync/data/e2ee_service.dart';
import '../../sync/presentation/sync_binding_controller.dart';
import '../../shortcuts/data/linux_hotkey_registrar.dart';
import '../../shortcuts/data/system_hotkey_registrar.dart';
import '../../shortcuts/data/system_window_presenter.dart';
import '../../shortcuts/data/wayland_hotkey_registrar.dart';
import '../../shortcuts/domain/hotkey_registrar.dart';
import '../../shortcuts/domain/shortcut_action.dart';
import '../../shortcuts/domain/shortcut_link_source.dart';
import '../../shortcuts/domain/window_presenter.dart';
import '../../shortcuts/presentation/quick_capture_flow.dart';
import '../../shortcuts/presentation/quick_capture_panel.dart';
import '../../shortcuts/presentation/shortcut_link_dispatcher.dart';
import '../../shortcuts/presentation/shortcuts_coordinator.dart';
import '../../timer/data/asset_alarm_player.dart';
import '../../momentum/data/file_closure_log.dart';
import '../../momentum/data/notifying_closure_log.dart';
import '../../momentum/domain/closure_event.dart';
import '../../momentum/presentation/momentum_controller.dart';
import '../../timer/data/file_focus_session_log.dart';
import '../../timer/domain/focus_session.dart';
import '../../timer/presentation/focus_timer_controller.dart';
import '../../timer/presentation/timer_tab.dart';
import '../../work_dashboard/presentation/work_dashboard_tab.dart';
import '../../transcription/domain/live_transcription.dart';
import '../../transcription/data/audio_splitter.dart';
import '../../transcription/data/chunked_transcription_service.dart';
import '../../transcription/data/audio_decoder.dart';
import '../../transcription/data/transcription_service.dart';
import '../../transcription/data/whisper_ffi_engine.dart';
import '../../transcription/domain/transcription_limits.dart';
import '../../gamification/presentation/celebration_overlay.dart';
import '../../gamification/presentation/gamification_controller.dart';
import '../../clipboard/data/sqlite_clipboard_repository.dart';
import '../data/sqlite_embedding_store.dart';
import '../data/foreground_capture_session.dart';
import '../data/decision_drainer.dart';
import '../data/inbox_drainer.dart';
import '../data/media_picker.dart';
import '../data/markdown_note_vault.dart';
import '../domain/capture_session.dart';
import '../domain/camera_capture.dart';
import '../domain/screenshot_taker.dart';
import '../data/plugin_capture_sender.dart';
import '../data/project_agent_handoff.dart';
import '../../projects/data/executable_resolver.dart';
import '../../projects/data/process_runner.dart';
import '../data/command_router.dart';
import '../data/hermes_cli_status_client.dart';
import '../data/hermes_router.dart';
import '../data/project_inbox_router.dart';
import '../domain/capture_router.dart';
import '../domain/hermes_status_client.dart';
import '../data/recordings_repository.dart';
import '../data/android_camera_capture.dart';
import '../data/linux_camera_capture.dart';
import '../data/system_screenshot_taker.dart';
import '../data/system_clipboard_sink.dart';
import '../data/revisions_repository.dart';
import '../data/system_media_opener.dart';
import '../domain/agent_handoff.dart';
import '../domain/capture_type.dart';
import '../domain/recording.dart';
import '../../sync/domain/media_sync.dart';
import '../../sync/domain/sync_transport.dart';
import 'capture_dock.dart';
import 'capture_focus_view.dart';
import 'capture_nav_bar.dart';
import 'nav_rail.dart';
import 'paste_capture_shortcut.dart';
import 'queue_tab.dart';
import 'capture_draft_controller.dart';
import 'capture_draft_panel.dart';
import '../data/capture_draft_store.dart';
import 'recording_view.dart';
import 'recordings_controller.dart';
import 'text_note_sheet.dart';

/// Shell for the six navigation tabs. Owns the controllers and keeps the
/// recordings controller in sync with settings; every tab body lives in its own
/// file.
class RecordingsPage extends StatefulWidget {
  const RecordingsPage({
    super.key,
    this.themeMode,
    this.textScale,
    this.animationSpeed,
    this.authController,
    this.authGateway,
    this.syncTransportResolver,
    this.mediaStoreResolver,
    this.e2eeService,
    this.launchArguments = const <String>[],
    this.shortcutLinkSource = const NoopShortcutLinkSource(),
    this.syncBinding,
    this.decisionPollInterval = const Duration(seconds: 30),
    this.dispatcherSyncInterval = const Duration(minutes: 2),
  });

  /// How often a desktop build drains `decisions/`; null turns the timer off.
  /// Injectable so a widget test on a Linux host does not leave a periodic
  /// timer pending.
  final Duration? decisionPollInterval;

  /// How often the dispatcher device pulls the cloud and resumes unfinished
  /// captures; null turns the timer off. Only runs where `dispatcherDevice` is
  /// on and the platform is a desktop.
  final Duration? dispatcherSyncInterval;

  /// Where the shell publishes the persisted theme so `AugustyniakCaptureApp`,
  /// which sits *above* this page, can read it. Write-only from here.
  ///
  /// Null in the widget suite: a test pumps this page under its own
  /// `MaterialApp` with no theme host above it, and the palette it paints in is
  /// then whatever that test set up.
  final ValueNotifier<AppThemeMode>? themeMode;

  /// Where the shell publishes the persisted text and font scale so
  /// `AugustyniakCaptureApp` can apply it to `MediaQuery.textScaler`.
  final ValueNotifier<double>? textScale;

  /// Where the shell publishes the processing-scene speed, applied above the
  /// navigator so pushed routes see it too.
  final ValueNotifier<AnimationSpeed>? animationSpeed;

  final AuthController? authController;

  /// The same gateway `authController` wraps, held separately because the
  /// controller only exposes the identity *stream* — the recordings
  /// controller needs `currentIdentity` synchronously to decide whether a
  /// SYNC NOW press should include Supabase.
  final AuthGateway? authGateway;

  /// A resolver, never a snapshot — the seam shape every runtime-swappable
  /// dependency in this app follows. Null whenever Supabase was not
  /// initialised, which leaves Supabase sync off.
  final SyncTransport Function(String ownerId, LogSink log)?
      syncTransportResolver;

  /// Supabase Storage for capture media; null under the same condition as
  /// [syncTransportResolver].
  final MediaObjectStore Function(String ownerId)? mediaStoreResolver;

  /// The key holder behind both resolvers, passed down only so the Queue's
  /// sync status can say whether rows left sealed or in plaintext. Null
  /// under the same condition as [syncTransportResolver].
  final E2eeService? e2eeService;

  /// The process arguments. A shortcut URL among them is a cold start from the
  /// desktop's own keybinding, and runs once `_bootstrap()` has loaded.
  final List<String> launchArguments;

  /// Shortcut URLs (`ai.augustyniak.capture://shortcut/<action>`) forwarded to
  /// the running instance — how GNOME Wayland, where no app may grab a key,
  /// reaches the same `ShortcutsCoordinator.handle` a hotkey does.
  final ShortcutLinkSource shortcutLinkSource;

  /// Which account this device's library belongs to (#206): its gate runs
  /// before every Supabase run, and the Account card shows and changes it.
  /// Null under the same condition as [syncTransportResolver].
  final SyncBindingController? syncBinding;

  @override
  State<RecordingsPage> createState() => _RecordingsPageState();
}

/// Presents a hotkey-started recording above the Navigator without changing
/// its route stack.
///
/// The shell's ordinary recording layer lives inside its home route. A modal
/// sheet or compact detail route therefore paints above it. Inserting this
/// entry into the root overlay keeps those routes alive — including their
/// unsaved form state — while still making the live microphone state the
/// topmost screen. The entry removes itself when the controller stops.
class RecordingOverlayPresenter {
  OverlayEntry? _entry;
  RecordingsController? _controller;
  FocusNode? _previousFocus;

  void show(
    BuildContext context, {
    required RecordingsController controller,
    List<Project> projects = const <Project>[],
  }) {
    if (_entry != null ||
        !controller.isRecording ||
        ModalRoute.of(context)?.isCurrent != false) {
      return;
    }
    final OverlayState? overlay =
        Navigator.maybeOf(context, rootNavigator: true)?.overlay;
    if (overlay == null) return;

    _controller = controller;
    controller.addListener(_hideWhenStopped);
    final OverlayEntry entry = OverlayEntry(
      builder: (BuildContext context) => AnimatedBuilder(
        animation: controller,
        builder: (BuildContext context, Widget? child) => Positioned.fill(
          child: ConsolePaletteScope(
            builder: (BuildContext context) => Material(
              color: Console.background,
              child: RecordingView(
                controller: controller,
                projects: projects,
              ),
            ),
          ),
        ),
      ),
    );
    _entry = entry;
    overlay.insert(entry);
    _previousFocus = FocusManager.instance.primaryFocus;
    _previousFocus?.unfocus();
  }

  void _hideWhenStopped() {
    if (_controller?.isRecording ?? false) return;
    dismiss();
  }

  void dismiss() {
    _controller?.removeListener(_hideWhenStopped);
    _controller = null;
    final OverlayEntry? entry = _entry;
    _entry = null;
    entry?.remove();
    entry?.dispose();
    final FocusNode? previousFocus = _previousFocus;
    _previousFocus = null;
    if (previousFocus?.context != null) previousFocus!.requestFocus();
  }

  void dispose() => dismiss();
}

class _RecordingsPageState extends State<RecordingsPage>
    with WidgetsBindingObserver {
  // Indices used in code; Timer, Projects, Logs and Config are selected only by
  // the navigation itself.
  static const int queueIndex = 0;
  static const int timerIndex = 2;
  static const int workIndex = 3;
  static const int clipboardIndex = 5;
  static const int modelsIndex = 6;
  static const int configIndex = 8;

  static const List<({IconData icon, String label, String shortLabel})>
  destinations = <({IconData icon, String label, String shortLabel})>[
    (
      icon: Icons.format_list_bulleted_rounded,
      label: 'QUEUE',
      shortLabel: 'QUEUE',
    ),
    (icon: Icons.call_outlined, label: 'CALLS', shortLabel: 'CALLS'),
    // Beside the Queue rather than beside Config: a focus session is something
    // you *do*, on the same footing as capturing, not something you set up once.
    (icon: Icons.timer_outlined, label: 'TIMER', shortLabel: 'TIMER'),
    (icon: Icons.dashboard_outlined, label: 'WORK', shortLabel: 'WORK'),
    (icon: Icons.account_tree_outlined, label: 'PROJECTS', shortLabel: 'PROJ'),
    (icon: Icons.content_paste_rounded, label: 'CLIPBOARD', shortLabel: 'CLIP'),
    (icon: Icons.memory_rounded, label: 'MODELS', shortLabel: 'MODELS'),
    (icon: Icons.chevron_right_rounded, label: 'LOGS', shortLabel: 'LOGS'),
    (icon: Icons.tune_rounded, label: 'CONFIG', shortLabel: 'CONFIG'),
  ];

  final RecordingsRepository repository = RecordingsRepository();

  /// Shared with `clipboardWatcher` below and with the Supabase sync seam,
  /// so both sides read and write the one in-memory `_items` snapshot
  /// `SqliteClipboardRepository` keeps rather than two that could diverge.
  final ClipboardRepository clipboardRepository = SqliteClipboardRepository();

  /// Null until `_bootstrap()` opens the database — the shell builds its
  /// controllers synchronously in `initState`, so the very first captures on
  /// a cold start can race the database open. `usageSink` reads this through
  /// a resolver rather than capturing it, and drops an event rather than
  /// throwing while it is still null.
  UsageRepository? _usageRepository;
  CallChatRepository? _callChatRepository;
  final CallChatRepository _fallbackCallChatRepository =
      MemoryCallChatRepository();
  late final CallsController callsController;

  /// Null until `_bootstrap()`'s async `PackageInfo.fromPlatform()` call
  /// resolves — read through a resolver by the Supabase sync seam for the
  /// same reason `_usageRepository` is, and the same reason every other
  /// runtime-swappable dependency in this app is a resolver rather than a
  /// captured value.
  String? _appVersion;
  late final RecordingUsageSink usageSink;
  late final SettingsController settings;

  /// Notes, links and files gathered beside a capture before SAVE, kept on
  /// disk so a restart brings them back.
  late final CaptureDraftController captureDraft;
  late final HttpDailyConnectionsService dailyConnectionsService;
  late final HttpDailyTriageService dailyTriageService;
  late final DailyTriageController dailyTriage;
  final LiteLlmPriceService priceService = LiteLlmPriceService();
  late final LogStore logs;
  late final GamificationController gamification;
  late final RecordingsController controller;
  LinuxCameraCapture? _linuxCamera;

  /// Built on first use because the inbox lives under the application-support
  /// directory, which is only known asynchronously.
  InboxDrainer? _inboxDrainer;
  Future<void>? _drainFuture;

  /// Same shape for the agent decisions an MCP server left in `decisions/`.
  DecisionDrainer? _decisionDrainer;
  Future<void>? _decisionDrainFuture;
  Timer? _decisionTimer;
  late final ProjectsController projects;
  late final NativeAgentJobs agentJobs;
  late final FocusTimerController timer;

  /// How much has been finished lately. The counterpart to
  /// [GamificationController], not a replacement: that one counts lifetime
  /// totals and unlocks milestones, this one answers "how is it going lately",
  /// which needs dated events a cumulative counter cannot be run backwards into.
  late final MomentumController momentum;
  late final ShortcutsCoordinator shortcuts;
  late final ShortcutLinkDispatcher shortcutLinks;
  late final ClipboardWatcherService clipboardWatcher;
  final RecordingOverlayPresenter _recordingOverlay =
      RecordingOverlayPresenter();

  /// Held rather than passed straight into the coordinator: the clipboard
  /// palette drives the same window through `enterOverlay`/`exitOverlay`, and
  /// both callers have to share one instance or the saved bounds live in an
  /// object nobody else can see.
  late final WindowPresenter windowPresenter = _buildWindowPresenter();
  late final BackupCoordinator backup;
  late final Listenable listenable;

  /// Whether `hermes` is on this machine. Found asynchronously in
  /// `_bootstrap()`, after the controller exists, so the router reads it live
  /// and the page listens: the destination appears once it resolves.
  final ValueNotifier<bool> _hermesAvailable = ValueNotifier<bool>(false);
  final bool _hermesSupported = Platform.isLinux || Platform.isMacOS;
  final ExecutableResolver _hermesExecutables = PathExecutableResolver();

  int navigationIndex = queueIndex;
  String? storagePath;
  String? activeQueueProjectFilterId;

  /// Reported by the registrar so the Config tab can flag a combination the OS
  /// refused instead of leaving it silently dead.
  Set<ShortcutAction> rejectedShortcuts = const <ShortcutAction>{};

  /// One lookup, shared by the enrichment context and the router: both resolve
  /// a capture's `projectId` against the live list, and a project deleted after
  /// the capture was filed leaves a dangling id on the item either way.
  Project? _projectById(String id) {
    for (final Project project in projects.projects) {
      if (project.id == id) return project;
    }
    return null;
  }

  /// The pre-keyring key file: read once so its key can be handed to the
  /// keyring, then deleted. One instance, because the same object is both
  /// the fallback that is read and the copy that is retired.
  final FileMasterKeyStore _legacyKeyFile = FileMasterKeyStore();

  /// `<application support>/sessions`, where a capture with no repository gets
  /// its own scratch folder for a terminal agent. Resolved once at startup —
  /// the handoff reads this through a resolver, and the platform call is async —
  /// and left null where the terminal launcher is unsupported or the directory
  /// cannot be resolved, which keeps the handoff exactly as it was.
  Directory? _sessionsRoot;

  /// Fails closed: until this completes (a few milliseconds after launch) the
  /// resolver answers null and projectless captures are offered no terminal.
  Future<void> _resolveSessionsRoot() async {
    try {
      final Directory support = await getApplicationSupportDirectory();
      _sessionsRoot = Directory(p.join(support.path, 'sessions'));
    } catch (exception) {
      // No directory, no scratch folders: projectless captures simply keep
      // offering no terminal agent.
      logs.log('Sessions folder unavailable: $exception', level: LogLevel.warn);
    }
  }

  @override
  void initState() {
    super.initState();
    // The other of the two moments Command outcomes are read back — see
    // `refreshCommandOutcomes`. Coming to the foreground is when somebody is
    // actually looking; a timer would spend battery when nobody is.
    WidgetsBinding.instance.addObserver(this);
    logs = LogStore(archive: FileLogArchive());
    // A chmod that failed before this line is still kept in `ownerOnlyIssue`
    // for the Config tab; from here on it is also a console line.
    reportOwnerOnlyFailuresTo(logs);
    // Built once and shared by the settings and recordings controllers: both
    // sides of a job — the HTTP call the settings-built service makes, and
    // the beginJob/endJob scope the recordings controller wraps it in — must
    // land on the same sink instance. Read the repository through a resolver
    // rather than capturing it, because it does not exist yet: the database
    // opens asynchronously in `_bootstrap()`, well after this constructor
    // runs.
    usageSink = RecordingUsageSink(
      repository: () => _usageRepository,
      // Read per call so a rate edited in the Config tab reaches the next
      // capture with nothing to rebuild.
      priceBook: () => PriceBook(overrides: settings.settings.priceOverrides),
      logSink: logs,
    );
    settings = SettingsController(
      repository: SettingsRepository(
        // The keyring is the primary store, and the key file beside the
        // database is the copy it takes over from and then deletes.
        //
        // The file existed because the keychain ACL names apps by code
        // signature and ad-hoc rebuilds each produced a new one, so a fresh
        // build was a stranger to the entry it wrote yesterday. That is fixed
        // at the source now — LOCAL_SIGN_IDENTITY gives the app a designated
        // requirement bound to a certificate rather than to a binary hash, so
        // it survives rebuilds and is shared across worktrees. With the reason
        // gone, keeping the key next to the ciphertext it opens buys nothing
        // and costs the protection encryption is for.
        //
        // MigratingMasterKeyStore retires the file only after the keyring
        // hands the same key back, and lets a refusing keyring throw rather
        // than answering from the file — the failure has to be visible, not
        // papered over by the store this is migrating away from.
        cipher: AesGcmTokenCipher(
          keyStore: MigratingMasterKeyStore(
            primary: const SecureStorageMasterKeyStore(),
            fallback: _legacyKeyFile,
            retireFallback: _legacyKeyFile.delete,
          ),
        ),
      ),
      usageSink: usageSink,
      // On-device transcription, where a native build exists. The engine
      // decides its own availability at construction and reports a reason
      // otherwise, so every other platform keeps the honest "not built here"
      // answer in the Models tab instead of failing once per capture.
      //
      // Handed the same ffmpeg decoder the rest of the media path uses: the
      // model needs 16 kHz mono float PCM, and an engine with no decoder is an
      // engine that would be fed the AAC container unchanged.
      localEngine: WhisperFfiEngine(decoder: _buildAudioDecoder()),
    );
    dailyConnectionsService = HttpDailyConnectionsService(
      activeProfile: () => settings.activeEnrichmentProfile,
      recordUsage: usageSink.recordConnections,
    );
    gamification = GamificationController();
    // One launcher, two entry points: the project card starts a session with no
    // task in hand, the queue starts one on a capture. Sharing the instance is
    // what keeps them landing in the same named session rather than opening a
    // second agent on the same repository.
    // Asked of `TerminalLauncher` rather than of `Platform`, because that is
    // where the answer is decided: macOS and Linux both drive Zellij and differ
    // only in how a window is opened. A null launcher hides the queue's agent
    // button entirely, so this predicate and the one picking an implementation
    // must not be able to disagree.
    agentJobs = NativeAgentJobs(
      jobsRoot: () async {
        final Directory support = await getApplicationSupportDirectory();
        return Directory(p.join(support.path, 'agent-jobs'));
      },
    );
    final ZellijAgentSessionLauncher zellijLauncher =
        ZellijAgentSessionLauncher();
    final HerdrAgentSessionLauncher herdrLauncher = HerdrAgentSessionLauncher();
    final AgentSessionLauncher? launcher = TerminalLauncher.isSupportedPlatform
        ? HybridAgentSessionLauncher(
            windowed: () => settings.sessionHost == SessionHost.zellij
                ? zellijLauncher
                : herdrLauncher,
            jobs: agentJobs,
          )
        : null;
    if (launcher != null) unawaited(_resolveSessionsRoot());
    projects = ProjectsController(
      repository: ProjectsRepository(),
      launcher: launcher,
    );
    // Handed the same repositories the app is already using, so an export is a
    // copy of the live store rather than of a second reading of it.
    backup = BackupCoordinator(
      archive: ZipCaptureArchive(
        directoryProvider: repository.recordingsDirectory,
        recordings: repository,
        projects: ProjectsRepository(),
      ),
      picker: const FilePickerArchiveLocation(),
      logSink: logs,
    );
    controller = RecordingsController(
      repository: repository,
      // A resolver: a Models change reaches the next take, never a running one.
      liveTranscription: () => settings.liveTranscriptionService,
      gamificationController: gamification,
      // Desktop only, like the hotkeys that drive it; a phone has its own
      // screenshot gesture and an image upload already takes its result.
      screenshotTaker: _isDesktop
          ? SystemScreenshotTaker()
          : const UnavailableScreenshotTaker(),
      // Android through the official plugin, Linux through an ffmpeg
      // subprocess; iOS and the other desktops have not been wired yet.
      cameraCapture: Platform.isAndroid
          ? AndroidCameraCapture(navigator: () => Navigator.of(context))
          : Platform.isLinux
          ? (_linuxCamera = LinuxCameraCapture(
              promptStop: (Future<void> ended) =>
                  showVideoRecordingDialog(Navigator.of(context), ended),
            ))
          : const UnavailableCameraCapture(),
      // The durable record of what was finished, one appended line per capture.
      // Deliberately not derived from `recordings.json`: that index is
      // rewritten wholesale and shrinks on delete, so a history read from it
      // would be silently rewritten by a deletion.
      //
      // Wrapped so the panel hears about each closure as it lands. Without it
      // the count would hold whatever was read at start-up and only catch up on
      // the next launch — stale for the whole session, which is the least
      // trustworthy state a counter can be in.
      closureLog: NotifyingClosureLog(
        const FileClosureLog(),
        (ClosureEvent event) => momentum.noteClosure(event),
      ),
      projectById: _projectById,
      projectsResolver: () => projects.projects,
      sessionHostResolver: () => settings.sessionHost,
      vaultDirectory: () =>
          settings.vaultPath == null || settings.vaultPath!.trim().isEmpty
          ? null
          : Directory(p.join(settings.vaultPath!, settings.vaultFolder)),
      connectionVaultRoot: () =>
          settings.vaultPath == null || settings.vaultPath!.trim().isEmpty
          ? null
          : Directory(settings.vaultPath!),
      // Records what the enrichment model and hand edits overwrite. Left null
      // in tests, like the clipboard and media-opener seams, so the pure-Dart
      // suites never reach a platform channel.
      revisionsRepository: RevisionsRepository(),
      // Replaced as soon as settings load; a fresh install with no profile
      // keeps this disabled service, which is the pre-existing behaviour. The
      // enrichment service is left at its disabled default here for the same
      // reason — `_applySettings` pushes both once `settings.initialize()` has
      // notified.
      transcriptionService: const DisabledTranscriptionService(),
      // Reads through to the two controllers on every enrichment rather than
      // capturing their state now: the user can edit their profile text, or
      // repoint a project at another repository, long after this runs.
      enrichmentContextSource: ComposedEnrichmentContextSource(
        profile: () => settings.enrichmentInstructions,
        soulPath: () => settings.soulPath,
        prioritiesPath: () => settings.prioritiesPath,
        projectById: _projectById,
        projects: () => projects.projects,
      ),
      // The queue's only way out. Reads the project list live for the same
      // reason the enrichment context does: a project can be created, renamed
      // or repointed long after this runs, and the destination must follow.
      // A bound project sends `agentTask` to the control plane and everything
      // else to its own inbox; an unbound one behaves exactly as it did before
      // Command existed. One decision point, so no surface has to repeat it.
      commandClient: settings.commandClient,
      // Read live rather than captured, on the same rule as the vault's
      // directory: the address can change in Config at any moment and the next
      // tap on an outcome must follow it.
      commandBaseUrl: () => settings.settings.commandBaseUrl,
      // Spoken review of agent outcomes (#252): the desktop's own speech
      // engine and notification tool, found per host. On a phone both answer
      // unavailable until a plugin backs them, which hides Listen and leaves
      // the card's outcome line as the whole feature.
      outcomeNotifier: SystemOutcomeNotifier(),
      outcomeSpeaker: SystemOutcomeSpeaker(),
      captureRouter: ProjectCaptureRouter(
        command: CommandRouter(
          projectById: _projectById,
          // Read off the settings controller rather than captured, like every
          // other service here: an address edited in Config reaches the next
          // delivery without rebuilding the page.
          client: settings.commandClient,
        ),
        // Desktop only: `hermes` is a local CLI. Elsewhere it is Disabled.
        hermes: _hermesSupported
            ? HermesRouter(
                projectById: _projectById,
                runner: const SystemProcessRunner(),
                executables: _hermesExecutables,
                available: () => _hermesAvailable.value,
              )
            : const DisabledCaptureRouter(),
        fallback: ProjectInboxRouter(projectById: _projectById),
      ),
      hermesStatusClient: _hermesSupported
          ? HermesCliStatusClient(
              runner: const SystemProcessRunner(),
              executables: _hermesExecutables,
            )
          : const DisabledHermesStatusClient(),
      // Proposes the next step for each enriched capture and logs why; the
      // card only suggests it, nothing launches (`docs/plans/2026-11-22-switchboard.md`).
      capturePolicy: const RuleTableCapturePolicy(
        commandCategories: defaultCommandCategories,
      ),
      decisionLog: FileDecisionLog(),
      // The queue's other way out: a capture becomes an agent's opening task.
      // Disabled wherever no launcher exists, which hides the control rather
      // than offering one that can only fail.
      agentHandoff: launcher == null
          ? const DisabledAgentHandoff()
          : ProjectAgentHandoff(
              projectById: _projectById,
              launcher: launcher,
              sessionsRoot: () => _sessionsRoot,
              primaryAgent: () => settings.primaryAgent,
            ),
      agentJobs: launcher == null ? null : agentJobs,
      // The fourth way out, and the only one that needs no project: a
      // capture's text goes to a web assistant, the share sheet or the
      // clipboard. Never disabled — Web and Copy exist on every platform.
      captureSender: createPluginCaptureSender(
        clipboard: const SystemClipboardSink(),
      ),
      // The second copy of every capture, as markdown. Reads its directory
      // through callbacks for the same reason the router reads its projects
      // live: the user can point it somewhere else at any time, and the very
      // next capture must follow without rebuilding anything.
      noteVault: MarkdownNoteVault(
        vaultPath: () => settings.vaultPath,
        folder: () => settings.vaultFolder,
        copySources: () => settings.vaultCopySources,
        projectName: (String id) => _projectById(id)?.name,
      ),
      // Left at the disabled default on purpose: OCR is derived entirely from
      // the enrichment profile, so `_applySettings` installs the real service
      // as soon as settings load and there is no platform engine to seed here.
      videoAudioExtractor: _buildVideoAudioExtractor(),
      videoPosterExtractor: _buildVideoPosterExtractor(),
      logSink: logs,
      // Brackets the processor and enrichment calls that make up each job, so
      // every event the settings-built services emit lands against the
      // capture that caused it. Same instance the settings controller was
      // given above — the two sides of one job must share a sink.
      usageSink: usageSink,
      // Finished processor output lands on the system clipboard, so a clipboard
      // manager keeps it in history. Tests get the no-op default instead.
      clipboardSink: const SystemClipboardSink(),
      // Video plays in whatever the platform already uses for it; tests get the
      // no-op default.
      mediaOpener: const SystemMediaOpener(),
      // **Android only.** Its microphone access is "while-in-use", so without a
      // foreground service the input is cut the moment the activity stops being
      // visible — a locked screen ended the capture and nothing reported it.
      // iOS needs no counterpart: `record_ios` already activates a
      // `.playAndRecord` session, so the whole of background recording there is
      // the `UIBackgroundModes: audio` key in `Info.plist`. Every desktop keeps
      // its microphone in the background and gets the no-op default.
      captureSession: Platform.isAndroid
          ? const ForegroundCaptureSession()
          : const NoopCaptureSession(),
      // The Supabase sync seam. `syncTransportResolver` and `authGateway`
      // come from the app shell, null whenever Supabase was never
      // initialised; the two repositories and the device id are built here,
      // like every other repository on this page.
      syncTransportResolver: widget.syncTransportResolver,
      mediaStoreResolver: widget.mediaStoreResolver,
      authGateway: widget.authGateway,
      syncBindingGate: widget.syncBinding?.gate,
      projectsRepository: ProjectsRepository(),
      clipboardRepository: clipboardRepository,
      appVersion: () => _appVersion,
      syncDeviceId: settings.ensureSyncDeviceId,
      syncClipboard: () => settings.syncClipboard,
      // A pulled project applies through `projects` itself — never through a
      // second `ProjectsRepository` writing underneath it — so this
      // controller's own next `create`/`update`/`select` cannot silently
      // drop what sync just wrote. See `docs/architecture/sync.md`.
      applySyncedProjects: projects.applySyncedProjects,
      applySyncedProjectDelete: projects.applySyncedProjectDelete,
    );
    // Outside the recordings directory on purpose: the orphan sweep, backup
    // and sync walk that one, and a draft file is not a capture until SAVE.
    captureDraft = CaptureDraftController(
      FileCaptureDraftStore(
        () async => Directory(
          p.join((await getApplicationSupportDirectory()).path, 'capture-draft'),
        ),
      ),
    );
    controller.captureDraft = captureDraft;
    unawaited(captureDraft.load());
    // Read-only proposals over the open captures. Accepting one goes through
    // `controller`'s own entry points; running one never touches the index.
    dailyTriageService = HttpDailyTriageService(
      activeProfile: () => settings.activeEnrichmentProfile,
      recordUsage: usageSink.recordTriage,
    );
    dailyTriage = DailyTriageController(
      service: dailyTriageService,
      log: FileTriageLog(),
      recordings: () => controller.recordings,
      actions: RecordingsTriageActions(controller),
      projectNames: () => <String, String>{
        for (final Project project in projects.projects)
          project.id: project.name,
      },
    );
    // Its own `AudioPlayer` inside `AssetAlarmPlayer`, never the recordings
    // controller's: an alarm must not stop a clip being reviewed, and a review
    // must not have to wait out an alarm.
    timer = FocusTimerController(
      alarmPlayer: AssetAlarmPlayer(),
      // Completed pomodoros, appended one line at a time. The only store the
      // timer has, and deliberately not part of `settings.json`: that file is
      // rewritten wholesale on every preference change, so a single failed load
      // followed by any save would replace the history with nothing.
      sessionLog: const FileFocusSessionLog(),
      // Read at the moment a session ends rather than pushed down on change:
      // the active project can be switched during a forty-minute run, and the
      // honest attribution is the one that was true when the work finished.
      // Both id and name travel, so a project deleted later does not erase the
      // hours spent on it — the same denormalisation `RouteRecord` makes.
      activeProject: () {
        final Project? active = projects.activeProject;
        return active == null
            ? null
            : FocusProject(id: active.id, name: active.name);
      },
      logSink: logs,
    );
    // Reads the same log the controller appends to, plus the timer's sessions
    // through a callback rather than a second `FocusSessionLog` — no repeated
    // read of that file, and a session that has just finished is visible at
    // once. It never writes there: `_record()` firing only from `_finish()` is
    // the one reason "a pomodoro" means exactly one thing.
    momentum = MomentumController(
      log: const FileClosureLog(),
      sessions: () => timer.sessions,
    );
    callsController = CallsController(
      repository: LocalCallsRepository(config: () => settings.callsConfig),
      chatRepositoryResolver: () =>
          _callChatRepository ?? _fallbackCallChatRepository,
      chatService: HttpCallChatService(onUsage: usageSink.recordCallChat),
      webSearchResolver: ({
        ProviderProfile? selectedProfile,
        required String sessionName,
      }) => resolveWebSearchService(
        configuredSearchUrl: settings.callsWebSearchUrl,
        enrichmentProfiles: settings.profilesOfKind(ProfileKind.enrichment),
        selectedProfile: selectedProfile,
        onUsage: usageSink.recordCallChat,
        sessionName: sessionName,
      ),
      enrichmentProfilesResolver: () =>
          settings.profilesOfKind(ProfileKind.enrichment),
      activeEnrichmentProfileResolver: () => settings.activeEnrichmentProfile,
      mediaOpener: SystemMediaOpener(),
    );
    clipboardWatcher = ClipboardWatcherService(
      repository: clipboardRepository,
      autoPaste: _buildAutoPaste(),
      retention: () => settings.clipboardRetention,
    );
    shortcuts = ShortcutsCoordinator(
      recordings: controller,
      // The one shortcut target that is not the capture pipeline. Handed the
      // controller rather than a callback because the coordinator has to read
      // the state back — whether the press started a session decides whether
      // the window is raised at all.
      focusTimer: timer,
      // Read lazily rather than capturing `context` here: a hotkey can fire long
      // after initState, and the sheet must open against the live element.
      composeTextNote: () async {
        if (!mounted) return;
        await _composeTextNote(context);
      },
      chooseUploadGrouping: _chooseUploadGrouping,
      onToggleClipboardHistory: () async {
        if (!mounted) return;
        await _showClipboardHistory(context);
      },
      onQuickCapture: () async {
        if (!mounted) return;
        await _showQuickCapture(context);
      },
      // The root overlay makes the live capture visible above a compact detail
      // or modal without removing that route and its unsaved state. The Queue
      // still becomes the base tab, so after Save the new capture is visible.
      revealQueue: () async {
        if (!mounted) return;
        if (navigationIndex != queueIndex) {
          setState(() => navigationIndex = queueIndex);
        }
        _recordingOverlay.show(
          context,
          controller: controller,
          projects: projects.projects,
        );
      },
      // A session started from a hotkey is otherwise invisible: the dial, the
      // countdown and the alarm choice all live on one tab, and a shortcut that
      // cannot be told apart from an unregistered one is the failure this app
      // keeps designing against.
      revealTimer: () async {
        if (!mounted || navigationIndex == timerIndex) return;
        setState(() => navigationIndex = timerIndex);
      },
      registrar: _hotkeyRegistrar,
      windowPresenter: windowPresenter,
      logSink: logs,
    );
    // Started now so a URL arriving during bootstrap is held rather than lost;
    // `_bootstrap()` releases it once the queue has loaded.
    shortcutLinks = ShortcutLinkDispatcher(
      source: widget.shortcutLinkSource,
      handle: shortcuts.handle,
      launchArguments: widget.launchArguments,
      logSink: logs,
    )..start();

    settings.addListener(_applySettings);
    projects.addListener(_applyActiveProject);
    listenable = Listenable.merge(<Listenable>[
      controller,
      callsController,
      projects,
      settings,
      logs,
      // State changes only — the countdown itself ticks into its own
      // `ValueNotifier`, which is what keeps a running session from rebuilding
      // all six tabs four times a second.
      timer,
      momentum,
      _hermesAvailable,
    ]);
    _bootstrap();
  }

  /// Mobile uses sandbox-safe platform codecs. Desktop retains its existing
  /// ffmpeg backend until each desktop shell gets an equivalent native adapter.
  /// Which decoder turns a capture into the PCM a local model reads.
  ///
  /// The same split the video and splitter pickers already make, and for the
  /// same reason: the phones own their codecs through one platform channel,
  /// and the desktops shell out to ffmpeg. Handing Android the ffmpeg decoder
  /// would report "install ffmpeg" on a device where that is not a thing a user
  /// can do.
  AudioDecoder _buildAudioDecoder() {
    if (Platform.isAndroid || Platform.isIOS) {
      return const NativeMobileMediaProcessor();
    }
    return const FfmpegAudioDecoder();
  }

  static VideoAudioExtractor _buildVideoAudioExtractor() {
    if (Platform.isAndroid || Platform.isIOS) {
      return const NativeMobileMediaProcessor();
    }
    if (_isDesktop) {
      return const FfmpegVideoAudioExtractor();
    }
    return const UnavailableVideoAudioExtractor();
  }

  /// Poster extraction follows the same native-mobile/ffmpeg-desktop split.
  static VideoPosterExtractor _buildVideoPosterExtractor() {
    if (Platform.isAndroid || Platform.isIOS) {
      return const NativeMobileMediaProcessor();
    }
    if (_isDesktop) {
      return const FfmpegVideoPosterExtractor();
    }
    return const UnavailableVideoPosterExtractor();
  }

  /// Mobile splits with platform codecs and desktop with ffmpeg. A platform
  /// without either keeps the whole-file fallback and the recording length cap.
  ///
  /// Built once and held, because two questions read this object — what wraps
  /// the transcription service, and whether recordings need a cap — and they
  /// must not be able to disagree.
  final AudioSplitter _audioSplitter = _buildAudioSplitter();

  static AudioSplitter _buildAudioSplitter() {
    if (Platform.isAndroid || Platform.isIOS) {
      return const NativeMobileMediaProcessor();
    }
    if (_isDesktop) {
      return const FfmpegAudioSplitter();
    }
    return const UnavailableAudioSplitter();
  }

  /// Desktop is where system ffmpeg and OS-wide hotkeys exist. Mobile uses
  /// platform codecs and keeps the no-op shortcut seams.
  static bool get _isDesktop =>
      Platform.isLinux || Platform.isMacOS || Platform.isWindows;

  /// Linux gets its own registrar rather than `hotkey_manager`'s Dart layer,
  /// which resolves some keys to the wrong physical key on the way to GTK — see
  /// [LinuxHotkeyRegistrar].
  /// Kept so bootstrap can tell the portal registrar, which may wait on a
  /// permission dialog, from the ones that answer at once.
  late final HotkeyRegistrar _hotkeyRegistrar = _buildHotkeyRegistrar();

  static HotkeyRegistrar _buildHotkeyRegistrar() {
    if (Platform.isLinux) return buildLinuxHotkeyRegistrar();
    return _isDesktop
        ? const SystemHotkeyRegistrar()
        : const NoopHotkeyRegistrar();
  }

  static WindowPresenter _buildWindowPresenter() =>
      _isDesktop ? SystemWindowPresenter() : const NoopWindowPresenter();

  /// Auto-paste is per-window-server, not per-desktop. macOS answers the
  /// `autoPaste` channel; Linux has no handler and is driven from Dart through
  /// `xdotool` instead. Windows has neither yet, and mobile has no window to
  /// give focus back to — both get the seam's disabled default, which leaves
  /// the entry on the clipboard.
  static AutoPaste _buildAutoPaste() {
    if (Platform.isLinux) return XdotoolAutoPaste();
    if (Platform.isMacOS) return const ChannelAutoPaste();
    return const DisabledAutoPaste();
  }

  /// Import, then re-read what the import wrote.
  ///
  /// The merge happens at the repository layer, underneath the controller's
  /// in-memory list — deliberately, because that is where the "existing row
  /// wins" rule can be enforced against the file rather than against whatever
  /// the UI currently holds. The cost is that the queue on screen is stale the
  /// instant it succeeds, so the reload is part of the operation and not a
  /// refresh the user has to think of. Projects come back first: a restored
  /// capture may carry a `projectId` that only the imported list explains.
  Future<RestoreSummary?> _importArchive() async {
    final RestoreSummary? summary = await backup.import();
    if (summary == null) return null;
    await projects.initialize();
    await controller.initialize();
    // Sources can arrive without their rows — an archive whose index was
    // unreadable still restores its files — and this is what walks them back
    // into the queue instead of leaving them invisible on disk.
    await controller.recoverOrphans();
    if (mounted) _applyActiveProject();
    return summary;
  }

  /// Moves notes that external producers (Siri, Android CREATE_NOTE) left in
  /// the inbox into the queue. Runs only once the controller has loaded the
  /// index: a drain before that would persist a partial list. Concurrent calls
  /// (start-up and a resume) share one run.
  Future<void> _drainInbox() {
    if (!controller.isInitialized || controller.isIndexUnreadable) {
      return Future<void>.value();
    }
    return _drainFuture ??= _runDrain().whenComplete(() => _drainFuture = null);
  }

  Future<void> _runDrain() async {
    try {
      final InboxDrainer drainer = _inboxDrainer ??= InboxDrainer(
        inbox: Directory(
          p.join((await getApplicationSupportDirectory()).path, 'inbox'),
        ),
        ingest: (String id, String body) =>
            controller.addTextNote(body, id: id),
        ingestAudio: (String id, File f) => controller.addAudioFile(id, f),
        logSink: logs,
      );
      await drainer.drain();
    } catch (exception) {
      logs.log('Inbox drain failed: $exception', level: LogLevel.warn);
    }
  }

  /// Applies the decision files external agents left in `decisions/` (beside
  /// the database, where the MCP server writes them). Guarded like
  /// [_drainInbox]: a drain before the index is loaded, or over an unreadable
  /// one, must not write. Concurrent calls share one run.
  Future<void> _drainDecisions() {
    if (!controller.isInitialized || controller.isIndexUnreadable) {
      return Future<void>.value();
    }
    return _decisionDrainFuture ??= _runDecisionDrain().whenComplete(
      () => _decisionDrainFuture = null,
    );
  }

  Future<void> _runDecisionDrain() async {
    try {
      final DecisionDrainer drainer = _decisionDrainer ??= DecisionDrainer(
        directory: Directory(
          p.join((await getApplicationSupportDirectory()).path, 'decisions'),
        ),
        apply: controller.applyAgentDecision,
        logSink: logs,
      );
      await drainer.drain();
    } catch (exception) {
      logs.log('Decision drain failed: $exception', level: LogLevel.warn);
    }
  }

  /// Looks for `hermes` once. Best-effort: a failed lookup leaves the
  /// destination out, which is how an install without Hermes already looks.
  Future<void> _resolveHermes() async {
    try {
      final bool found = await _hermesExecutables.resolve('hermes') != null;
      if (mounted) _hermesAvailable.value = found;
    } catch (_) {}
  }

  Future<void> _bootstrap() async {
    if (_hermesSupported) unawaited(_resolveHermes());
    await logs.initialize();
    // Best-effort and unrelated to everything else here: a Supabase sync
    // run reads `_appVersion` through a resolver, so a plugin that never
    // answers (no platform channel bound, as in every widget test) only
    // ever costs that one field of the `devices` row, never start-up.
    try {
      final PackageInfo info = await PackageInfo.fromPlatform();
      _appVersion = info.version;
    } catch (_) {}
    // Opens (or creates) the SQLite database `usageSink` writes cost rows
    // into. Before this resolves, `_usageRepository` is null and the sink
    // drops whatever it is asked to record — see `RecordingUsageSink`. Ahead
    // of `settings.initialize()` so a capture started the instant settings
    // finish loading still has somewhere to bill.
    //
    // Guarded like every other store this method opens (settings, projects,
    // logs all catch their own failures into an error banner): cost
    // accounting is best-effort by design, so a database that will not open
    // — an unwritable app-support directory, a locked or corrupt file — must
    // cost the cost history, never the rest of start-up. An unguarded throw
    // here would abort the whole of `_bootstrap()` with no error banner at
    // all, which is the exact failure this feature is built never to cause.
    try {
      _usageRepository = UsageRepository(
        (await AppDatabase.getInstance()).rawDb,
      );
    } catch (exception) {
      logs.log('Cost store unavailable: $exception', level: LogLevel.warn);
    }
    // Same guard for the related-captures vectors: derived data, so a store
    // that will not open leaves the in-memory default and costs nothing else.
    try {
      controller.embeddingStore = SqliteEmbeddingStore(
        (await AppDatabase.getInstance()).rawDb,
      );
    } catch (exception) {
      logs.log('Embedding store unavailable: $exception', level: LogLevel.warn);
    }
    try {
      _callChatRepository = SqliteCallChatRepository(
        (await AppDatabase.getInstance()).rawDb,
      );
    } catch (exception) {
      logs.log('Call chat store unavailable: $exception', level: LogLevel.warn);
    }
    // Settings first so the very first recording already uses the saved
    // provider and capture parameters.
    await settings.initialize();
    unawaited(callsController.refresh());
    await projects.initialize();
    // Reads the completed-session history. Awaited rather than fired off,
    // because it is one small file and an initial frame showing "0 today" that
    // corrects itself a moment later reads as data loss.
    await timer.initialize();
    await clipboardWatcher.initialize();
    _applyActiveProject();
    await controller.initialize();
    // After loading, never inside it: this reads the recordings *directory*, so
    // it belongs to the shell that knows the directory is the real one. On a
    // healthy install it costs one listing and finds nothing.
    await controller.recoverOrphans();
    await _drainInbox();
    unawaited(_drainDecisions());
    final Duration? poll = widget.decisionPollInterval;
    if (poll != null &&
        mounted &&
        (Platform.isLinux || Platform.isMacOS || Platform.isWindows)) {
      _decisionTimer = Timer.periodic(poll, (_) => unawaited(_drainDecisions()));
    }
    // Both read real files, so they belong here for the same reason
    // `recoverOrphans` does: an in-memory repository fake cannot stand in for
    // them, and running either from `initialize` would send every widget test
    // to the developer's own disk.
    await controller.loadClosures();
    await momentum.initialize();
    // Not awaited: a model call must never hold up start-up. Loads the log
    // first, so the launch run sees yesterday's rejections.
    unawaited(_startTriage());
    // Explicit rather than relying on the notification `initialize` emits, so
    // the hotkeys are guaranteed live once bootstrap returns. The one
    // exception is the Wayland portal, which may wait for a compositor
    // permission dialog: a cold shortcut URL must still start recording as
    // soon as the queue is loaded.
    final Future<void> applied = _applyShortcuts();
    if (_hotkeyRegistrar is WaylandHotkeyRegistrar) {
      unawaited(applied);
    } else {
      await applied;
    }
    // Last of the loading steps the shortcut actions depend on: a shortcut URL
    // from a cold start, or one sent while this ran, acts on a loaded queue.
    // Not awaited: a held note action resolves only when its sheet closes.
    if (mounted) unawaited(shortcutLinks.markReady());

    final Directory directory = await repository.recordingsDirectory();
    if (!mounted) return;
    setState(() => storagePath = directory.path);

    // One Supabase sync run at launch when signed in — `unawaited` and
    // best-effort, the same sink contract every other fire-and-forget call
    // here follows. Last in `_bootstrap()`, after `recoverOrphans()` and
    // every other write to the recordings index above: those run through
    // `RecordingsController` itself, and racing this against them would
    // mean a tombstone pulled here could rewrite the whole index from a
    // list `recoverOrphans()` has not finished updating yet.
    //
    // `isIndexUnreadable` also gates it: an unreadable index leaves
    // `_recordings` at `[]`, and a Supabase run against an empty snapshot
    // would read as "every bookkept recording was deleted locally" to the
    // push-side sweep — `_performCloudSync`'s own `!_indexUnreadable` check
    // covers just the Supabase slot; this one skips the whole launch run,
    // the same as SYNC NOW would find nothing useful to do with a queue the
    // controller has already refused to write to.
    if (!controller.isIndexUnreadable &&
        widget.authGateway?.currentIdentity != null) {
      unawaited(
        controller.syncCloud().then<void>(
          (_) {},
          onError: (Object error) {
            logs.log('Launch Supabase sync failed: $error', level: LogLevel.warn);
          },
        ),
      );
    }
    // Last, so the first tick cannot overlap the loading steps above. The
    // flag is read at every tick: a Config toggle needs no restart.
    final Duration? dispatcherInterval = widget.dispatcherSyncInterval;
    if (mounted && dispatcherInterval != null) {
      controller.startDispatcherPoll(
        interval: dispatcherInterval,
        isDispatcher: () => settings.settings.dispatcherDevice,
        isDesktop: Platform.isLinux || Platform.isMacOS || Platform.isWindows,
      );
    }
  }

  /// The distinct model/provider keys the Config tab's PRICING section
  /// offers a rate row for. Deliberately not `PriceBookDefaults.rates.keys`:
  /// that is the whole shipped catalogue, and an install that only ever
  /// talks to one provider does not need three dozen rows for models it has
  /// never called.
  ///
  /// Union of usage history **and** the user's configured profiles — see
  /// [usageModelKeys]. The profile half does not depend on
  /// `_usageRepository`, which is why it is read here rather than folded
  /// into the `repository == null` early return the way the old
  /// history-only version was: a database that never opened must not cost
  /// the user every rate row, only the ones history would have added.
  List<String> _usageModels() {
    final UsageRepository? repository = _usageRepository;
    return usageModelKeys(
      events: repository?.all() ?? const <UsageEvent>[],
      profiles: settings.settings.profiles,
    );
  }

  /// Persists an edited or reset rate, then reprices whatever it unblocks.
  ///
  /// One action, not two: a rate typed for a model that already has rows
  /// sitting unpriced for `noRate` is worthless left as a rate nobody applied
  /// to the history that motivated typing it. `backfill` only ever touches
  /// rows with no cost yet, so it cannot rewrite a price already charged
  /// against an earlier rate.
  void _onPriceRateChanged(String key, ModelPrice? price) {
    unawaited(() async {
      await settings.setPriceOverride(key, price);
      if (price == null) return;
      final UsageRepository? repository = _usageRepository;
      if (repository == null) return;
      final int filled = repository.backfill(
        key,
        PriceBook(overrides: settings.settings.priceOverrides),
      );
      if (filled > 0 && mounted) setState(() {});
    }());
  }

  Future<ModelPrice> _onRefreshPriceRate(
    String key,
    bool isTranscription,
  ) async {
    final ModelPrice price = await priceService.fetch(
      key,
      isTranscription: isTranscription,
    );
    if (!mounted) throw StateError('Pricing screen is no longer available.');
    await settings.setPriceOverride(key, price);
    final String? saveError = settings.error;
    if (saveError != null) throw Exception('Could not save price: $saveError');
    if (!mounted) return price;
    final UsageRepository? usageRepository = _usageRepository;
    if (usageRepository != null) {
      try {
        final int filled = usageRepository.backfill(
          key,
          PriceBook(overrides: settings.settings.priceOverrides),
        );
        if (filled > 0 && mounted) setState(() {});
      } catch (error) {
        logs.log(
          'Price saved, but usage backfill failed: $error',
          level: LogLevel.warn,
        );
      }
    }
    return price;
  }

  /// Push provider + audio changes into the recordings controller. Only affects
  /// work started after the swap.
  void _applySettings() {
    // Wrapped, not replaced: the profile still builds the service that talks to
    // the endpoint, and this only decides how much audio each request carries.
    // Where nothing can be split the wrapper is a pass-through, so mobile keeps
    // exactly the request it made before.
    controller.transcriptionService = ChunkedTranscriptionService(
      settings.transcriptionService,
      _audioSplitter,
      logSink: logs,
    );
    // A cap only where the whole file must fit one request. Derived from the
    // active profile's model and the audio bitrate rather than fixed, because
    // the binding ceiling moves with both: `gpt-4o-transcribe` truncates at
    // roughly eight minutes, while whisper-1 only has 25 MB to spend — nearly an
    // hour at 64 kbps, half that at 128.
    // A live take is written as PCM (16 bits per sample), not AAC, so the
    // upload ceiling is derived from that bitrate while live is available.
    final LiveTranscriptionService live = settings.liveTranscriptionService;
    controller.recordingLimit = _audioSplitter.isAvailable
        ? null
        : TranscriptionLimits.forRequest(
            model: settings.activeProfile?.model,
            audio: live.isAvailable
                ? settings.audio.copyWith(bitRate: live.sampleRate * 16)
                : settings.audio,
          );
    controller.enrichmentService = settings.enrichmentService;
    controller.connectionReasoner = settings.enrichmentService is ConnectionReasoner
        ? settings.enrichmentService as ConnectionReasoner
        : const ReviewConnectionReasoner();
    // Clean-up rides the enrichment profile too: the same chat endpoint, asked
    // for plain text instead of JSON.
    controller.transcriptCleaner = settings.enrichmentService is TranscriptCleaner
        ? settings.enrichmentService as TranscriptCleaner
        : const DisabledTranscriptCleaner();
    controller.autoCleanup = settings.autoCleanup;
    controller.instructionWriter =
        settings.enrichmentService is InstructionWriter
        ? settings.enrichmentService as InstructionWriter
        : const DisabledInstructionWriter();
    controller.autoInstruction = settings.autoInstruction;
    controller.asrGlossary = settings.asrGlossary;
    controller.embeddingService = settings.embeddingService;
    // OCR rides the enrichment profile (vision-capable chat endpoint) and has
    // no platform fallback behind it: with no profile active this is the
    // disabled service on desktop exactly as on mobile, so an image capture
    // fails the same readable, retryable way everywhere.
    controller.ocrService = settings.ocrService;
    controller.audioConfig = settings.audio;
    // Same contract as the service swap above: the length reaches the *next*
    // session, never the one already counting down. The alarm is read at zero,
    // so a change there does reach a session already under way.
    timer.configure(settings.timerDuration);
    timer.setAlarmSound(settings.timerAlarm);
    // The one setting that travels *up*: the palette is chosen above
    // `MaterialApp`, which is above this page. A `ValueNotifier` no-ops on an
    // unchanged value, so this costs nothing on the settings changes that are
    // not about the theme.
    widget.themeMode?.value = settings.themeMode;
    widget.textScale?.value = settings.textScale;
    widget.animationSpeed?.value = settings.animationSpeed;
    // Fire-and-forget: an unchanged binding map short-circuits inside the
    // coordinator, so this does not churn the OS hotkey table on every
    // unrelated settings change.
    unawaited(_applyShortcuts());
  }

  void _applyActiveProject() {
    controller.activeProjectId = projects.activeProjectId;
  }

  Future<void> _applyShortcuts() async {
    final Set<ShortcutAction> rejected = await shortcuts.apply(
      settings.settings.shortcuts,
    );
    if (!mounted || setEquals(rejected, rejectedShortcuts)) return;
    setState(() => rejectedShortcuts = rejected);
  }

  /// Pairs suspend/resume in one place so the Config tab cannot leak a
  /// suspended state if the capture sheet throws or is dismissed.
  Future<void> _runWithHotkeysSuspended(Future<void> Function() action) async {
    await shortcuts.suspend();
    try {
      await action();
    } finally {
      await shortcuts.resume();
      // Re-read the refusal set. A rebind notifies settings while the hotkeys
      // are still suspended, so that `apply` short-circuits and hands back the
      // pre-suspend value; only `resume` re-registers and learns what the OS
      // actually refused. Without this the Config tab keeps showing the stale
      // amber flags until some unrelated setting changes.
      await _applyShortcuts();
    }
  }

  Future<void> _composeTextNote(
    BuildContext context, {
    String? appendTo,
  }) async {
    final String? body = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      // No `backgroundColor:` here. That argument is read once, when the
      // sheet opens, and stored on the route — so a theme swapped while the
      // sheet is up would leave its backdrop in the old palette. Omitting it
      // falls through to `BottomSheetThemeData`, which comes off `ThemeData`
      // and therefore follows. Same value, one fewer thing that can lag.
      //
      // Every sheet body is wrapped in `ConsolePaletteScope` for the other
      // half of the same problem: a modal route is a *sibling* of the one the
      // shell's scope covers, so without its own it would keep painting the
      // theme it opened in.
      builder: (BuildContext context) => ConsolePaletteScope(
        builder: (BuildContext context) => TextNoteSheet(),
      ),
    );
    if (body != null && body.trim().isNotEmpty) {
      await controller.addTextNote(body, appendTo: appendTo);
    }
  }

  /// The clipboard palette, and the only caller of the window's overlay mode.
  ///
  /// The first line has to stay first. `rememberPasteTarget` asks the window
  /// server what currently has focus, and every line after it takes that focus
  /// away — after `enterOverlay` the honest answer is "this app", which is
  /// exactly the wrong thing to paste into.
  Future<void> _showClipboardHistory(BuildContext context) async {
    await clipboardWatcher.rememberPasteTarget();
    await windowPresenter.enterOverlay(_clipboardOverlaySize);
    try {
      // Two awaits have passed since the hotkey fired, and both of them talk to
      // the window manager. Bailing here still runs the `finally`, so a page
      // disposed mid-raise cannot leave the window stuck as a palette.
      if (!context.mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (BuildContext context) => ConsolePaletteScope(
          builder: (BuildContext context) => ClipboardHistorySheet(
            watcherService: clipboardWatcher,
            recordingsController: controller,
            onBeforePaste: windowPresenter.exitOverlay,
          ),
        ),
      );
    } finally {
      // Idempotent, and reached by every other way out of the sheet: the
      // barrier, Escape, or an exception. A paste has already called it, and
      // the second call is the no-op that makes this safe.
      await windowPresenter.exitOverlay();
    }
  }

  /// The quick-capture panel. Same overlay window as the clipboard palette, but
  /// nothing is pasted back, so no paste target is recorded.
  Future<void> _showQuickCapture(BuildContext context) => showQuickCapture(
    context: context,
    windowPresenter: windowPresenter,
    onSave: (String body) async {
      try {
        return await controller.addTextNote(body);
      } catch (error) {
        logs.log('Quick capture save failed: $error', level: LogLevel.error);
        rethrow;
      }
    },
    // The same entry points the hotkeys and the FAB use; the panel starts
    // nothing itself.
    dispatch: (QuickCaptureAction action) async {
      switch (action) {
        case QuickCaptureAction.voice:
          await shortcuts.handle(ShortcutAction.toggleRecording);
        case QuickCaptureAction.screenshot:
          await shortcuts.handle(ShortcutAction.screenshotCapture);
        case QuickCaptureAction.screenshotVoice:
          await shortcuts.handle(ShortcutAction.screenshotWithVoiceComment);
        case QuickCaptureAction.upload:
          await shortcuts.handle(ShortcutAction.uploadAudio);
        case QuickCaptureAction.photo:
          await controller.capturePhoto();
        case QuickCaptureAction.video:
          await controller.captureVideo();
      }
    },
    screenshotAvailable: controller.canCaptureScreenshot,
    cameraAvailable: controller.canCaptureCamera,
    voiceAvailable: !controller.isRecording,
  );

  /// Wide enough to stay clear of [Console.compactBreakpoint], so the palette
  /// keeps the list-beside-preview layout instead of collapsing into the phone
  /// arrangement, and short enough to read as a palette rather than a window.
  static const Size _clipboardOverlaySize = Size(880, 560);

  Future<void> _openCaptureMenu(BuildContext context) async {
    final _CaptureAction? action = await showModalBottomSheet<_CaptureAction>(
      context: context,
      builder: (BuildContext context) => ConsolePaletteScope(
        builder: (BuildContext context) =>
            _CaptureMenuSheet(cameraAvailable: controller.canCaptureCamera),
      ),
    );
    if (action == null || !context.mounted) return;

    switch (action) {
      case _CaptureAction.textNote:
        await _composeTextNote(context);
      case _CaptureAction.audioUpload:
        await controller.addUpload(
          CaptureType.audioUpload,
          chooseGrouping: _chooseUploadGrouping,
        );
      case _CaptureAction.imageUpload:
        await controller.addUpload(
          CaptureType.image,
          chooseGrouping: _chooseUploadGrouping,
        );
      case _CaptureAction.videoUpload:
        await controller.addUpload(
          CaptureType.video,
          chooseGrouping: _chooseUploadGrouping,
        );
      case _CaptureAction.takePhoto:
        await controller.capturePhoto();
      case _CaptureAction.recordVideo:
        await controller.captureVideo();
    }
  }

  /// Asked by the controller once the picker returned more than one file.
  /// Reads the live element, not a captured context: the file dialog can
  /// stay open for a long time.
  Future<UploadGrouping?> _chooseUploadGrouping(int fileCount) async {
    if (!mounted) return null;
    return showModalBottomSheet<UploadGrouping>(
      context: context,
      builder: (BuildContext context) => ConsolePaletteScope(
        builder: (BuildContext context) =>
            _UploadGroupingSheet(fileCount: fileCount),
      ),
    );
  }

  Future<void> _pasteCapture() async {
    final pasted = await const ClipboardCaptureReader().read();
    final Set<String> before = controller.recordings
        .map((Recording item) => item.id).toSet();
    if (pasted.file != null && pasted.type != null) {
      final File file = pasted.file!;
      try {
        await controller.addImportedFile(
          file,
          pasted.type!,
          mimeType: pasted.mimeType ?? FilePickerMediaPicker.mimeForPath(file.path),
        );
      } finally {
        if (pasted.temporary) {
          try {
            await file.delete();
          } on FileSystemException {
            // Import already copied the image; temp cleanup is best effort.
          }
        }
      }
    } else if (pasted.text?.trim().isNotEmpty ?? false) {
      await controller.addTextNote(pasted.text!);
    } else {
      return;
    }
    if (!mounted) return;
    for (final Recording item in controller.recordings) {
      if (before.contains(item.id)) continue;
      setState(() => navigationIndex = 0);
      await showCaptureFocusView(
        context,
        controller: controller,
        recordingId: item.id,
      );
      return;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // The text field is written on a short debounce; a window close or a
    // backgrounded phone must not lose the last few keystrokes.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(captureDraft.flush());
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      // Push a capture still waiting out its debounce before the OS may
      // suspend the app. The next launch pushes whatever this could not.
      unawaited(controller.flushPendingSync());
    }
    if (state == AppLifecycleState.resumed) {
      _linuxCamera?.refreshDevices();
      unawaited(controller.refreshCommandOutcomes());
      unawaited(controller.resumeInterruptedProcessing());
      unawaited(_drainInbox());
      unawaited(_drainDecisions());
      unawaited(dailyTriage.runIfDue());
    }
  }

  Future<void> _startTriage() async {
    await dailyTriage.load();
    await dailyTriage.runIfDue();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _decisionTimer?.cancel();
    settings.removeListener(_applySettings);
    projects.removeListener(_applyActiveProject);
    _hermesAvailable.dispose();
    // The OS keeps a registration until it is told otherwise. This cannot be
    // awaited here, so the coordinator sets its `_disposed` flag synchronously
    // and refuses presses landing in the gap before the unregister completes.
    unawaited(shortcutLinks.dispose());
    unawaited(shortcuts.dispose());
    clipboardWatcher.dispose();
    _linuxCamera?.dispose();
    _recordingOverlay.dispose();
    controller.dispose();
    callsController.dispose();
    captureDraft.dispose();
    projects.dispose();
    timer.dispose();
    momentum.dispose();
    dailyConnectionsService.close();
    dailyTriage.dispose();
    dailyTriageService.close();
    priceService.close();
    settings.dispose();
    logs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The palette is put in force *here*, inside the route, and not in
    // `MaterialApp.builder`: that callback never rebuilds the route it already
    // pushed, so activating there leaves the page background following the
    // theme while every card, field and rail keeps the one it was born in.
    // This is also the whole app's single subtree, so one dependency repaints
    // everything.
    return ConsolePaletteScope(
      builder: (BuildContext context) => AnimatedBuilder(
        animation: listenable,
        builder: (BuildContext context, Widget? child) {
          return LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final bool recording = controller.isRecording;
              final bool compact =
                  constraints.maxWidth < Console.compactBreakpoint;
              // The rail is the *third* form of the shell, not a rename of the
              // desktop one: between the two breakpoints the window is a tablet,
              // where a 216 px column would cost the queue more width than the
              // bottom bar costs it height. Reading the width here — rather than
              // from MediaQuery — is what lets a desktop window dragged narrow
              // fall back through all three, and a widget test pick one by
              // sizing its surface.
              final bool wide = constraints.maxWidth >= Console.railBreakpoint;

              final Widget shell = CallbackShortcuts(
                bindings: <ShortcutActivator, VoidCallback>{
                  // Zoom in: Ctrl/Cmd + = or +, plus keypad
                  const SingleActivator(LogicalKeyboardKey.equal, control: true):
                      settings.zoomIn,
                  const SingleActivator(LogicalKeyboardKey.equal, meta: true):
                      settings.zoomIn,
                  const SingleActivator(
                    LogicalKeyboardKey.equal,
                    control: true,
                    shift: true,
                  ): settings.zoomIn,
                  const SingleActivator(
                    LogicalKeyboardKey.equal,
                    meta: true,
                    shift: true,
                  ): settings.zoomIn,
                  const SingleActivator(LogicalKeyboardKey.add, control: true):
                      settings.zoomIn,
                  const SingleActivator(LogicalKeyboardKey.add, meta: true):
                      settings.zoomIn,
                  const SingleActivator(
                    LogicalKeyboardKey.numpadAdd,
                    control: true,
                  ): settings.zoomIn,
                  const SingleActivator(
                    LogicalKeyboardKey.numpadAdd,
                    meta: true,
                  ): settings.zoomIn,

                  // Zoom out: Ctrl/Cmd + -
                  const SingleActivator(LogicalKeyboardKey.minus, control: true):
                      settings.zoomOut,
                  const SingleActivator(LogicalKeyboardKey.minus, meta: true):
                      settings.zoomOut,
                  const SingleActivator(
                    LogicalKeyboardKey.numpadSubtract,
                    control: true,
                  ): settings.zoomOut,
                  const SingleActivator(
                    LogicalKeyboardKey.numpadSubtract,
                    meta: true,
                  ): settings.zoomOut,

                  // Reset zoom: Ctrl/Cmd + 0
                  const SingleActivator(
                    LogicalKeyboardKey.digit0,
                    control: true,
                  ): settings.resetZoom,
                  const SingleActivator(
                    LogicalKeyboardKey.digit0,
                    meta: true,
                  ): settings.resetZoom,
                  const SingleActivator(
                    LogicalKeyboardKey.numpad0,
                    control: true,
                  ): settings.resetZoom,
                  const SingleActivator(
                    LogicalKeyboardKey.numpad0,
                    meta: true,
                  ): settings.resetZoom,
                },
                child: CelebrationOverlay(
                  controller: gamification,
                  child: Scaffold(
                  // No AppBar: each tab draws the design's own header (accent eyebrow +
                  // large title) inside its scroll area, so the title scrolls with the
                  // content instead of sitting in a separate bar above it.
                  body: Row(
                    children: <Widget>[
                      // Outside the Stack, so the rail is a sibling of the page
                      // rather than an overlay on it — a capture card must never
                      // scroll under the navigation. It goes with the bottom bar
                      // while recording for the same reason that one does: the
                      // capture screen is single-purpose.
                      if (wide && !recording) _buildRail(),
                      Expanded(
                        child: Stack(
                          children: <Widget>[
                            // IndexedStack so the Queue tab keeps its search text and filter
                            // while the user visits Models/Logs/Config.
                            //
                            IndexedStack(
                              index: navigationIndex,
                              children: <Widget>[
                                Column(
                                  children: <Widget>[
                                    CaptureDraftBanner(
                                      draft: captureDraft,
                                      picker: controller.mediaPicker,
                                      onSave: controller.saveDraft,
                                    ),
                                    Expanded(
                                      child: QueueTab(
                                        controller: controller,
                                        dailyConnectionsService: dailyConnectionsService,
                                        dailyTriage: dailyTriage,
                                        projects: projects,
                                        initialProjectId:
                                            activeQueueProjectFilterId,
                                        // The amber dot on the Models destination
                                        // already says this, but it says it where
                                        // nobody on a first run is looking. The
                                        // queue is the screen the app opens on and
                                        // the one an unconfigured install leaves
                                        // empty, so the prompt belongs there too.
                                        hasTranscriptionProfile:
                                            settings.activeProfile != null,
                                        onConfigureModels: () => setState(
                                          () => navigationIndex = modelsIndex,
                                        ),
                                          density: settings.queueDensity,
                                          onDensityChanged: settings.setQueueDensity,
                                          sort: settings.queueSort,
                                          onSortChanged: settings.setQueueSort,
                                        onAppendRecording: (String id) =>
                                            _startRecording(appendTo: id),
                                        onRecordNew: _startRecording,
                                        onAppendNote: (String id) =>
                                            _composeTextNote(context, appendTo: id),
                                        onAppendUpload:
                                            (String id, CaptureType type) =>
                                                controller.addUpload(
                                                  type,
                                                  appendTo: id,
                                                ),
                                        // Null until `_bootstrap()`'s database open
                                        // resolves — same nullable resolver shape
                                        // the PRICING section below already reads
                                        // through.
                                        usageRepository: _usageRepository,
                                        storagePrice: settings.storagePrice,
                                        e2ee: widget.e2eeService,
                                        splitRatio: settings.queueSplitRatio,
                                        onSplitRatioChanged:
                                            settings.setQueueSplitRatio,
                                        detailReadingWidth:
                                            settings.detailReadingWidth,
                                        onDetailReadingWidthChanged:
                                            settings.setDetailReadingWidth,
                                        detailMetaWidth: settings.detailMetaWidth,
                                        onDetailMetaWidthChanged:
                                            settings.setDetailMetaWidth,
                                        pageMaxWidth: settings.pageMaxWidth,
                                      ),
                                    ),
                                  ],
                                ),
                                CallsTab(
                                  controller: callsController,
                                  onOpenConfig: () => setState(
                                    () => navigationIndex = configIndex,
                                  ),
                                ),
                                ConsolePageWidth(
                                  maxWidth: settings.pageMaxWidth,
                                  onMaxWidthChanged: settings.setPageMaxWidth,
                                  onResetMaxWidth: () => settings.setPageMaxWidth(
                                    AppSettings.defaultPageMaxWidth,
                                  ),
                                  child: TimerTab(
                                    controller: timer,
                                    settings: settings,
                                    momentum: momentum,
                                  ),
                                ),
                                ConsolePageWidth(
                                  maxWidth: settings.pageMaxWidth,
                                  onMaxWidthChanged: settings.setPageMaxWidth,
                                  onResetMaxWidth: () => settings.setPageMaxWidth(
                                    AppSettings.defaultPageMaxWidth,
                                  ),
                                  child: WorkDashboardTab(
                                    projects: projects,
                                    recordings: controller,
                                    timer: timer,
                                    active: navigationIndex == workIndex,
                                    onNavigateToQueue: (String projectId) {
                                      setState(() {
                                        activeQueueProjectFilterId = projectId;
                                        navigationIndex = queueIndex;
                                      });
                                    },
                                  ),
                                ),
                                ConsolePageWidth(
                                  maxWidth: settings.pageMaxWidth,
                                  onMaxWidthChanged: settings.setPageMaxWidth,
                                  onResetMaxWidth: () => settings.setPageMaxWidth(
                                    AppSettings.defaultPageMaxWidth,
                                  ),
                                  child: ProjectsTab(
                                    controller: projects,
                                      agentJobs:
                                          TerminalLauncher.isSupportedPlatform
                                          ? agentJobs
                                          : null,
                                    recordingsController: controller,
                                    sessionHost: settings.sessionHost,
                                    // Read off the settings controller rather
                                    // than held, on the same rule as the
                                    // transcription and enrichment services:
                                    // an address edited in Config reaches the
                                    // next binding without rebuilding the tab.
                                    commandClient: settings.commandClient,
                                    hermesAvailable: _hermesAvailable.value,
                                    onNavigateToQueue: (String projectId) {
                                      setState(() {
                                        activeQueueProjectFilterId = projectId;
                                        navigationIndex = queueIndex;
                                      });
                                    },
                                  ),
                                ),
                                ConsolePageWidth(
                                  maxWidth: settings.pageMaxWidth,
                                  onMaxWidthChanged: settings.setPageMaxWidth,
                                  onResetMaxWidth: () => settings.setPageMaxWidth(
                                    AppSettings.defaultPageMaxWidth,
                                  ),
                                  child: ClipboardTab(
                                    watcherService: clipboardWatcher,
                                    recordingsController: controller,
                                  ),
                                ),
                                ConsolePageWidth(
                                  maxWidth: settings.pageMaxWidth,
                                  onMaxWidthChanged: settings.setPageMaxWidth,
                                  onResetMaxWidth: () => settings.setPageMaxWidth(
                                    AppSettings.defaultPageMaxWidth,
                                  ),
                                  child: ModelsTab(controller: settings),
                                ),
                                ConsolePageWidth(
                                  maxWidth: settings.pageMaxWidth,
                                  onMaxWidthChanged: settings.setPageMaxWidth,
                                  onResetMaxWidth: () => settings.setPageMaxWidth(
                                    AppSettings.defaultPageMaxWidth,
                                  ),
                                  child: LogsTab(store: logs),
                                ),
                                ConsolePageWidth(
                                  maxWidth: settings.pageMaxWidth,
                                  onMaxWidthChanged: settings.setPageMaxWidth,
                                  onResetMaxWidth: () => settings.setPageMaxWidth(
                                    AppSettings.defaultPageMaxWidth,
                                  ),
                                  child: ConfigTab(
                                    controller: settings,
                                    authController: widget.authController,
                                    e2ee: widget.e2eeService,
                                    syncBinding: widget.syncBinding,
                                    recordingsController: controller,
                                    storagePath: storagePath,
                                    recordingsCount:
                                        controller.recordings.length,
                                    logCount: logs.events.length,
                                    onOpenModels: () => setState(
                                      () => navigationIndex = modelsIndex,
                                    ),
                                    // Reported on in the enrichment-context section: which
                                    // file each repository actually contributes, and which
                                    // paths are wrong. The tab never edits them.
                                    projects: projects.projects,
                                    showShortcuts: _isDesktop,
                                    rejectedShortcuts: rejectedShortcuts,
                                    runWithHotkeysSuspended:
                                        _runWithHotkeysSuspended,
                                    // The backfill: every capture taken before a
                                    // vault was configured, copied across on
                                    // demand. The queue is the recordings
                                    // controller's, so the sweep has to be its
                                    // call rather than the settings tab's.
                                    onMirrorAll: controller.mirrorAll,
                                    // PRICING section. `_usageRepository` is
                                    // null until `_bootstrap()`'s database
                                    // open resolves, so every read here falls
                                    // back to the same "nothing yet" value the
                                    // section would show on a fresh install.
                                    thisMonthUsd:
                                        _usageRepository?.totalSince(
                                          DateTime(
                                            DateTime.now().year,
                                            DateTime.now().month,
                                          ),
                                        ) ??
                                        UsageTotal.none,
                                    allTimeUsd:
                                        _usageRepository?.totalAll() ??
                                        UsageTotal.none,
                                    // Only the source files reach the Storage
                                    // bucket, so the measured media total is
                                    // the whole input to the monthly-rate
                                    // formula.
                                    storageBytes: controller.recordings
                                        .fold<int>(
                                          0,
                                          (int sum, Recording r) =>
                                              sum + r.sizeBytes,
                                        ),
                                    storagePrice: settings.storagePrice,
                                    priceBook: PriceBook(
                                      overrides:
                                          settings.settings.priceOverrides,
                                    ),
                                    models: _usageModels(),
                                    missingRateCounts:
                                        _usageRepository?.missingRateCounts() ??
                                        const <String, MissingRateInfo>{},
                                    unknownQuantityCount:
                                        _usageRepository
                                            ?.unknownQuantityCount() ??
                                        0,
                                    onRateChanged: _onPriceRateChanged,
                                    onRefreshRate: _onRefreshPriceRate,
                                    onBackfillClosures:
                                        controller.backfillClosures,
                                    onExportArchive: backup.export,
                                    onImportArchive: _importArchive,
                                  ),
                                ),
                              ],
                            ),
                            // The compact bar and the rail both carry the capture actions
                            // themselves; only the tablet form in between still needs the
                            // floating dock.
                            if (!compact &&
                                !wide &&
                                navigationIndex == queueIndex &&
                                !recording)
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: CaptureDock(
                                  controller: controller,
                                  onOpenCaptureMenu: () =>
                                      _openCaptureMenu(context),
                                ),
                              ),
                            // Overlaid rather than swapped into the IndexedStack: the Queue
                            // underneath keeps its search text and scroll position for when
                            // the capture finishes.
                            if (recording)
                              Positioned.fill(
                                child: ColoredBox(
                                  color: Console.background,
                                  child: RecordingView(
                                    controller: controller,
                                    projects: projects.projects,
                                    draft: captureDraft,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  // Hidden while recording — the capture screen is a single-purpose
                  // view, and switching tabs mid-take is not a thing to invite.
                  // Also hidden once the rail is up: five destinations with two
                  // homes on one screen is two navigations.
                  bottomNavigationBar: recording || wide
                      ? null
                      : compact
                      ? CaptureNavBar(
                          destinations: <CaptureNavDestination>[
                            for (
                              int index = 0;
                              index < destinations.length;
                              index++
                            )
                              CaptureNavDestination(
                                icon: destinations[index].icon,
                                label: destinations[index].label,
                                shortLabel: destinations[index].shortLabel,
                                warn:
                                    index == modelsIndex &&
                                    settings.activeProfile == null,
                              ),
                          ],
                          selectedIndex: navigationIndex,
                          onSelected: (int value) =>
                              setState(() => navigationIndex = value),
                          busy: controller.isBusy,
                          onRecord: _startRecording,
                          onOpenCaptureMenu: () => _openCaptureMenu(context),
                          onRecordWithCamera: controller.canCaptureCamera
                              ? _recordWithCamera
                              : null,
                        )
                      : _buildDesktopNavigationBar(),
                ),
              ),
            );
              return PasteCaptureShortcut(
                onPaste: () => unawaited(_pasteCapture()),
                child: shell,
              );
          },
          );
        },
      ),
    );
  }

  /// Starts a capture from the Queue, whichever tab the button was pressed on.
  ///
  /// The same rule the hotkey path follows (`ShortcutsCoordinator`'s
  /// `revealQueue`), and for the same reason: the Queue is the only tab that
  /// renders `controller.error`. The capture screen overlays whatever is showing
  /// and then closes itself on the way out — so a save that fails after it
  /// closes reports into an `IndexedStack` layer nobody is looking at, and the
  /// recording is simply gone with no signal at all. The compact bar and the
  /// rail are both reachable from every tab, which is what made this possible;
  /// the floating dock never was, because it is only mounted on the Queue.
  ///
  /// Revealed *before* starting rather than after. The hotkey path is the other
  /// way round — deliberately, because raising the window costs a
  /// window-manager round trip and a record hotkey that spends it first loses
  /// the opening word. A `setState` costs nothing, so there is no word to lose
  /// here, and going first means the reveal still holds if `startRecording`
  /// throws.
  Future<void> _startRecording({String? appendTo}) async {
    if (navigationIndex != queueIndex) {
      setState(() => navigationIndex = queueIndex);
    }
    await controller.startRecording(appendTo: appendTo);
  }

  /// A voice note with the camera on: a video capture instead of an audio one.
  /// Revealed first for the same reason as [_startRecording] — a denied camera
  /// reports through `controller.error`, which only the Queue renders.
  Future<void> _recordWithCamera() async {
    if (navigationIndex != queueIndex) {
      setState(() => navigationIndex = queueIndex);
    }
    await controller.captureVideo(fromVoice: true);
  }

  /// The wide shell's navigation. Built from the same [destinations] list the
  /// compact bar reads, because the list index *is* [navigationIndex] — two
  /// hand-kept copies would let a reorder in one silently repoint every
  /// `setState(() => navigationIndex = …)` in this file.
  Widget _buildRail() {
    final int total = controller.recordings.length;
    // Off the desk, the same count the queue's chip shows (#383).
    final int reviewed = countOffDesk(controller.recordings, DateTime.now());
    return ConsoleNavRail(
      selectedIndex: navigationIndex,
      onSelected: (int value) => setState(() => navigationIndex = value),
      destinations: <RailDestination>[
        for (int index = 0; index < destinations.length; index++)
          RailDestination(
            icon: destinations[index].icon,
            // The rail has the width for a name rather than an all-caps stub,
            // and a 216 px column of shouting labels reads as a wall.
            label: _titleCase(destinations[index].label),
            // Only the Queue gets a count. A destination showing a bare `0`
            // reads as broken; one with no count reads as a plain link.
            count: index == queueIndex
                ? total
                : index == clipboardIndex
                ? clipboardWatcher.items.length
                : null,
            warn: index == modelsIndex && settings.activeProfile == null,
            progress: index == queueIndex && total > 0
                ? reviewed / total
                : null,
          ),
      ],
      reviewed: reviewed,
      total: total,
      expanded: settings.navRailExpanded,
      expandedWidth: settings.navRailWidth,
      onResizeWidth: settings.setNavRailWidth,
      onResetWidth: () => settings.setNavRailWidth(AppSettings.defaultNavRailWidth),
      onToggleExpanded: () =>
          settings.setNavRailExpanded(!settings.navRailExpanded),
      busy: controller.isBusy,
      onRecord: _startRecording,
      onCapture: () => _openCaptureMenu(context),
    );
  }

  static String _titleCase(String value) =>
      value[0] + value.substring(1).toLowerCase();

  Widget _buildDesktopNavigationBar() {
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Console.border)),
      ),
      child: NavigationBar(
        selectedIndex: navigationIndex,
        onDestinationSelected: (int value) {
          setState(() => navigationIndex = value);
        },
        // Built from the same [destinations] list the compact bar and the rail
        // read. It used to be a third, hand-kept copy — which is exactly the
        // shape that lets a destination be added to two of the three forms and
        // silently repoint every index in the file for the one it was not.
        destinations: <NavigationDestination>[
          for (int index = 0; index < destinations.length; index++)
            NavigationDestination(
              icon: index == modelsIndex
                  ? _ProfileBadge(
                      hasActiveProfile: settings.activeProfile != null,
                    )
                  : Icon(destinations[index].icon),
              label: destinations[index].label,
            ),
        ],
      ),
    );
  }
}

/// Amber dot on the Models tab while no provider profile is active, so the
/// "transcription is off" state is visible without opening the tab.
///
/// One icon for both states: the navigation theme already tints it with the accent when
/// selected and dim when not, which is how the design marks the active tab.
class _ProfileBadge extends StatelessWidget {
  const _ProfileBadge({required this.hasActiveProfile});

  final bool hasActiveProfile;

  @override
  Widget build(BuildContext context) {
    const Icon icon = Icon(Icons.memory_rounded);
    if (hasActiveProfile) return icon;

    return Badge(backgroundColor: Console.amber, smallSize: 7, child: icon);
  }
}

enum _CaptureAction {
  textNote,
  audioUpload,
  imageUpload,
  videoUpload,
  takePhoto,
  recordVideo,
}

/// Menu of non-recording capture options, opened from the note button on the
/// capture dock. Recording audio stays on its own dedicated button.
/// Separate captures or one capture, for an import of [fileCount] files.
/// Same shell as [_CaptureMenuSheet]; the two rows state what each choice
/// produces so the queue afterwards holds no surprise.
class _UploadGroupingSheet extends StatelessWidget {
  const _UploadGroupingSheet({required this.fileCount});

  final int fileCount;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Console.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(
          top: BorderSide(color: Console.borderStrong),
          left: BorderSide(color: Console.borderStrong),
          right: BorderSide(color: Console.borderStrong),
        ),
      ),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const SizedBox(height: 12),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Console.borderStrong,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 8),
            ListTile(
              leading: ConsoleIconTile(
                icon: Icons.view_agenda_outlined,
                size: 36,
              ),
              title: Text(
                '$fileCount separate captures',
                style: ConsoleText.cardTitle,
              ),
              subtitle: Text(
                'one card and one transcript each',
                style: ConsoleText.micro,
              ),
              onTap: () => Navigator.pop(context, UploadGrouping.separate),
            ),
            ListTile(
              leading: ConsoleIconTile(icon: Icons.merge_outlined, size: 36),
              title: Text('One capture', style: ConsoleText.cardTitle),
              subtitle: Text(
                'first file plus ${fileCount - 1} fragments · one transcript',
                style: ConsoleText.micro,
              ),
              onTap: () => Navigator.pop(context, UploadGrouping.single),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

class _CaptureMenuSheet extends StatelessWidget {
  const _CaptureMenuSheet({required this.cameraAvailable});

  final bool cameraAvailable;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Console.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(
          top: BorderSide(color: Console.borderStrong),
          left: BorderSide(color: Console.borderStrong),
          right: BorderSide(color: Console.borderStrong),
        ),
      ),
      // The rows are ListTiles, which paint their ink on the nearest Material.
      // Without one of their own that is the sheet's, underneath this
      // container's fill — so the splash is hidden and debug builds assert.
      child: Material(
        type: MaterialType.transparency,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(height: 12),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Console.borderStrong,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 8),
              _row(
                context,
                Icons.description_outlined,
                'New text note',
                'typed · passthrough',
                _CaptureAction.textNote,
              ),
              _row(
                context,
                Icons.audio_file_outlined,
                'Upload audio',
                'transcribed',
                _CaptureAction.audioUpload,
              ),
              _row(
                context,
                Icons.image_outlined,
                'Upload image',
                'OCR',
                _CaptureAction.imageUpload,
              ),
              _row(
                context,
                Icons.movie_outlined,
                'Upload video',
                'audio track · transcribed',
                _CaptureAction.videoUpload,
              ),
              if (cameraAvailable) ...<Widget>[
                _row(
                  context,
                  Icons.photo_camera_outlined,
                  'Take photo',
                  'camera · OCR',
                  _CaptureAction.takePhoto,
                ),
                _row(
                  context,
                  Icons.videocam_outlined,
                  'Record video',
                  'camera · audio track transcribed',
                  _CaptureAction.recordVideo,
                ),
              ],
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(
    BuildContext context,
    IconData icon,
    String label,
    String hint,
    _CaptureAction action,
  ) {
    return ListTile(
      leading: ConsoleIconTile(icon: icon, size: 36),
      title: Text(label, style: ConsoleText.cardTitle),
      // States which processor the item will land in — the same fact the card
      // will show afterwards, so the choice is not a guess.
      subtitle: Text(hint, style: ConsoleText.micro),
      onTap: () => Navigator.pop(context, action),
    );
  }
}
