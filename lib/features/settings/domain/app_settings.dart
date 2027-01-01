import '../../costs/domain/model_price.dart';
import '../../costs/domain/price_book.dart';
import '../../enrichment/domain/enrichment_defaults.dart';
import '../../projects/domain/project.dart';
import '../../recordings/domain/note_vault.dart';
import '../../shortcuts/domain/hotkey_binding.dart';
import '../../shortcuts/domain/shortcut_action.dart';
import '../../timer/domain/alarm_sound.dart';
import '../../timer/domain/timer_defaults.dart';
import 'animation_speed.dart';
import 'app_theme_mode.dart';
import 'audio_config.dart';
import 'provider_profile.dart';
import 'queue_density.dart';
import 'queue_sort.dart';
import 'session_host.dart';
import 'token_cipher.dart';

class AppSettings {
  const AppSettings({
    this.profiles = const <ProviderProfile>[],
    this.activeProfileId,
    this.activeEnrichmentProfileId,
    this.activeLiveProfileId,
    String? enrichmentInstructions,
    this.soulPath,
    this.prioritiesPath,
    this.primaryAgent,
    this.dispatcherDevice = false,
    this.autoCleanup = false,
    this.autoInstruction = true,
    this.asrGlossary = '',
    this.embeddingModel,
    this.audio = AudioConfig.defaults,
    this.themeMode = AppThemeMode.system,
    this.textScale = defaultTextScale,
    this.queueDensity = QueueDensity.compact,
    this.queueSort = QueueSort.priority,
    this.animationSpeed = AnimationSpeed.calm,
    this.sessionHost = SessionHost.herdr,
    this.navRailExpanded = false,
    this.navRailWidth = defaultNavRailWidth,
    this.queueSplitRatio = defaultQueueSplitRatio,
    this.detailReadingWidth = defaultDetailReadingWidth,
    this.detailMetaWidth = defaultDetailMetaWidth,
    this.pageMaxWidth = defaultPageMaxWidth,
    this.vaultPath,
    this.vaultFolder = VaultDefaults.folder,
    this.vaultCopySources = true,
    this.callsIndexPath,
    this.callsDir,
    this.callsLiveDir,
    this.callsArchiveDir,
    this.callsWebSearchUrl,
    this.clipboardRetentionDays = 30,
    this.syncClipboard = false,
    this.timerMinutes = TimerDefaults.defaultMinutes,
    this.timerAlarm = AlarmSound.fallback,
    this.commandBaseUrl,
    this.commandToken,
    this.s3Endpoint,
    this.s3Bucket,
    this.s3Region,
    this.s3AccessKeyId,
    this.s3SecretAccessKey,
    this.s3Prefix,
    this.syncDeviceId,
    this.priceOverrides = const <String, ModelPrice>{},
    StoragePrice? storagePrice,
    Map<ShortcutAction, HotkeyBinding>? shortcuts,
  }) : _enrichmentInstructions = enrichmentInstructions,
       _storagePrice = storagePrice,
       _shortcuts = shortcuts;

  static const AppSettings empty = AppSettings();

  static const double defaultTextScale = 1.0;
  static const double minTextScale = 0.75;
  static const double maxTextScale = 2.0;

  static double clampTextScale(double value) {
    final double clamped = value.clamp(minTextScale, maxTextScale);
    return double.parse(clamped.toStringAsFixed(2));
  }

  static const double defaultNavRailWidth = 216.0;
  static const double minNavRailWidth = 168.0;
  static const double maxNavRailWidth = 340.0;

  static double clampNavRailWidth(double value) =>
      value.clamp(minNavRailWidth, maxNavRailWidth).roundToDouble();

  static const double defaultQueueSplitRatio = 0.52;
  static const double minQueueSplitRatio = 0.25;
  static const double maxQueueSplitRatio = 0.75;

  static double clampQueueSplitRatio(double value) {
    final double clamped = value.clamp(minQueueSplitRatio, maxQueueSplitRatio);
    return double.parse(clamped.toStringAsFixed(2));
  }

  static const double defaultDetailReadingWidth = 680.0;
  static const double minDetailReadingWidth = 480.0;
  static const double maxDetailReadingWidth = 1200.0;

  static double clampDetailReadingWidth(double value) =>
      value.clamp(minDetailReadingWidth, maxDetailReadingWidth).roundToDouble();

