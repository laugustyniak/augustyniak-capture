import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'ui_kit.dart';

import '../core/database/app_database.dart';
import '../features/auth/data/supabase_auth_gateway.dart';
import '../features/auth/presentation/auth_controller.dart';
import '../features/logs/domain/log_event.dart';
import '../features/recordings/presentation/recordings_page.dart';
import '../features/settings/domain/animation_speed.dart';
import '../features/settings/domain/app_settings.dart';
import '../features/settings/presentation/animation_speed_scope.dart';
import '../features/settings/domain/app_theme_mode.dart';
import '../features/shortcuts/domain/quick_record.dart';
import '../features/shortcuts/domain/shortcut_link_source.dart';
import '../features/sync/data/e2ee_service.dart';
import '../features/sync/data/supabase_e2ee_settings_store.dart';
import '../features/sync/data/supabase_media_store.dart';
import '../features/sync/data/supabase_sync_transport.dart';
import '../features/sync/data/sync_rows_store.dart';
import '../features/sync/presentation/sync_binding_controller.dart';

/// The app shell, and the one place the palette is chosen.
///
/// The theme is the only setting that has to live *above* `MaterialApp`, so it
/// cannot ride `SettingsController` the way every other one does — that
/// controller is owned by [RecordingsPage], which is `home:`. It travels up a
/// `ValueNotifier` instead: the shell writes the persisted value into it on
/// every settings change, and this widget is the only reader. One direction
/// only, so there is no second source of truth to keep in step.
class AugustyniakCaptureApp extends StatefulWidget {
  const AugustyniakCaptureApp({
    super.key,
    this.supabaseClient,
    this.launchArguments = const <String>[],
    this.shortcutLinkSource = const NoopShortcutLinkSource(),
    this.quickRecordSource = const NoopQuickRecordSource(),
  });

  final SupabaseClient? supabaseClient;

  /// `main`'s arguments, handed down so a cold start with a shortcut URL runs
  /// that action once the shell has loaded.
  final List<String> launchArguments;

  /// Shortcut URLs forwarded to the running instance. The no-op default keeps
  /// every widget test off the `app_links` platform channel.
  final ShortcutLinkSource shortcutLinkSource;

  /// The Android quick-record triggers, off their channel in tests.
  final QuickRecordSource quickRecordSource;

  @override
  State<AugustyniakCaptureApp> createState() => _AugustyniakCaptureAppState();
}

class _AugustyniakCaptureAppState extends State<AugustyniakCaptureApp> {
  /// Starts on the OS setting, which is also what an install that never touched
  /// the Config tab resolves to — so the first frame and the frame after
  /// `settings.json` loads agree, and a fresh launch does not flash.
  final ValueNotifier<AppThemeMode> _themeMode = ValueNotifier<AppThemeMode>(
    AppThemeMode.system,
  );
  final ValueNotifier<double> _textScale = ValueNotifier<double>(
    AppSettings.defaultTextScale,
  );
  final ValueNotifier<AnimationSpeed> _animationSpeed =
      ValueNotifier<AnimationSpeed>(AnimationSpeed.calm);
  AuthController? _authController;

  /// Held separately from [_authController] — which only exposes the
  /// identity stream — so `RecordingsPage` can reach the gateway itself
  /// (`currentIdentity`) without this class exposing the controller's
  /// private field or `RecordingsPage` importing `supabase_flutter` just to
  /// build a `SupabaseSyncTransport`.
  SupabaseAuthGateway? _authGateway;

  /// The end-to-end encryption key for the signed-in user, built alongside
  /// the auth controller because it exists for the same reason: Supabase is
  /// configured. Both sync resolvers below ask it, per run, to wrap the plain
  /// transport and store — see `E2eeService.wrapTransport`. It follows the
  /// identity (`E2eeService.followIdentity`): the key is restored from the
  /// OS keyring when a user appears and dropped when the user changes or
  /// goes. The passphrase flow that derives one lives behind the Queue's
  /// banner and the Account card; both reach this same instance.
  E2eeService? _e2ee;

  /// Which account this device's library belongs to (#206). Built under the
  /// same condition as [_e2ee]; every sync run asks its gate first, and the
  /// Account card shows its state.
  SyncBindingController? _syncBinding;

  @override
  void initState() {
    super.initState();
    if (widget.supabaseClient case final SupabaseClient client) {
      final SupabaseAuthGateway gateway = SupabaseAuthGateway(client);
      _authGateway = gateway;
      final AuthController auth = AuthController(gateway)..initialize();
      _authController = auth;
      _e2ee = E2eeService(settings: SupabaseE2eeSettingsStore(client));
      _syncBinding = SyncBindingController(
        store: () async =>
            SyncRowsStore((await AppDatabase.getInstance()).rawDb),
      );
      auth.addListener(_followIdentity);
      _followIdentity();
    }
  }

  void _followIdentity() {
    unawaited(_e2ee?.followIdentity(_authController?.identity?.id));
    unawaited(_syncBinding?.followIdentity(_authController?.identity));
  }

