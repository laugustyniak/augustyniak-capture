import 'package:material_ui/material_ui.dart';

import '../../../app/ui_kit.dart';
import '../../../app/version_footer.dart';
import '../../audio_sources/presentation/audio_sources_controller.dart';
import '../../audio_sources/presentation/audio_sources_section.dart';
import '../../auth/domain/auth_identity.dart';
import '../../auth/presentation/account_section.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../costs/domain/model_price.dart';
import '../../costs/domain/price_book.dart';
import '../../costs/domain/usage_event.dart';
import '../../costs/presentation/pricing_section.dart';
import '../../backup/domain/capture_archive.dart';
import '../../projects/domain/project.dart';
import '../../recordings/domain/note_vault.dart';
import '../../recordings/presentation/recordings_controller.dart';
import '../../shortcuts/domain/shortcut_action.dart';
import '../../shortcuts/presentation/shortcuts_section.dart';
import '../domain/app_settings.dart';
import '../domain/app_theme_mode.dart';
import '../domain/audio_config.dart';
import '../domain/provider_profile.dart';
import '../domain/animation_speed.dart';
import '../domain/queue_density.dart';
import '../domain/token_cipher.dart';
import 'backup_section.dart';
import 'byoc_storage_section.dart';
import 'command_section.dart';
import 'enrichment_context_section.dart';
import 'primary_agent_section.dart';
import 'settings_controller.dart';
import 'vault_section.dart';
import '../../momentum/domain/closure_event.dart';
import '../../momentum/presentation/momentum_section.dart';
import '../../sync/data/e2ee_service.dart';
import '../../sync/presentation/sync_binding_controller.dart';

/// Categories for organizing configuration settings into dedicated views.
enum ConfigCategory {
  general('General', Icons.tune_rounded),
  capture('Capture & AI', Icons.mic_none_rounded),
  sync('Sync & Cloud', Icons.cloud_sync_outlined),
  data('Data & Costs', Icons.analytics_outlined);