  static const double defaultDetailMetaWidth = 300.0;
  static const double minDetailMetaWidth = 220.0;
  static const double maxDetailMetaWidth = 480.0;

  static double clampDetailMetaWidth(double value) =>
      value.clamp(minDetailMetaWidth, maxDetailMetaWidth).roundToDouble();

  static const double defaultPageMaxWidth = 960.0;
  static const double minPageMaxWidth = 680.0;
  static const double maxPageMaxWidth = 1600.0;

  static double clampPageMaxWidth(double value) =>
      value.clamp(minPageMaxWidth, maxPageMaxWidth).roundToDouble();

  final List<ProviderProfile> profiles;
  final String? activeProfileId;
  final String? activeEnrichmentProfileId;
  final String? activeLiveProfileId;

  ProviderProfile? get activeProfile {
    final String? id = activeProfileId;
    if (id == null) return null;
    for (final ProviderProfile p in profiles) {
      if (p.id == id) return p;
    }
    return null;
  }

  ProviderProfile? get activeEnrichmentProfile {
    final String? id = activeEnrichmentProfileId;
    if (id == null) return null;
    for (final ProviderProfile p in profiles) {
      if (p.id == id) return p;
    }
    return null;
  }

  ProviderProfile? get activeLiveProfile {
    final String? id = activeLiveProfileId;
    if (id == null) return null;
    for (final ProviderProfile p in profiles) {
      if (p.id == id) return p;
    }
    return null;
  }

  final String? _enrichmentInstructions;

  String get enrichmentInstructions =>
      _enrichmentInstructions ?? EnrichmentProfileDefaults.text;

  bool get hasCustomEnrichmentInstructions => _enrichmentInstructions != null;

  /// A markdown file whose text replaces [enrichmentInstructions] as the
  /// user's soul, or null for the typed profile alone. Device-local, like
  /// [vaultPath]: a path means nothing on another machine. When the file is
  /// missing or unreadable the typed profile still stands in, so clearing this
  /// is never required to recover.
  final String? soulPath;

  /// A markdown note of the user's current priorities, sent beside the soul and
  /// recorded (as a count only) with each routing decision. Null means none is
  /// configured. Device-local, like [soulPath]; only the path is stored, never
  /// the note's text.
  final String? prioritiesPath;

  /// The coding agent this device prefers for a handoff when a project names no
  /// default of its own. Null means no preference. Device-local like
  /// [prioritiesPath] and never synced; the key stays out of the JSON while
  /// null, so a file that never set it is unchanged.
  final AgentKind? primaryAgent;

  /// Whether this device is the one that pulls the cloud on a timer and
  /// finishes captures other devices left unfinished (#553). Device-local and
  /// never synced; the key stays out of the JSON while false.
  final bool dispatcherDevice;

  /// Whether every finished speech or OCR capture gets a clean-up proposal
  /// (#258). Off by default — it is one more model call per capture — and
  /// written only when on, so a file that never touched it is unchanged.
  final bool autoCleanup;

  /// Whether every finished speech or OCR capture is rewritten as an
  /// instruction that then replaces the raw transcript on the clipboard
  /// (#281). On by default — it is the reason to dictate a task at all — and
  /// written only when off, so a file that never touched it is unchanged.
  final bool autoInstruction;

  /// Terms the speech recogniser gets wrong, as free text — `Claude Code
  /// (heard as "cloud code")`. Sent with the instruction pass as reference
  /// material. Absent from the JSON while blank.
  final String asrGlossary;

  /// The model asked for embeddings on the enrichment profile's endpoint, or
  /// null when related captures are off (#272). Absent from the JSON while
  /// null, so a file that never set it is unchanged.
  final String? embeddingModel;

  final AudioConfig audio;
  final AppThemeMode themeMode;
  final double textScale;

  /// Row height in the Queue's master list. Written only when it is not the
  /// default, so a file that never touched it serialises exactly as before.
  final QueueDensity queueDensity;

  /// The Queue's list order, kept across restarts. Written only when it is not
  /// the default (focus order), like [queueDensity].
  final QueueSort queueSort;
  /// Speed of the processing scene. Written only when it is not the default,
  /// so a file that never touched it serialises exactly as before.
  final AnimationSpeed animationSpeed;

  /// Where a windowed agent handoff opens. Written only when it is not the
  /// default, so a file that never touched it serialises exactly as before.
  final SessionHost sessionHost;

  /// Whether the wide shell's rail shows labels (220 px) or icons only
  /// (64 px, the default). Written only when expanded.
  final bool navRailExpanded;