  @override
  void dispose() {
    _authController?.removeListener(_followIdentity);
    _authController?.dispose();
    _e2ee?.dispose();
    _syncBinding?.dispose();
    _themeMode.dispose();
    _textScale.dispose();
    _animationSpeed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppThemeMode>(
      valueListenable: _themeMode,
      builder: (BuildContext context, AppThemeMode mode, Widget? _) {
        return MaterialApp(
          title: 'Augustyniak Capture',
          debugShowCheckedModeBanner: false,
          themeMode: switch (mode) {
            AppThemeMode.system => ThemeMode.system,
            AppThemeMode.dark => ThemeMode.dark,
            AppThemeMode.light => ThemeMode.light,
          },
          theme: consoleTheme(ConsolePalette.light),
          darkTheme: consoleTheme(ConsolePalette.dark),
          // Seeds the palette for the first frame, and for anything that
          // paints before a route builds. It is deliberately **not** what
          // carries a *change*: this callback does not rebuild the route it has
          // already pushed, which is the whole reason `ConsolePaletteScope`
          // exists and sits inside the route instead. Reading the brightness
          // back off the theme rather than re-deriving it from `mode` is what
          // makes `system` correct — only Material knows what the platform
          // actually answered.
          builder: (BuildContext context, Widget? child) {
            Console.activate(
              Theme.of(context).brightness == Brightness.dark
                  ? ConsolePalette.dark
                  : ConsolePalette.light,
            );
            return ValueListenableBuilder<double>(
              valueListenable: _textScale,
              builder:
                  (BuildContext context, double scale, Widget? innerChild) {
                    final MediaQueryData mediaQuery = MediaQuery.of(context);
                    final double autoFactor = Console.autoScaleFor(
                      mediaQuery.size,
                      mediaQuery.devicePixelRatio,
                    );
                    final double effectiveScale = AppSettings.clampTextScale(
                      scale * autoFactor,
                    );
                    return MediaQuery(
                      data: mediaQuery.copyWith(
                        textScaler: TextScaler.linear(effectiveScale),
                      ),
                      child: ValueListenableBuilder<AnimationSpeed>(
                        valueListenable: _animationSpeed,
                        builder:
                            (BuildContext _, AnimationSpeed speed, Widget? _) =>
                                AnimationSpeedScope(
                                  speed: speed,
                                  child: innerChild!,
                                ),
                      ),
                    );
                  },
              child: child,
            );
          },
          home: RecordingsPage(
            themeMode: _themeMode,
            textScale: _textScale,
            animationSpeed: _animationSpeed,
            authController: _authController,
            authGateway: _authGateway,
            // Same condition that built `_authController` above: Supabase was
            // initialised. `widget.supabaseClient` rather than `_authGateway`
            // because the resolver has to keep returning a fresh transport on
            // every call — a stored `SupabaseAuthGateway` field would work
            // just as well here, but the client is what the transport itself
            // is built from. Both go through `_e2ee`, which seals them when it
            // holds a key and hands them back plain when it does not; the
            // Queue's sync status names which one happened.
            syncTransportResolver: widget.supabaseClient == null
                ? null
                : (String ownerId, LogSink log) => _e2ee!.wrapTransport(
                    SupabaseSyncTransport(widget.supabaseClient!),
                    ownerId: ownerId,
                    log: log,
                  ),
            mediaStoreResolver: widget.supabaseClient == null
                ? null
                : (String ownerId) => _e2ee!.wrapMediaStore(
                    SupabaseMediaStore(
                      widget.supabaseClient!,
                      ownerId: ownerId,
                    ),
                    ownerId: ownerId,
                  ),
            e2eeService: _e2ee,
            launchArguments: widget.launchArguments,
            shortcutLinkSource: widget.shortcutLinkSource,
            quickRecordSource: widget.quickRecordSource,
            syncBinding: _syncBinding,
          ),
        );
      },
    );
  }
}

/// One theme, built from one palette. Both brightnesses go through here, so a
/// surface that is themed in the dark cannot be left unthemed in the light.
ThemeData consoleTheme(ConsolePalette palette) {
  return ThemeData(
    brightness: palette.brightness,
    scaffoldBackgroundColor: palette.background,
    colorScheme: ColorScheme(
      brightness: palette.brightness,
      primary: palette.accent,
      onPrimary: palette.ink,
      secondary: palette.accentDeep,
      onSecondary: palette.ink,
      surface: palette.surface,
      onSurface: palette.text,
      error: palette.red,
      onError: palette.ink,
    ),
    useMaterial3: true,
    // Space Grotesk is the default face; anything factual opts into
    // JetBrains Mono explicitly through `ConsoleText`.
    fontFamily: ConsoleFont.display,
    textTheme: const TextTheme().apply(
      bodyColor: palette.text,
      displayColor: palette.text,
    ),
    cardTheme: CardThemeData(
      color: palette.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(12)),
        side: BorderSide(color: palette.border),
      ),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: palette.background,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: palette.surfaceDeep,
      indicatorColor: Console.navIndicator,
      // The design's nav is a flat strip: no elevation tint, no pill
      // behind the selected icon — selection is carried by colour alone.
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      height: 66,
      labelTextStyle: WidgetStateProperty.resolveWith<TextStyle>(
        (Set<WidgetState> states) => ConsoleText.navLabel.copyWith(
          color: states.contains(WidgetState.selected)
              ? palette.accent
              : palette.dimText,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith<IconThemeData>(
        (Set<WidgetState> states) => IconThemeData(
          size: 20,
          color: states.contains(WidgetState.selected)
              ? palette.accent
              : palette.dimText,
        ),
      ),
    ),
    dialogTheme: DialogThemeData(backgroundColor: palette.surface),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: palette.background,
      surfaceTintColor: Colors.transparent,
    ),
  );
}