  const ConfigCategory(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// Runtime settings: capture parameters plus a read-only view of where data
/// lives and which provider is active. Provider editing lives in the Models tab.
class ConfigTab extends StatefulWidget {
  const ConfigTab({
    super.key,
    required this.controller,
    this.authController,
    this.e2ee,
    this.syncBinding,
    this.recordingsController,
    this.audioSources,
    this.active = true,
    required this.storagePath,
    required this.recordingsCount,
    required this.logCount,
    required this.onOpenModels,
    this.projects = const <Project>[],
    this.showShortcuts = false,
    this.rejectedShortcuts = const <ShortcutAction>{},
    this.runWithHotkeysSuspended = _runDirectly,
    this.onMirrorAll,
    this.thisMonthUsd = UsageTotal.none,
    this.allTimeUsd = UsageTotal.none,
    this.storageBytes = 0,
    this.storagePrice = StoragePrice.defaults,
    this.priceBook = const PriceBook(),
    this.models = const <String>[],
    this.missingRateCounts = const <String, MissingRateInfo>{},
    this.unknownQuantityCount = 0,
    this.verifiedOn,
    this.onRateChanged = _noRateChange,
    this.onRefreshRate,
    this.onBackfillClosures,
    this.onExportArchive,
    this.onImportArchive,
    this.initialCategory = ConfigCategory.general,
  });

  /// Default for callers with no coordinator (mobile, tests): just run it.
  static Future<void> _runDirectly(Future<void> Function() action) => action();

  /// Default for callers with nothing wired to the usage database (every
  /// existing Config test): render the section inertly rather than throw.
  static void _noRateChange(String key, ModelPrice? price) {}

  final SettingsController controller;
  final AuthController? authController;

  /// Passed through to `AccountSection`; null where Supabase is not configured.
  final E2eeService? e2ee;

  /// Passed through to `AccountSection`; null where Supabase is not configured.
  final SyncBindingController? syncBinding;
  final RecordingsController? recordingsController;
  final AudioSourcesController? audioSources;
  final bool active;
  final String? storagePath;
  final int recordingsCount;
  final int logCount;
  final VoidCallback onOpenModels;

  /// Reported on, never edited here — the Projects tab owns them. Empty by
  /// default so a caller with no projects controller (and every existing test)
  /// renders a tab that touches no disk.
  final List<Project> projects;

  /// Global hotkeys are desktop-only; the shell does the platform check, this
  /// tab just renders what it is told — same split as the OCR/video services.
  final bool showShortcuts;
  final Set<ShortcutAction> rejectedShortcuts;

  /// Releases the global registrations around the key-capture sheet — otherwise
  /// the OS would swallow the very combination the user is trying to rebind.
  final Future<void> Function(Future<void> Function() action)
  runWithHotkeysSuspended;

  /// Copies the existing queue into the vault. Null where there is no
  /// recordings controller to ask — the button then renders disabled rather
  /// than absent, so the section reads the same in every host.
  final Future<VaultMirrorSummary> Function()? onMirrorAll;

  // --- PRICING section (`PricingSection`) — reported on, edited via
  // `onRateChanged`. `models`, `missingRateCounts` and `unknownQuantityCount`
  // default empty for the same reason `projects` does above: with nothing
  // passed in, the section renders without ever touching the usage database,
  // which is what keeps the existing Config widget tests pure-Dart-safe.
  final UsageTotal thisMonthUsd;
  final UsageTotal allTimeUsd;
  final int storageBytes;
  final StoragePrice storagePrice;
  final PriceBook priceBook;
  final List<String> models;
  final Map<String, MissingRateInfo> missingRateCounts;
  final int unknownQuantityCount;

  /// Null falls back to [PriceBookDefaults.verifiedOn] in [build] — it cannot
  /// be the default value itself, because [PriceBookDefaults.verifiedOn] is a
  /// `static final`, not a compile-time constant, and this constructor is
  /// `const`.
  final DateTime? verifiedOn;

  /// Persists an edited or reset rate, then backfills the rows it unblocks.
  /// The no-op default is what every pre-existing Config test still gets.
  final void Function(String key, ModelPrice? price) onRateChanged;
  final Future<ModelPrice> Function(String key, bool isTranscription)?
      onRefreshRate;

  /// Reads already-closed captures back into the closure history. Null under
  /// the same rule as [onMirrorAll] — the button renders disabled, not absent.
  final Future<ClosureBackfill> Function()? onBackfillClosures;

  /// Takes a portable copy of the whole store, and merges one back in. Null in
  /// hosts with no archive wired — the section still renders, with its buttons
  /// disabled, because the explanation of what a backup covers is worth reading
  /// even where the buttons are not live.
  ///
  /// Both answer null when the user cancels the dialog, which is not a failure.
  final Future<BackupSummary?> Function()? onExportArchive;
  final Future<RestoreSummary?> Function()? onImportArchive;

  /// The category to open initially.
  final ConfigCategory initialCategory;

  @override
  State<ConfigTab> createState() => _ConfigTabState();
}

class _ConfigTabState extends State<ConfigTab> {
  late ConfigCategory _selectedCategory = widget.initialCategory;
  late final TextEditingController _clipboardRetention = TextEditingController(
    text: '${widget.controller.clipboardRetentionDays}',
  );

  @override
  void dispose() {
    _clipboardRetention.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(ConfigTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialCategory != widget.initialCategory) {
      _selectedCategory = widget.initialCategory;
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 40),
        children: <Widget>[
          _buildHeader(),
          const SizedBox(height: 14),
          if (widget.controller.error != null) ...<Widget>[
            ErrorBanner(message: widget.controller.error!),
            const SizedBox(height: 14),
          ],
          _buildCategorySelector(),
          const SizedBox(height: 18),
          ..._buildCategoryContent(context),
        ],
      ),
    );
  }