  /// Desktop sidebar width when expanded. Clamped to [minNavRailWidth]..[maxNavRailWidth].
  final double navRailWidth;

  /// Split ratio of the Queue master list in master-detail layout.
  final double queueSplitRatio;

  /// Maximum reading measure for capture details and transcript.
  final double detailReadingWidth;

  /// Width of the metadata column in wide detail view.
  final double detailMetaWidth;

  /// Maximum centered width of tab content on desktop.
  final double pageMaxWidth;

  bool get hasCustomLayoutSizes =>
      navRailWidth != defaultNavRailWidth ||
      queueSplitRatio != defaultQueueSplitRatio ||
      detailReadingWidth != defaultDetailReadingWidth ||
      detailMetaWidth != defaultDetailMetaWidth ||
      pageMaxWidth != defaultPageMaxWidth;
  final String? vaultPath;
  final String vaultFolder;
  final bool vaultCopySources;

  /// Device-local `augustyniak-calls` locations and optional JSON search URL.
  /// Never synced; omitted from JSON while null.
  final String? callsIndexPath;
  final String? callsDir;
  final String? callsLiveDir;
  final String? callsArchiveDir;
  final String? callsWebSearchUrl;

  /// Days a clipboard entry is kept before the watcher prunes it (#302); 0
  /// keeps everything. Capped at [maxClipboardRetentionDays].
  final int clipboardRetentionDays;

  /// A hundred years. `Duration(days: n)` wraps its int64 microseconds past
  /// about 106 million days, and a wrapped window is negative: the cutoff
  /// lands in the future and the prune deletes every entry. A hand-typed
  /// `999999999` must not be able to do that.
  static const int maxClipboardRetentionDays = 36500;

  /// Whether clipboard rows ride the metadata sync (#302). Off by default: a
  /// clipboard holds whatever was last copied, passwords included, and E2EE is
  /// per-account opt-in.
  final bool syncClipboard;

  bool get mirrorsToVault => (vaultPath ?? '').trim().isNotEmpty;

  final int timerMinutes;
  final AlarmSound timerAlarm;

  Duration get timerDuration =>
      TimerDefaults.clamp(Duration(minutes: timerMinutes));

  /// The Command aggregator's base address, and the fleet token that reaches
  /// it. Both null until the user configures them, which is the normal state:
  /// with no control plane the app behaves exactly as it did before.
  ///
  /// The token is sealed at the `SettingsRepository` boundary like every other
  /// token here — AES-256-GCM under the OS keyring, `enc:v1:` on disk — so this
  /// field always holds plaintext in memory and never does on disk when a key
  /// store is available.
  final String? commandBaseUrl;
  final String? commandToken;

  /// A uuid generated once and persisted here, never rederived — the
  /// `devices` row a Supabase sync run upserts is keyed on it, and a value
  /// that changed between runs would look like a device reinstall to the
  /// server on every launch.
  final String? syncDeviceId;

  /// The fleet token as a request header may carry it.
  ///
  /// A blob that no longer decrypts is preserved verbatim in [commandToken] —
  /// it recovers the moment the key store does — but it must never reach the
  /// wire, where it would be sent as a literal `enc:v1:…` string and answered
  /// with a 401 that says nothing about the real cause. Same rule, and the same
  /// reason, as `ProviderProfile.usableBearerToken`.
  String? get usableCommandToken {
    final String token = commandToken?.trim() ?? '';
    if (token.isEmpty || TokenCipher.isSealed(token)) return null;
    return token;
  }

  final String? s3Endpoint;
  final String? s3Bucket;
  final String? s3Region;
  final String? s3AccessKeyId;
  final String? s3SecretAccessKey;
  final String? s3Prefix;

  bool get hasCustomS3Storage =>
      (s3Endpoint ?? '').trim().isNotEmpty &&
      (s3Bucket ?? '').trim().isNotEmpty &&
      (s3AccessKeyId ?? '').trim().isNotEmpty &&
      (s3SecretAccessKey ?? '').trim().isNotEmpty;

  String? get usableS3SecretAccessKey {
    final String token = s3SecretAccessKey?.trim() ?? '';
    if (token.isEmpty || TokenCipher.isSealed(token)) return null;
    return token;
  }

  /// **Only what the user changed.** The shipped table lives in
  /// `PriceBookDefaults`, so a later build can correct a provider's price for
  /// everyone who never edited it. Written to disk only when non-empty.
  final Map<String, ModelPrice> priceOverrides;

  /// Private and nullable for the same reason `_shortcuts` is: absent means
  /// "never configured, use the shipped defaults", while present is
  /// authoritative *including a deliberate zero*.
  final StoragePrice? _storagePrice;

  StoragePrice get storagePrice => _storagePrice ?? StoragePrice.defaults;

  bool get hasCustomStoragePrice => _storagePrice != null;

  final Map<ShortcutAction, HotkeyBinding>? _shortcuts;

  Map<ShortcutAction, HotkeyBinding> get shortcuts {
    final Map<ShortcutAction, HotkeyBinding>? stored = _shortcuts;
    if (stored == null) return ShortcutDefaults.bindings;
    return Map<ShortcutAction, HotkeyBinding>.unmodifiable(stored);
  }

  bool get hasCustomShortcuts => _shortcuts != null;

  AppSettings copyWith({
    List<ProviderProfile>? profiles,
    String? activeProfileId,
    bool clearActiveProfileId = false,
    String? activeEnrichmentProfileId,
    bool clearActiveEnrichmentProfileId = false,
    String? activeLiveProfileId,
    bool clearActiveLiveProfileId = false,
    String? enrichmentInstructions,
    bool resetEnrichmentInstructions = false,
    String? soulPath,
    bool clearSoulPath = false,
    String? prioritiesPath,
    bool clearPrioritiesPath = false,
    AgentKind? primaryAgent,
    bool clearPrimaryAgent = false,
    bool? dispatcherDevice,
    bool? autoCleanup,
    bool? autoInstruction,
    String? asrGlossary,
    String? embeddingModel,
    bool clearEmbeddingModel = false,
    AudioConfig? audio,
    AppThemeMode? themeMode,
    double? textScale,
    bool resetTextScale = false,
    QueueDensity? queueDensity,
    QueueSort? queueSort,
    AnimationSpeed? animationSpeed,
    SessionHost? sessionHost,
    bool? navRailExpanded,
    double? navRailWidth,
    bool resetNavRailWidth = false,
    double? queueSplitRatio,
    bool resetQueueSplitRatio = false,
    double? detailReadingWidth,
    bool resetDetailReadingWidth = false,
    double? detailMetaWidth,
    bool resetDetailMetaWidth = false,
    double? pageMaxWidth,
    bool resetPageMaxWidth = false,
    String? vaultPath,
    bool clearVaultPath = false,
    String? vaultFolder,
    bool? vaultCopySources,
    String? callsIndexPath,
    bool clearCallsIndexPath = false,
    String? callsDir,
    bool clearCallsDir = false,
    String? callsLiveDir,
    bool clearCallsLiveDir = false,
    String? callsArchiveDir,
    bool clearCallsArchiveDir = false,
    String? callsWebSearchUrl,
    bool clearCallsWebSearchUrl = false,
    int? clipboardRetentionDays,
    bool? syncClipboard,
    int? timerMinutes,
    AlarmSound? timerAlarm,
    String? commandBaseUrl,
    bool clearCommandBaseUrl = false,
    String? commandToken,
    bool clearCommandToken = false,
    String? s3Endpoint,
    bool clearS3Endpoint = false,
    String? s3Bucket,
    bool clearS3Bucket = false,
    String? s3Region,
    bool clearS3Region = false,
    String? s3AccessKeyId,
    bool clearS3AccessKeyId = false,
    String? s3SecretAccessKey,
    bool clearS3SecretAccessKey = false,
    String? s3Prefix,
    bool clearS3Prefix = false,
    String? syncDeviceId,
    Map<String, ModelPrice>? priceOverrides,
    StoragePrice? storagePrice,
    bool clearStoragePrice = false,
    Map<ShortcutAction, HotkeyBinding>? shortcuts,
    bool resetShortcuts = false,
  }) {
    return AppSettings(
      profiles: profiles ?? this.profiles,
      activeProfileId: clearActiveProfileId
          ? null
          : (activeProfileId ?? this.activeProfileId),
      activeEnrichmentProfileId: clearActiveEnrichmentProfileId
          ? null
          : (activeEnrichmentProfileId ?? this.activeEnrichmentProfileId),
      activeLiveProfileId: clearActiveLiveProfileId
          ? null
          : (activeLiveProfileId ?? this.activeLiveProfileId),
      enrichmentInstructions: resetEnrichmentInstructions
          ? null
          : (enrichmentInstructions ?? _enrichmentInstructions),
      soulPath: clearSoulPath ? null : (soulPath ?? this.soulPath),
      prioritiesPath: clearPrioritiesPath
          ? null
          : (prioritiesPath ?? this.prioritiesPath),
      primaryAgent: clearPrimaryAgent
          ? null
          : (primaryAgent ?? this.primaryAgent),
      dispatcherDevice: dispatcherDevice ?? this.dispatcherDevice,
      autoCleanup: autoCleanup ?? this.autoCleanup,
      autoInstruction: autoInstruction ?? this.autoInstruction,
      asrGlossary: asrGlossary ?? this.asrGlossary,
      embeddingModel: clearEmbeddingModel
          ? null
          : (embeddingModel ?? this.embeddingModel),
      audio: audio ?? this.audio,
      themeMode: themeMode ?? this.themeMode,
      textScale: resetTextScale
          ? defaultTextScale
          : (textScale != null ? clampTextScale(textScale) : this.textScale),
      queueDensity: queueDensity ?? this.queueDensity,
      queueSort: queueSort ?? this.queueSort,
      animationSpeed: animationSpeed ?? this.animationSpeed,
      sessionHost: sessionHost ?? this.sessionHost,
      navRailExpanded: navRailExpanded ?? this.navRailExpanded,
      navRailWidth: resetNavRailWidth
          ? defaultNavRailWidth
          : (navRailWidth != null
              ? clampNavRailWidth(navRailWidth)
              : this.navRailWidth),
      queueSplitRatio: resetQueueSplitRatio
          ? defaultQueueSplitRatio
          : (queueSplitRatio != null
              ? clampQueueSplitRatio(queueSplitRatio)
              : this.queueSplitRatio),
      detailReadingWidth: resetDetailReadingWidth
          ? defaultDetailReadingWidth
          : (detailReadingWidth != null
              ? clampDetailReadingWidth(detailReadingWidth)
              : this.detailReadingWidth),
      detailMetaWidth: resetDetailMetaWidth
          ? defaultDetailMetaWidth
          : (detailMetaWidth != null
              ? clampDetailMetaWidth(detailMetaWidth)
              : this.detailMetaWidth),
      pageMaxWidth: resetPageMaxWidth
          ? defaultPageMaxWidth
          : (pageMaxWidth != null
              ? clampPageMaxWidth(pageMaxWidth)
              : this.pageMaxWidth),
      vaultPath: clearVaultPath ? null : (vaultPath ?? this.vaultPath),
      vaultFolder: vaultFolder ?? this.vaultFolder,
      vaultCopySources: vaultCopySources ?? this.vaultCopySources,
      callsIndexPath: clearCallsIndexPath
          ? null
          : (callsIndexPath ?? this.callsIndexPath),
      callsDir: clearCallsDir ? null : (callsDir ?? this.callsDir),
      callsLiveDir: clearCallsLiveDir
          ? null
          : (callsLiveDir ?? this.callsLiveDir),
      callsArchiveDir: clearCallsArchiveDir
          ? null
          : (callsArchiveDir ?? this.callsArchiveDir),
      callsWebSearchUrl: clearCallsWebSearchUrl
          ? null
          : (callsWebSearchUrl ?? this.callsWebSearchUrl),
      clipboardRetentionDays:
          clipboardRetentionDays ?? this.clipboardRetentionDays,
      syncClipboard: syncClipboard ?? this.syncClipboard,
      timerMinutes: timerMinutes ?? this.timerMinutes,
      timerAlarm: timerAlarm ?? this.timerAlarm,
      commandBaseUrl: clearCommandBaseUrl
          ? null
          : (commandBaseUrl ?? this.commandBaseUrl),
      commandToken: clearCommandToken
          ? null
          : (commandToken ?? this.commandToken),
      s3Endpoint: clearS3Endpoint ? null : (s3Endpoint ?? this.s3Endpoint),
      s3Bucket: clearS3Bucket ? null : (s3Bucket ?? this.s3Bucket),
      s3Region: clearS3Region ? null : (s3Region ?? this.s3Region),
      s3AccessKeyId: clearS3AccessKeyId ? null : (s3AccessKeyId ?? this.s3AccessKeyId),
      s3SecretAccessKey: clearS3SecretAccessKey ? null : (s3SecretAccessKey ?? this.s3SecretAccessKey),
      s3Prefix: clearS3Prefix ? null : (s3Prefix ?? this.s3Prefix),
      syncDeviceId: syncDeviceId ?? this.syncDeviceId,
      priceOverrides: priceOverrides ?? this.priceOverrides,
      storagePrice: clearStoragePrice
          ? null
          : (storagePrice ?? _storagePrice),
      shortcuts: resetShortcuts ? null : (shortcuts ?? _shortcuts),
    );
  }