  /// `local only` is a claim about account state, and it used to be a literal
  /// regardless of whether one existed — the header said SIGNED OUT while the
  /// Sync & Cloud card below it said SIGNED IN. `AuthController` is not part
  /// of the shell's merged `Listenable` (it predates it), so this listens on
  /// its own the same way `AccountSection` already does.
  Widget _buildHeader() {
    final AuthController? auth = widget.authController;
    if (auth == null) {
      return ConsoleHeader(title: 'Config', trailing: 'local only');
    }
    return AnimatedBuilder(
      animation: auth,
      builder: (BuildContext context, Widget? _) {
        final AuthIdentity? identity = auth.identity;
        final String trailing = identity == null
            ? 'local only'
            : (identity.email.isNotEmpty ? identity.email : 'signed in');
        return ConsoleHeader(title: 'Config', trailing: trailing);
      },
    );
  }

  Widget _buildCategorySelector() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: ConfigCategory.values.map((ConfigCategory category) {
          final bool selected = _selectedCategory == category;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => _selectedCategory = category),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: selected
                      ? Console.accent.withValues(alpha: 0.15)
                      : Console.surfaceRaised,
                  border: Border.all(
                    color: selected ? Console.accent : Console.border,
                    width: 1,
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      category.icon,
                      size: 15,
                      color: selected ? Console.accent : Console.muted,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      category.label.toUpperCase(),
                      style: TextStyle(
                        color: selected ? Console.accent : Console.text,
                        fontSize: 11,
                        fontWeight: selected ? FontWeight.bold : FontWeight.w600,
                        letterSpacing: 0.6,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  List<Widget> _buildCategoryContent(BuildContext context) {
    switch (_selectedCategory) {
      case ConfigCategory.general:
        return _buildGeneralCategory(context);
      case ConfigCategory.capture:
        return _buildCaptureCategory(context);
      case ConfigCategory.sync:
        return _buildSyncCategory(context);
      case ConfigCategory.data:
        return _buildDataCategory(context);
    }
  }

  List<Widget> _buildGeneralCategory(BuildContext context) {
    return <Widget>[
      SectionHeader(title: 'APPEARANCE'),
      const SizedBox(height: 12),
      ConsoleCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _ChoiceRow<AppThemeMode>(
              label: 'THEME',
              value: widget.controller.themeMode,
              options: AppThemeMode.values,
              labelFor: (AppThemeMode mode) => mode.label,
              onChanged: widget.controller.setThemeMode,
            ),
            const SizedBox(height: 6),
            Text(
              'SYSTEM follows the operating system and changes with it. '
              'DARK and LIGHT pin the app to one palette regardless.',
              style: ConsoleText.hint,
            ),
            Divider(color: Console.border, height: 22),
            _ChoiceRow<double>(
              label: 'FONT SCALE / ZOOM',
              value: widget.controller.textScale,
              options: const <double>[0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 2.0],
              labelFor: (double scale) {
                final int pct = (scale * 100).round();
                if (scale == AppSettings.defaultTextScale) {
                  return '$pct% (Default)';
                }
                return '$pct%';
              },
              onChanged: widget.controller.setTextScale,
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                ConsoleIconButton(
                  icon: Icons.remove,
                  semanticLabel: 'Zoom Out (Ctrl -)',
                  onTap: widget.controller.zoomOut,
                ),
                const SizedBox(width: 8),
                ConsoleIconButton(
                  icon: Icons.add,
                  semanticLabel: 'Zoom In (Ctrl +)',
                  onTap: widget.controller.zoomIn,
                ),
                const SizedBox(width: 8),
                if (widget.controller.textScale != AppSettings.defaultTextScale)
                  ConsoleChip(
                    label: 'RESET (100%)',
                    selected: false,
                    onSelected: widget.controller.resetZoom,
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Scales font and UI text size. On desktop, use Ctrl +/- (Cmd +/- on macOS) '
              'and Ctrl 0 (Cmd 0) to zoom.',
              style: ConsoleText.hint,
            ),
            Divider(color: Console.border, height: 22),
            _ChoiceRow<QueueDensity>(
              label: 'QUEUE ROWS',
              value: widget.controller.queueDensity,
              options: QueueDensity.values,
              labelFor: (QueueDensity density) => density.label.toUpperCase(),
              onChanged: widget.controller.setQueueDensity,
            ),
            const SizedBox(height: 6),
            Text(
              'Row height in the wide Queue list. COMFORTABLE adds a second '
              'summary line. Also on the Queue toolbar.',
              style: ConsoleText.hint,
            ),
            Divider(color: Console.border, height: 22),
            _ChoiceRow<AnimationSpeed>(
              label: 'ANIMATION SPEED',
              value: widget.controller.animationSpeed,
              options: AnimationSpeed.values,
              labelFor: (AnimationSpeed speed) => speed.label,
              onChanged: widget.controller.setAnimationSpeed,
            ),
            const SizedBox(height: 6),
            Text(
              'How fast the orb moves while you dictate and while a capture is '
              'transcribed or analysed. Every option is slower than the '
              'original ×1.',
              style: ConsoleText.hint,
            ),
            Divider(color: Console.border, height: 22),
            _ChoiceRow<double>(
              label: 'SIDEBAR WIDTH',
              value: widget.controller.navRailWidth,
              options: const <double>[180.0, 216.0, 260.0, 300.0, 340.0],
              labelFor: (double w) => w == AppSettings.defaultNavRailWidth
                  ? '${w.round()} px (Default)'
                  : '${w.round()} px',
              onChanged: widget.controller.setNavRailWidth,
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                ConsoleIconButton(
                  icon: Icons.remove,
                  semanticLabel: 'Narrower Sidebar',
                  onTap: () => widget.controller.setNavRailWidth(
                    widget.controller.navRailWidth - 16,
                  ),
                ),
                const SizedBox(width: 8),
                ConsoleIconButton(
                  icon: Icons.add,
                  semanticLabel: 'Wider Sidebar',
                  onTap: () => widget.controller.setNavRailWidth(
                    widget.controller.navRailWidth + 16,
                  ),
                ),
                const SizedBox(width: 8),
                if (widget.controller.navRailWidth !=
                    AppSettings.defaultNavRailWidth)
                  ConsoleChip(
                    label:
                        'RESET (${AppSettings.defaultNavRailWidth.round()} px)',
                    selected: false,
                    onSelected: () => widget.controller.setNavRailWidth(
                      AppSettings.defaultNavRailWidth,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Width of the expanded sidebar. Drag the right edge of the rail to resize.',
              style: ConsoleText.hint,
            ),
            Divider(color: Console.border, height: 22),
            _ChoiceRow<double>(
              label: 'CAPTURE LIST WIDTH',
              value: widget.controller.queueSplitRatio,
              options: const <double>[0.35, 0.45, 0.52, 0.60, 0.70],
              labelFor: (double r) =>
                  '${(r * 100).round()}%${r == AppSettings.defaultQueueSplitRatio ? ' (Default)' : ''}',
              onChanged: widget.controller.setQueueSplitRatio,
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                ConsoleIconButton(
                  icon: Icons.remove,
                  semanticLabel: 'Narrower Capture List',
                  onTap: () => widget.controller.setQueueSplitRatio(
                    widget.controller.queueSplitRatio - 0.05,
                  ),
                ),
                const SizedBox(width: 8),
                ConsoleIconButton(
                  icon: Icons.add,
                  semanticLabel: 'Wider Capture List',
                  onTap: () => widget.controller.setQueueSplitRatio(
                    widget.controller.queueSplitRatio + 0.05,
                  ),
                ),
                const SizedBox(width: 8),
                if (widget.controller.queueSplitRatio !=
                    AppSettings.defaultQueueSplitRatio)
                  ConsoleChip(
                    label:
                        'RESET (${(AppSettings.defaultQueueSplitRatio * 100).round()}%)',
                    selected: false,
                    onSelected: () => widget.controller.setQueueSplitRatio(
                      AppSettings.defaultQueueSplitRatio,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Proportion of width allocated to the capture list in master-detail mode. Drag the vertical divider in Queue to resize.',
              style: ConsoleText.hint,
            ),
            Divider(color: Console.border, height: 22),
            _ChoiceRow<double>(
              label: 'DETAIL READING WIDTH',
              value: widget.controller.detailReadingWidth,
              options: const <double>[560.0, 680.0, 820.0, 960.0, 1100.0],
              labelFor: (double w) => w == AppSettings.defaultDetailReadingWidth
                  ? '${w.round()} px (Default)'
                  : '${w.round()} px',
              onChanged: widget.controller.setDetailReadingWidth,
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                ConsoleIconButton(
                  icon: Icons.remove,
                  semanticLabel: 'Narrower Reading Pane',
                  onTap: () => widget.controller.setDetailReadingWidth(
                    widget.controller.detailReadingWidth - 40,
                  ),
                ),
                const SizedBox(width: 8),
                ConsoleIconButton(
                  icon: Icons.add,
                  semanticLabel: 'Wider Reading Pane',
                  onTap: () => widget.controller.setDetailReadingWidth(
                    widget.controller.detailReadingWidth + 40,
                  ),
                ),
                const SizedBox(width: 8),
                if (widget.controller.detailReadingWidth !=
                    AppSettings.defaultDetailReadingWidth)
                  ConsoleChip(
                    label:
                        'RESET (${AppSettings.defaultDetailReadingWidth.round()} px)',
                    selected: false,
                    onSelected: () => widget.controller.setDetailReadingWidth(
                      AppSettings.defaultDetailReadingWidth,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Maximum width of the reading column in detail view. Drag the handle beside the text to resize.',
              style: ConsoleText.hint,
            ),
            Divider(color: Console.border, height: 22),
            _ChoiceRow<double>(
              label: 'DETAIL METADATA WIDTH',
              value: widget.controller.detailMetaWidth,
              options: const <double>[220.0, 260.0, 300.0, 360.0, 440.0],
              labelFor: (double w) => w == AppSettings.defaultDetailMetaWidth
                  ? '${w.round()} px (Default)'
                  : '${w.round()} px',
              onChanged: widget.controller.setDetailMetaWidth,
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                ConsoleIconButton(
                  icon: Icons.remove,
                  semanticLabel: 'Narrower Metadata Pane',
                  onTap: () => widget.controller.setDetailMetaWidth(
                    widget.controller.detailMetaWidth - 20,
                  ),
                ),
                const SizedBox(width: 8),
                ConsoleIconButton(
                  icon: Icons.add,
                  semanticLabel: 'Wider Metadata Pane',
                  onTap: () => widget.controller.setDetailMetaWidth(
                    widget.controller.detailMetaWidth + 20,
                  ),
                ),
                const SizedBox(width: 8),
                if (widget.controller.detailMetaWidth !=
                    AppSettings.defaultDetailMetaWidth)
                  ConsoleChip(
                    label:
                        'RESET (${AppSettings.defaultDetailMetaWidth.round()} px)',
                    selected: false,
                    onSelected: () => widget.controller.setDetailMetaWidth(
                      AppSettings.defaultDetailMetaWidth,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Width of the metadata column in detail view on wide displays (>= 2200 px). Drag the handle beside metadata to resize.',
              style: ConsoleText.hint,
            ),
            Divider(color: Console.border, height: 22),
            _ChoiceRow<double>(
              label: 'PAGE CONTENT WIDTH',
              value: widget.controller.pageMaxWidth,
              options: const <double>[760.0, 960.0, 1120.0, 1280.0, 1440.0],
              labelFor: (double w) => w == AppSettings.defaultPageMaxWidth
                  ? '${w.round()} px (Default)'
                  : '${w.round()} px',
              onChanged: widget.controller.setPageMaxWidth,
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                ConsoleIconButton(
                  icon: Icons.remove,
                  semanticLabel: 'Narrower Page Content',
                  onTap: () => widget.controller.setPageMaxWidth(
                    widget.controller.pageMaxWidth - 80,
                  ),
                ),
                const SizedBox(width: 8),
                ConsoleIconButton(
                  icon: Icons.add,
                  semanticLabel: 'Wider Page Content',
                  onTap: () => widget.controller.setPageMaxWidth(
                    widget.controller.pageMaxWidth + 80,
                  ),
                ),
                const SizedBox(width: 8),
                if (widget.controller.pageMaxWidth !=
                    AppSettings.defaultPageMaxWidth)
                  ConsoleChip(
                    label:
                        'RESET (${AppSettings.defaultPageMaxWidth.round()} px)',
                    selected: false,
                    onSelected: () => widget.controller.setPageMaxWidth(
                      AppSettings.defaultPageMaxWidth,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Maximum width of single-column tabs (Config, Models, Logs, Timer, etc.). Drag the outer edge handles to resize.',
              style: ConsoleText.hint,
            ),
            if (widget.controller.hasCustomLayoutSizes) ...<Widget>[
              Divider(color: Console.border, height: 22),
              ConsoleChip(
                label: 'RESET LAYOUT SIZES',
                selected: false,
                onSelected: widget.controller.resetLayoutSizes,
              ),
            ],
          ],
        ),
      ),
      if (widget.showShortcuts) ...<Widget>[
        const SizedBox(height: 22),
        ShortcutsSection(
          controller: widget.controller,
          rejected: widget.rejectedShortcuts,
          runWithHotkeysSuspended: widget.runWithHotkeysSuspended,
        ),
      ],
      const SizedBox(height: 22),
      SectionHeader(title: 'MOBILE KEYBOARD'),
      const SizedBox(height: 12),
      ConsoleCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            InfoRow(
              label: 'KEYBOARD EXTENSION',
              value: 'Ready for Android',
              valueColor: Console.accent,
            ),
            // Same padding and label column as `InfoRow`, with a switch
            // where the value would be.
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 110,
                    child: Text(
                      'CLIPBOARD SYNC',
                      style: ConsoleText.micro.copyWith(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: .6,
                      ),
                    ),
                  ),
                  const Spacer(),
                  Switch(
                    key: const ValueKey<String>('sync-clipboard'),
                    value: widget.controller.syncClipboard,
                    onChanged: (bool value) async {
                      await widget.controller.setSyncClipboard(value);
                      if (mounted) setState(() {});
                    },
                  ),
                ],
              ),
            ),
            Text(
              'Off by default: the clipboard holds whatever was last copied.',
              style: TextStyle(
                color: Console.mutedSoft,
                fontSize: 10,
                height: 1.45,
              ),
            ),
            InfoRow(
              label: 'CLIPBOARD CAPACITY',
              value: '100,000 items (100k)',
              monospace: true,
            ),
            const SizedBox(height: 8),
            Text('CLIPBOARD RETENTION', style: ConsoleText.fieldLabel),
            const SizedBox(height: 6),
            ConsoleField(
              key: const ValueKey<String>('clipboard-retention'),
              controller: _clipboardRetention,
              monospace: true,
              fontSize: 12,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              onSubmitted: (String value) async {
                await widget.controller.setClipboardRetentionDays(
                  int.tryParse(value.trim()) ?? 30,
                );
                _clipboardRetention.text =
                    '${widget.controller.clipboardRetentionDays}';
              },
            ),
            const SizedBox(height: 6),
            Text(
              'days, 0 keeps everything',
              style: TextStyle(
                color: Console.mutedSoft,
                fontSize: 10,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'To use Augustyniak Capture as your system keyboard on mobile, open your device Settings -> Keyboards -> Add New Keyboard -> Augustyniak Capture. All copied items and collections will be available for 1-tap pasting across any app.',
              style: TextStyle(
                color: Console.mutedSoft,
                fontSize: 11,
                height: 1.45,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 22),
      // Moved here from a footer under every tab: the version is something
      // looked up once in a while, not 48 px every screen should pay for.
      SectionHeader(title: 'ABOUT'),
      const SizedBox(height: 12),
      ConsoleCard(child: const VersionFooter()),
    ];
  }

  List<Widget> _buildCaptureCategory(BuildContext context) {
    final AudioConfig audio = widget.controller.audio;
    final ProviderProfile? active = widget.controller.activeProfile;

    return <Widget>[
      if (widget.audioSources != null) ...<Widget>[
        AudioSourcesSection(
          controller: widget.audioSources!,
          recordingLocked:
              (widget.recordingsController?.isRecording ?? false) ||
              (widget.recordingsController?.isStartingRecording ?? false),
          active: widget.active,
        ),
        const SizedBox(height: 24),
      ],
      SectionHeader(title: 'AUDIO CAPTURE'),
      const SizedBox(height: 12),
      ConsoleCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            InfoRow(
              label: 'CODEC',
              value: 'AAC-LC · .m4a (fixed; WAV PCM when live dictation is on)',
            ),
            Divider(color: Console.border, height: 22),
            _ChoiceRow<int>(
              label: 'SAMPLE RATE',
              value: audio.sampleRate,
              options: AudioConfig.sampleRateOptions,
              labelFor: (int value) {
                final String label = '${value ~/ 1000} kHz';
                if (value == AudioConfig.defaults.sampleRate) {
                  return '$label (Recommended)';
                }
                return label;
              },
              onChanged: (int value) => widget.controller.updateAudio(
                audio.copyWith(sampleRate: value),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Whisper models are trained on 16kHz audio. Higher sample '
              'rates do not improve transcription quality and increase '
              'file size.',
              style: ConsoleText.hint,
            ),
            const SizedBox(height: 10),
            _ChoiceRow<int>(
              label: 'BITRATE',
              value: audio.bitRate,
              options: AudioConfig.bitRateOptions,
              labelFor: (int value) {
                final String label = '${value ~/ 1000} kbps';
                if (value == AudioConfig.defaults.bitRate) {
                  return '$label (Recommended)';
                }
                return label;
              },
              onChanged: (int value) => widget.controller.updateAudio(
                audio.copyWith(bitRate: value),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '64 kbps offers a good balance between audio quality and file '
              'size, based on our experiments.',
              style: ConsoleText.hint,
            ),
            const SizedBox(height: 10),
            _ChoiceRow<int>(
              label: 'CHANNELS',
              value: audio.numChannels,
              options: const <int>[1, 2],
              labelFor: (int value) => value == 1 ? 'Mono' : 'Stereo',
              onChanged: (int value) => widget.controller.updateAudio(
                audio.copyWith(numChannels: value),
              ),
            ),
            Divider(color: Console.border, height: 22),
            InfoRow(
              label: 'SIZE',
              value:
                  '~${_megabytesPerHour(audio).toStringAsFixed(0)} MB '
                  'per hour of recording',
            ),
            const SizedBox(height: 6),
            Text(
              'Changes apply to later recordings. Files already saved '
              'stay as they are.',
              style: ConsoleText.hint,
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: audio == AudioConfig.defaults
                    ? null
                    : widget.controller.resetAudio,
                icon: const Icon(Icons.restart_alt, size: 17),
                label: const Text('RESTORE DEFAULTS'),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 22),
      SectionHeader(title: 'TRANSCRIPTION'),
      const SizedBox(height: 12),
      ConsoleCard(
        accent: active == null ? Console.border : Console.accent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            InfoRow(
              label: 'ACTIVE PROFILE',
              value: active?.name ?? 'None — transcription off',
              valueColor: active == null ? Console.amber : Console.text,
            ),
            InfoRow(
              label: 'ENDPOINT',
              value: active?.endpoint ?? '—',
              monospace: true,
            ),
            InfoRow(label: 'MODEL', value: active?.model ?? '—'),
            InfoRow(label: 'LANGUAGE', value: active?.language ?? 'auto'),
            InfoRow(
              label: 'TOKEN',
              value: _tokenStatus(
                active,
                widget.controller.tokenEncryptionActive,
                widget.controller.tokenEncryptionIssue,
              ),
              valueColor: _tokenColor(
                active,
                widget.controller.tokenEncryptionActive,
              ),
            ),
            if (widget.controller.filePermissionIssue
                case final String issue)
              InfoRow(
                label: 'FILE MODES',
                value: issue,
                valueColor: Console.amber,
              ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: widget.onOpenModels,
                icon: const Icon(Icons.memory_outlined, size: 17),
                label: const Text('MANAGE PROFILES'),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 22),
      EnrichmentContextSection(
        controller: widget.controller,
        projects: widget.projects,
        recordings: widget.recordingsController,
      ),
      const SizedBox(height: 22),
      VaultSection(
        controller: widget.controller,
        onMirrorAll: widget.onMirrorAll,
        onFetchStats: widget.recordingsController?.vaultStats,
        isDesktop: widget.showShortcuts,
      ),
    ];
  }

  List<Widget> _buildSyncCategory(BuildContext context) {
    return <Widget>[
      // Primary cloud block: the account this library will belong to.
      AccountSection(
        controller: widget.authController,
        e2ee: widget.e2ee,
        binding: widget.syncBinding,
      ),
      const SizedBox(height: 22),
      CommandSection(controller: widget.controller),
      const SizedBox(height: 22),
      PrimaryAgentSection(controller: widget.controller),
      const SizedBox(height: 22),
      ByocStorageSection(controller: widget.controller),
    ];
  }

  List<Widget> _buildDataCategory(BuildContext context) {
    return <Widget>[
      PricingSection(
        thisMonth: widget.thisMonthUsd,
        allTime: widget.allTimeUsd,
        storageBytes: widget.storageBytes,
        storagePrice: widget.storagePrice,
        models: widget.models,
        priceBook: widget.priceBook,
        missingRateCounts: widget.missingRateCounts,
        unknownQuantityCount: widget.unknownQuantityCount,
        verifiedOn: widget.verifiedOn ?? PriceBookDefaults.verifiedOn,
        onRateChanged: widget.onRateChanged,
        onRefreshRate: widget.onRefreshRate,
      ),
      const SizedBox(height: 22),
      MomentumSection(onBackfill: widget.onBackfillClosures),
      const SizedBox(height: 22),
      BackupSection(
        onExport: widget.onExportArchive,
        onImport: widget.onImportArchive,
      ),
      const SizedBox(height: 22),
      SectionHeader(title: 'STORAGE'),
      const SizedBox(height: 12),
      ConsoleCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            InfoRow(
              label: 'DIRECTORY',
              value: widget.storagePath ?? 'resolving…',
              monospace: true,
            ),
            InfoRow(
              label: 'RECORDINGS',
              value: '${widget.recordingsCount} .m4a files',
            ),
            InfoRow(label: 'INDEX', value: 'recordings.json'),
            InfoRow(label: 'SETTINGS', value: 'app_database.sqlite'),
            InfoRow(
              label: 'LOGS',
              value: 'logs.json · ${widget.logCount} events',
            ),
            const SizedBox(height: 10),
            Text(
              'Every write is atomic: a .tmp file, then rename. '
              'The app never deletes recordings.',
              style: ConsoleText.hint,
            ),
          ],
        ),
      ),
    ];
  }

  /// AAC bitrate is constant, so hourly size follows straight from it.
  double _megabytesPerHour(AudioConfig audio) =>
      audio.bitRate * 3600 / 8 / 1024 / 1024;
}

String _tokenStatus(
  ProviderProfile? active,
  bool encrypted,
  String? encryptionIssue,
) {
  final String? token = active?.bearerToken;
  if (token == null) return 'none';
  if (TokenCipher.isSealed(token)) {
    return '•••• unreadable — master key unavailable';
  }
  if (encrypted) return '•••• encrypted at rest';
  return encryptionIssue == null
      ? '•••• set (plaintext on disk)'
      : '•••• legacy token · secure storage unavailable';
}

Color _tokenColor(ProviderProfile? active, bool encrypted) {
  final String? token = active?.bearerToken;
  if (token == null) return Console.mutedSoft;
  if (TokenCipher.isSealed(token)) return Console.amber;
  return encrypted ? Console.text : Console.amber;
}

class _ChoiceRow<T> extends StatelessWidget {
  _ChoiceRow({
    required this.label,
    required this.value,
    required this.options,
    required this.labelFor,
    required this.onChanged,
  });

  final String label;
  final T value;
  final List<T> options;
  final String Function(T) labelFor;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: ConsoleText.fieldLabel),
        const SizedBox(height: 7),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: options.map((T option) {
            final bool active = option == value;
            return ConsoleChip(
              label: labelFor(option),
              selected: active,
              onSelected: () => onChanged(option),
            );
          }).toList(),
        ),
      ],
    );
  }
}