  Map<String, dynamic> toJson() {
    final Map<ShortcutAction, HotkeyBinding>? stored = _shortcuts;
    return <String, dynamic>{
      'profiles': profiles
          .map((ProviderProfile item) => item.toJson())
          .toList(),
      'activeProfileId': activeProfileId,
      'activeEnrichmentProfileId': activeEnrichmentProfileId,
      'activeLiveProfileId': activeLiveProfileId,
      'audio': audio.toJson(),
      'themeMode': themeMode.name,
      if (textScale != defaultTextScale) 'textScale': textScale,
      if (queueDensity != QueueDensity.compact)
        'queueDensity': queueDensity.name,
      if (queueSort != QueueSort.priority) 'queueSort': queueSort.name,
      if (animationSpeed != AnimationSpeed.calm)
        'animationSpeed': animationSpeed.name,
      if (sessionHost != SessionHost.herdr) 'sessionHost': sessionHost.name,
      if (navRailExpanded) 'navRailExpanded': true,
      if (navRailWidth != defaultNavRailWidth) 'navRailWidth': navRailWidth,
      if (queueSplitRatio != defaultQueueSplitRatio)
        'queueSplitRatio': queueSplitRatio,
      if (detailReadingWidth != defaultDetailReadingWidth)
        'detailReadingWidth': detailReadingWidth,
      if (detailMetaWidth != defaultDetailMetaWidth)
        'detailMetaWidth': detailMetaWidth,
      if (pageMaxWidth != defaultPageMaxWidth) 'pageMaxWidth': pageMaxWidth,
      'timerMinutes': timerMinutes,
      'timerAlarm': timerAlarm.name,
      if (commandBaseUrl != null) 'commandBaseUrl': commandBaseUrl,
      if (commandToken != null) 'commandToken': commandToken,
      if (s3Endpoint != null && s3Endpoint!.trim().isNotEmpty) 's3Endpoint': s3Endpoint,
      if (s3Bucket != null && s3Bucket!.trim().isNotEmpty) 's3Bucket': s3Bucket,
      if (s3Region != null && s3Region!.trim().isNotEmpty) 's3Region': s3Region,
      if (s3AccessKeyId != null && s3AccessKeyId!.trim().isNotEmpty) 's3AccessKeyId': s3AccessKeyId,
      if (s3SecretAccessKey != null && s3SecretAccessKey!.trim().isNotEmpty) 's3SecretAccessKey': s3SecretAccessKey,
      if (s3Prefix != null && s3Prefix!.trim().isNotEmpty) 's3Prefix': s3Prefix,
      if (syncDeviceId != null) 'syncDeviceId': syncDeviceId,
      'clipboardRetentionDays': clipboardRetentionDays,
      'syncClipboard': syncClipboard,
      if (vaultPath != null) ...<String, dynamic>{
        'vaultPath': vaultPath,
        'vaultFolder': vaultFolder,
        'vaultCopySources': vaultCopySources,
      },
      if (callsIndexPath != null) 'callsIndexPath': callsIndexPath,
      if (callsDir != null) 'callsDir': callsDir,
      if (callsLiveDir != null) 'callsLiveDir': callsLiveDir,
      if (callsArchiveDir != null) 'callsArchiveDir': callsArchiveDir,
      if (callsWebSearchUrl != null) 'callsWebSearchUrl': callsWebSearchUrl,
      if (_enrichmentInstructions != null)
        'enrichmentInstructions': _enrichmentInstructions,
      if (soulPath != null) 'soulPath': soulPath,
      if (prioritiesPath != null) 'prioritiesPath': prioritiesPath,
      if (primaryAgent != null) 'primaryAgent': primaryAgent!.name,
      if (dispatcherDevice) 'dispatcherDevice': true,
      if (autoCleanup) 'autoCleanup': true,
      if (!autoInstruction) 'autoInstruction': false,
      if (asrGlossary.trim().isNotEmpty) 'asrGlossary': asrGlossary,
      if (embeddingModel != null) 'embeddingModel': embeddingModel,
      if (priceOverrides.isNotEmpty)
        'priceOverrides': <String, dynamic>{
          for (final MapEntry<String, ModelPrice> entry
              in priceOverrides.entries)
            entry.key: entry.value.toJson(),
        },
      if (_storagePrice != null) 'storagePrice': _storagePrice.toJson(),
      if (stored != null)
        'shortcuts': <String, dynamic>{
          for (final MapEntry<ShortcutAction, HotkeyBinding> entry
              in stored.entries)
            entry.key.name: entry.value.toJson(),
        },
    };
  }

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final dynamic rawProfiles = json['profiles'];
    final List<ProviderProfile> profiles = rawProfiles is List<dynamic>
        ? rawProfiles
              .whereType<Map<String, dynamic>>()
              .map(ProviderProfile.fromJson)
              .toList()
        : <ProviderProfile>[];

    final dynamic rawShortcuts = json['shortcuts'];
    Map<ShortcutAction, HotkeyBinding>? shortcuts;
    if (rawShortcuts is Map<String, dynamic>) {
      shortcuts = <ShortcutAction, HotkeyBinding>{};
      for (final MapEntry<String, dynamic> entry in rawShortcuts.entries) {
        final ShortcutAction? action = ShortcutAction.fromName(entry.key);
        final dynamic value = entry.value;
        if (action == null || value is! Map<String, dynamic>) continue;
        final HotkeyBinding? binding = HotkeyBinding.fromJson(value);
        if (binding != null) shortcuts[action] = binding;
      }
    }

    final dynamic rawPrices = json['priceOverrides'];
    final Map<String, ModelPrice> priceOverrides = <String, ModelPrice>{};
    if (rawPrices is Map<String, dynamic>) {
      for (final MapEntry<String, dynamic> entry in rawPrices.entries) {
        final dynamic value = entry.value;
        if (value is! Map<String, dynamic>) continue;
        priceOverrides[entry.key] = ModelPrice.fromJson(value);
      }
    }

    // A `storagePrice` map written before #202 holds the R2 and Turso rates
    // and nothing this build prices by. Reading it as a custom price would
    // pin the install to the shipped default with `hasCustomStoragePrice`
    // claiming the user chose it, so it reads as absent and the next write
    // drops it, the same way the retired `turso*` / `r2*` fields are dropped.
    final dynamic rawStorage = json['storagePrice'];
    final StoragePrice? storagePrice =
        rawStorage is Map<String, dynamic> &&
            StoragePrice.isReadable(rawStorage)
        ? StoragePrice.fromJson(rawStorage)
        : null;

    final dynamic rawAudio = json['audio'];
    return AppSettings(
      profiles: profiles,
      activeProfileId: json['activeProfileId'] is String
          ? json['activeProfileId'] as String
          : null,
      activeEnrichmentProfileId: json['activeEnrichmentProfileId'] is String
          ? json['activeEnrichmentProfileId'] as String
          : null,
      activeLiveProfileId: json['activeLiveProfileId'] is String
          ? json['activeLiveProfileId'] as String
          : null,
      enrichmentInstructions: json['enrichmentInstructions'] is String
          ? json['enrichmentInstructions'] as String
          : null,
      audio: rawAudio is Map<String, dynamic>
          ? AudioConfig.fromJson(rawAudio)
          : AudioConfig.defaults,
      themeMode: AppThemeMode.fromName(
        json['themeMode'] is String ? json['themeMode'] as String : null,
      ),
      textScale: json['textScale'] is num
          ? AppSettings.clampTextScale((json['textScale'] as num).toDouble())
          : AppSettings.defaultTextScale,
      queueDensity: QueueDensity.fromName(
        json['queueDensity'] is String ? json['queueDensity'] as String : null,
      ),
      queueSort: QueueSort.fromName(
        json['queueSort'] is String ? json['queueSort'] as String : null,
      ),
      animationSpeed: AnimationSpeed.fromName(
        json['animationSpeed'] is String
            ? json['animationSpeed'] as String
            : null,
      ),
      sessionHost: SessionHost.fromName(
        json['sessionHost'] is String ? json['sessionHost'] as String : null,
      ),
      navRailExpanded: json['navRailExpanded'] == true,
      navRailWidth: json['navRailWidth'] is num
          ? AppSettings.clampNavRailWidth(
              (json['navRailWidth'] as num).toDouble(),
            )
          : AppSettings.defaultNavRailWidth,
      queueSplitRatio: json['queueSplitRatio'] is num
          ? AppSettings.clampQueueSplitRatio(
              (json['queueSplitRatio'] as num).toDouble(),
            )
          : AppSettings.defaultQueueSplitRatio,
      detailReadingWidth: json['detailReadingWidth'] is num
          ? AppSettings.clampDetailReadingWidth(
              (json['detailReadingWidth'] as num).toDouble(),
            )
          : AppSettings.defaultDetailReadingWidth,
      detailMetaWidth: json['detailMetaWidth'] is num
          ? AppSettings.clampDetailMetaWidth(
              (json['detailMetaWidth'] as num).toDouble(),
            )
          : AppSettings.defaultDetailMetaWidth,
      pageMaxWidth: json['pageMaxWidth'] is num
          ? AppSettings.clampPageMaxWidth(
              (json['pageMaxWidth'] as num).toDouble(),
            )
          : AppSettings.defaultPageMaxWidth,
      autoCleanup: json['autoCleanup'] == true,
      autoInstruction: json['autoInstruction'] != false,
      asrGlossary: json['asrGlossary'] is String
          ? json['asrGlossary'] as String
          : '',
      embeddingModel:
          json['embeddingModel'] is String &&
              (json['embeddingModel'] as String).trim().isNotEmpty
          ? (json['embeddingModel'] as String).trim()
          : null,
      soulPath: json['soulPath'] is String
          ? json['soulPath'] as String
          : null,
      prioritiesPath: json['prioritiesPath'] is String
          ? json['prioritiesPath'] as String
          : null,
      primaryAgent: json['primaryAgent'] is String
          ? AgentKind.fromName(json['primaryAgent'] as String)
          : null,
      dispatcherDevice: json['dispatcherDevice'] == true,
      vaultPath: json['vaultPath'] is String
          ? json['vaultPath'] as String
          : null,
      vaultFolder: json['vaultFolder'] is String
          ? json['vaultFolder'] as String
          : VaultDefaults.folder,
      vaultCopySources: json['vaultCopySources'] is bool
          ? json['vaultCopySources'] as bool
          : true,
      callsIndexPath: _nonEmptyString(json['callsIndexPath']),
      callsDir: _nonEmptyString(json['callsDir']),
      callsLiveDir: _nonEmptyString(json['callsLiveDir']),
      callsArchiveDir: _nonEmptyString(json['callsArchiveDir']),
      callsWebSearchUrl: _nonEmptyString(json['callsWebSearchUrl']),
      clipboardRetentionDays: json['clipboardRetentionDays'] is int
          ? (json['clipboardRetentionDays'] as int).clamp(
              0,
              maxClipboardRetentionDays,
            )
          : 30,
      syncClipboard: json['syncClipboard'] is bool
          ? json['syncClipboard'] as bool
          : false,
      timerMinutes: json['timerMinutes'] is int
          ? json['timerMinutes'] as int
          : TimerDefaults.defaultMinutes,
      timerAlarm: AlarmSound.fromName(
        json['timerAlarm'] is String ? json['timerAlarm'] as String : null,
      ),
      commandBaseUrl: json['commandBaseUrl'] is String
          ? json['commandBaseUrl'] as String
          : null,
      commandToken: json['commandToken'] is String
          ? json['commandToken'] as String
          : null,
      s3Endpoint: json['s3Endpoint'] is String
          ? json['s3Endpoint'] as String
          : null,
      s3Bucket: json['s3Bucket'] is String
          ? json['s3Bucket'] as String
          : null,
      s3Region: json['s3Region'] is String
          ? json['s3Region'] as String
          : null,
      s3AccessKeyId: json['s3AccessKeyId'] is String
          ? json['s3AccessKeyId'] as String
          : null,
      s3SecretAccessKey: json['s3SecretAccessKey'] is String
          ? json['s3SecretAccessKey'] as String
          : null,
      s3Prefix: json['s3Prefix'] is String
          ? json['s3Prefix'] as String
          : null,
      syncDeviceId: json['syncDeviceId'] is String
          ? json['syncDeviceId'] as String
          : null,
      priceOverrides: priceOverrides,
      storagePrice: storagePrice,
      shortcuts: shortcuts,
    );
  }

  static String? _nonEmptyString(dynamic value) {
    if (value is! String) return null;
    final String trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
