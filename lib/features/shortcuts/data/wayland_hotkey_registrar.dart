import 'dart:async';
import 'dart:math';

import 'package:dbus/dbus.dart';
import 'package:flutter/services.dart';

import '../domain/hotkey_binding.dart';
import '../domain/hotkey_registrar.dart';
import '../domain/shortcut_action.dart';
import '../domain/window_presenter.dart';

class PortalShortcut {
  const PortalShortcut({
    required this.id,
    required this.description,
    required this.preferredTrigger,
  });

  final String id;
  final String description;
  final String preferredTrigger;
}

abstract class GlobalShortcutsPortal {
  Future<Set<String>> bind(
    List<PortalShortcut> shortcuts,
    Future<void> Function(String id, String? activationToken) onActivated,
  );

  Future<void> close();
}

abstract class LegacyRecordingShortcut {
  Future<String?> preferredTrigger();
  Future<bool> disable();
  Future<void> restore();
}

class NativeLegacyRecordingShortcut implements LegacyRecordingShortcut {
  const NativeLegacyRecordingShortcut({
    MethodChannel channel = const MethodChannel(
      'ai.augustyniak.capture/window',
    ),
  }) : _channel = channel;

  final MethodChannel _channel;

  @override
  Future<String?> preferredTrigger() =>
      _channel.invokeMethod<String>('legacyRecordingShortcutTrigger');

  @override
  Future<bool> disable() async =>
      await _channel.invokeMethod<bool>(
        'setLegacyRecordingShortcutEnabled',
        false,
      ) ??
      false;

  @override
  Future<void> restore() async {
    await _channel.invokeMethod<bool>(
      'setLegacyRecordingShortcutEnabled',
      true,
    );
  }
}

class WaylandHotkeyRegistrar implements HotkeyRegistrar {
  WaylandHotkeyRegistrar({
    GlobalShortcutsPortal? portal,
    LegacyRecordingShortcut? legacyShortcut,
    List<Duration> regrabDelays = const <Duration>[
      Duration(milliseconds: 75),
      Duration(milliseconds: 150),
      Duration(milliseconds: 300),
    ],
    Future<void> Function(Duration duration)? delay,
  }) : _portal = portal ?? DBusGlobalShortcutsPortal(),
       _legacyShortcut =
           legacyShortcut ?? const NativeLegacyRecordingShortcut(),
       _regrabDelays = regrabDelays,
       _delay = delay ?? Future<void>.delayed;

  final GlobalShortcutsPortal _portal;
  final LegacyRecordingShortcut _legacyShortcut;
  final List<Duration> _regrabDelays;
  final Future<void> Function(Duration duration) _delay;
  ShortcutTrigger? _onTriggered;
  Map<String, ShortcutAction> _byId = <String, ShortcutAction>{};
  int _generation = 0;

  @override
  Future<Set<ShortcutAction>> apply(
    Map<ShortcutAction, HotkeyBinding> bindings,
    ShortcutTrigger onTriggered,
  ) async {
    await unregisterAll();
    final int generation = _generation;
    _onTriggered = onTriggered;
    final Set<ShortcutAction> rejected = <ShortcutAction>{};
    final List<PortalShortcut> shortcuts = <PortalShortcut>[];
    final Map<String, ShortcutAction> byId = <String, ShortcutAction>{};
    bool migrateLegacyRecordingShortcut = false;
    for (final MapEntry<ShortcutAction, HotkeyBinding> entry
        in bindings.entries) {
      // GNOME's existing URL bindings continue to own every other action.
      // Requesting them again would duplicate A/N/V and could steal a user's
      // independently configured combinations. Recording alone needs a portal
      // activation token to foreground its already-running window.
      if (entry.key != ShortcutAction.toggleRecording) continue;
      final String? configuredTrigger = preferredTrigger(entry.value);
      if (!entry.value.isValid || configuredTrigger == null) {
        rejected.add(entry.key);
        continue;
      }
      String trigger = configuredTrigger;
      try {
        // GSettings `binding` is a machine-readable GTK accelerator. Seed the
        // portal with the actual cold-start key when the user customised it.
        final String? legacyTrigger = await _legacyShortcut.preferredTrigger();
        if (legacyTrigger != null) {
          trigger = legacyTrigger;
          migrateLegacyRecordingShortcut = true;
        }
      } catch (_) {
        // Unknown is not absent. If the native inspection channel failed, a
        // legacy grab may still be active; asking the portal for the same key
        // risks duplicate dispatch, so leave it untouched and report refusal.
        rejected.add(entry.key);
        continue;
      }
      byId[entry.key.name] = entry.key;
      shortcuts.add(
        PortalShortcut(
          id: entry.key.name,
          description: entry.key.label,
          preferredTrigger: trigger,
        ),
      );
    }
    if (shortcuts.isEmpty) return rejected;

    // Install the dispatch table before BindShortcuts returns. A compositor is
    // allowed to emit Activated as soon as the request succeeds.
    _byId = byId;
    bool legacyDisabled = false;
    bool dispatchEnabled = !migrateLegacyRecordingShortcut;
    Future<void> onActivated(String id, String? token) => dispatchEnabled
        ? _activate(generation, id, token)
        : Future<void>.value();
    try {
      Set<String> accepted = await _portal.bind(shortcuts, onActivated);

      // The old GNOME custom binding owns the same Ctrl+Alt+R. Remove only
      // that one after the portal has granted the compositor binding. Restore
      // it when this process releases the portal so cold start keeps working.
      if (migrateLegacyRecordingShortcut &&
          accepted.contains(ShortcutAction.toggleRecording.name)) {
        legacyDisabled = await _legacyShortcut.disable();
        if (legacyDisabled) {
          // Mutter cannot grab an accelerator that the legacy media-keys
          // binding still owns during the permission request. Recreate the
          // session after releasing that one path so the stored grant is
          // acquired for real, rather than accepted-but-inert. GSD applies
          // the dconf list asynchronously, so keep only the final session
          // after a bounded debounce backoff.
          accepted = <String>{};
          for (int index = 0; index < _regrabDelays.length; index++) {
            await _delay(_regrabDelays[index]);
            dispatchEnabled = index == _regrabDelays.length - 1;
            accepted = await _portal.bind(shortcuts, onActivated);
          }
        } else {
          accepted = <String>{};
        }
      }
      if (!accepted.contains(ShortcutAction.toggleRecording.name)) {
        if (legacyDisabled) {
          await _legacyShortcut.restore();
          legacyDisabled = false;
        }
        await _portal.close();
      }
      _byId = <String, ShortcutAction>{
        for (final String id in accepted)
          if (byId[id] != null) id: byId[id]!,
      };
      rejected.addAll(
        byId.values.where((action) => !accepted.contains(action.name)),
      );
    } catch (_) {
      _byId = <String, ShortcutAction>{};
      if (legacyDisabled) {
        try {
          await _legacyShortcut.restore();
        } catch (_) {}
      }
      try {
        await _portal.close();
      } catch (_) {}
      rejected.addAll(byId.values);
    }
    return rejected;
  }

  Future<void> _activate(
    int generation,
    String id,
    String? activationToken,
  ) async {
    final ShortcutAction? action = _byId[id];
    final ShortcutTrigger? trigger = _onTriggered;
    if (action == null || trigger == null) return;
    if (generation != _generation || !identical(trigger, _onTriggered)) return;
    await WindowActivation.run<FutureOr<void>>(
      activationToken,
      () => trigger(action),
    );
  }

  @override
  Future<void> unregisterAll() async {
    _generation++;
    _byId = <String, ShortcutAction>{};
    _onTriggered = null;
    // Restore the URL binding first so a normal quit never creates a moment
    // where neither the live portal session nor the cold-start path owns R.
    // Best effort: an older runner without the window channel must degrade to
    // a rejected set in `apply()`, not throw out of it and wedge the feature.
    try {
      await _legacyShortcut.restore();
    } catch (_) {}
    await _portal.close();
  }

  static String? preferredTrigger(HotkeyBinding binding) {
    final String? key = _xkbKeyName(binding.logicalKeyId);
    if (key == null) return null;
    return <String>[
      if (binding.modifiers.contains(HotkeyModifier.control)) 'CTRL',
      if (binding.modifiers.contains(HotkeyModifier.alt)) 'ALT',
      if (binding.modifiers.contains(HotkeyModifier.shift)) 'SHIFT',
      if (binding.modifiers.contains(HotkeyModifier.meta)) 'LOGO',
      key,
    ].join('+');
  }

  static String? _xkbKeyName(int logicalKeyId) {
    if ((logicalKeyId >= 0x30 && logicalKeyId <= 0x39) ||
        (logicalKeyId >= 0x41 && logicalKeyId <= 0x5a) ||
        (logicalKeyId >= 0x61 && logicalKeyId <= 0x7a)) {
      return String.fromCharCode(logicalKeyId).toLowerCase();
    }
    return _xkbKeys[logicalKeyId] ?? _xkbPunctuation[logicalKeyId];
  }

  static const Map<int, String> _xkbPunctuation = <int, String>{
    0x21: 'exclam',
    0x22: 'quotedbl',
    0x23: 'numbersign',
    0x24: 'dollar',
    0x25: 'percent',
    0x26: 'ampersand',
    0x27: 'apostrophe',
    0x28: 'parenleft',
    0x29: 'parenright',
    0x2a: 'asterisk',
    0x2b: 'plus',
    0x2c: 'comma',
    0x2d: 'minus',
    0x2e: 'period',
    0x2f: 'slash',
    0x3a: 'colon',
    0x3b: 'semicolon',
    0x3c: 'less',
    0x3d: 'equal',
    0x3e: 'greater',
    0x3f: 'question',
    0x40: 'at',
    0x5b: 'bracketleft',
    0x5c: 'backslash',
    0x5d: 'bracketright',
    0x5e: 'asciicircum',
    0x5f: 'underscore',
    0x60: 'grave',
    0x7b: 'braceleft',
    0x7c: 'bar',
    0x7d: 'braceright',
    0x7e: 'asciitilde',
  };

  static final Map<int, String> _xkbKeys = <int, String>{
    LogicalKeyboardKey.space.keyId: 'space',
    LogicalKeyboardKey.enter.keyId: 'Return',
    LogicalKeyboardKey.tab.keyId: 'Tab',
    LogicalKeyboardKey.backspace.keyId: 'BackSpace',
    LogicalKeyboardKey.escape.keyId: 'Escape',
    LogicalKeyboardKey.delete.keyId: 'Delete',
    LogicalKeyboardKey.insert.keyId: 'Insert',
    LogicalKeyboardKey.home.keyId: 'Home',
    LogicalKeyboardKey.end.keyId: 'End',
    LogicalKeyboardKey.pageUp.keyId: 'Page_Up',
    LogicalKeyboardKey.pageDown.keyId: 'Page_Down',
    LogicalKeyboardKey.arrowUp.keyId: 'Up',
    LogicalKeyboardKey.arrowDown.keyId: 'Down',
    LogicalKeyboardKey.arrowLeft.keyId: 'Left',
    LogicalKeyboardKey.arrowRight.keyId: 'Right',
    for (int index = 0; index < 12; index++)
      LogicalKeyboardKey.f1.keyId + index: 'F${index + 1}',
  };
}

class DBusGlobalShortcutsPortal implements GlobalShortcutsPortal {
  DBusGlobalShortcutsPortal({
    this.responseTimeout = const Duration(seconds: 30),
    DBusClient Function()? clientFactory,
  }) : _clientFactory = clientFactory ?? DBusClient.session;

  static const String service = 'org.freedesktop.portal.Desktop';
  static const String appId = 'ai.augustyniak.capture';
  static const String _registryInterface =
      'org.freedesktop.host.portal.Registry';
  static const String _globalInterface =
      'org.freedesktop.portal.GlobalShortcuts';
  static const String _requestInterface = 'org.freedesktop.portal.Request';
  static const String _sessionInterface = 'org.freedesktop.portal.Session';
  static final DBusObjectPath _desktopPath = DBusObjectPath(
    '/org/freedesktop/portal/desktop',
  );

  final Duration responseTimeout;
  final DBusClient Function() _clientFactory;
  DBusClient? _client;
  DBusObjectPath? _sessionPath;
  DBusObjectPath? _pendingRequest;
  StreamSubscription<DBusSignal>? _activatedSubscription;
  int _tokenCounter = 0;

  @override
  Future<Set<String>> bind(
    List<PortalShortcut> shortcuts,
    Future<void> Function(String id, String? activationToken) onActivated,
  ) async {
    await close();
    final DBusClient client = _clientFactory();
    _client = client;
    try {
      final DBusRemoteObject portal = DBusRemoteObject(
        client,
        name: service,
        path: _desktopPath,
      );
      await _registerApp(portal);
      final String? portalOwner = await client
          .getNameOwner(service)
          .timeout(responseTimeout);
      if (portalOwner == null) {
        throw StateError('Portal service is unavailable');
      }

      final _PortalResponse created = await _request(
        client,
        portalOwner,
        () => portal.callMethod(_globalInterface, 'CreateSession', <DBusValue>[
          DBusDict.stringVariant(<String, DBusValue>{
            'handle_token': DBusString(_token('create')),
            'session_handle_token': DBusString(_token('session')),
          }),
        ], replySignature: DBusSignature('o')),
      );
      if (created.code != 0) throw StateError('Portal session was refused');
      final DBusValue? session = created.results['session_handle'];
      if (session == null) throw StateError('Portal returned no session');
      _sessionPath = DBusObjectPath(session.asString());

      _activatedSubscription =
          DBusSignalStream(
            client,
            sender: portalOwner,
            path: _desktopPath,
            interface: _globalInterface,
            name: 'Activated',
            signature: DBusSignature('osta{sv}'),
          ).listen((DBusSignal signal) async {
            if (signal.values[0].asObjectPath() != _sessionPath) return;
            final Map<String, DBusValue> options = signal.values[3]
                .asStringVariantDict();
            await onActivated(
              signal.values[1].asString(),
              options['activation_token']?.asString(),
            );
          });

      final _PortalResponse bound = await _request(
        client,
        portalOwner,
        () => portal.callMethod(_globalInterface, 'BindShortcuts', <DBusValue>[
          _sessionPath!,
          DBusArray(
            DBusSignature('(sa{sv})'),
            shortcuts.map(
              (PortalShortcut shortcut) => DBusStruct(<DBusValue>[
                DBusString(shortcut.id),
                DBusDict.stringVariant(<String, DBusValue>{
                  'description': DBusString(shortcut.description),
                  'preferred_trigger': DBusString(shortcut.preferredTrigger),
                }),
              ]),
            ),
          ),
          const DBusString(''),
          DBusDict.stringVariant(<String, DBusValue>{
            'handle_token': DBusString(_token('bind')),
          }),
        ], replySignature: DBusSignature('o')),
      );
      if (bound.code != 0) {
        await close();
        return <String>{};
      }
      final DBusValue? result = bound.results['shortcuts'];
      if (result is! DBusArray) return <String>{};
      return result.children
          .whereType<DBusStruct>()
          .where((DBusStruct value) {
            final Map<String, DBusValue> options = value.children[1]
                .asStringVariantDict();
            return options['trigger_description']?.asString().isNotEmpty ??
                false;
          })
          .map((DBusStruct value) => value.children.first.asString())
          .toSet();
    } catch (_) {
      await close();
      rethrow;
    }
  }

  Future<_PortalResponse> _request(
    DBusClient client,
    String portalOwner,
    Future<DBusMethodSuccessResponse> Function() call,
  ) async {
    final Completer<_PortalResponse> response = Completer<_PortalResponse>();
    DBusObjectPath? returnedPath;
    final List<DBusSignal> early = <DBusSignal>[];
    final StreamSubscription<DBusSignal> subscription =
        DBusSignalStream(
          client,
          sender: portalOwner,
          interface: _requestInterface,
          name: 'Response',
          signature: DBusSignature('ua{sv}'),
        ).listen((DBusSignal signal) {
          if (returnedPath == null) {
            early.add(signal);
          } else if (signal.path == returnedPath && !response.isCompleted) {
            response.complete(_PortalResponse.fromSignal(signal));
          }
        });
    try {
      final DBusMethodSuccessResponse reply = await call().timeout(
        responseTimeout,
      );
      returnedPath = reply.returnValues.single.asObjectPath();
      _pendingRequest = returnedPath;
      for (final DBusSignal signal in early) {
        if (signal.path == returnedPath && !response.isCompleted) {
          response.complete(_PortalResponse.fromSignal(signal));
        }
      }
      return await response.future.timeout(responseTimeout);
    } on TimeoutException {
      await _closeObject(returnedPath, _requestInterface);
      rethrow;
    } finally {
      _pendingRequest = null;
      await subscription.cancel();
    }
  }

  Future<void> _registerApp(DBusRemoteObject portal) async {
    try {
      await portal
          .callMethod(_registryInterface, 'Register', <DBusValue>[
            const DBusString(appId),
            DBusDict.stringVariant(const <String, DBusValue>{}),
          ], replySignature: DBusSignature(''))
          .timeout(responseTimeout);
    } on DBusUnknownInterfaceException {
      // Older portals identify unsandboxed applications without Registry v1.
    } on DBusUnknownMethodException {
      // Older portals expose no host-app registration method.
    }
  }

  String _token(String purpose) =>
      'aug_${purpose}_${_tokenCounter++}_${Random.secure().nextInt(0x7fffffff)}';

  Future<void> _closeObject(DBusObjectPath? path, String interface) async {
    final DBusClient? client = _client;
    if (client == null || path == null) return;
    try {
      await DBusRemoteObject(client, name: service, path: path)
          .callMethod(
            interface,
            'Close',
            const <DBusValue>[],
            replySignature: DBusSignature(''),
          )
          .timeout(responseTimeout);
    } catch (_) {}
  }

  @override
  Future<void> close() async {
    final DBusClient? client = _client;
    if (client == null) return;
    await _closeObject(_pendingRequest, _requestInterface);
    await _activatedSubscription?.cancel();
    _activatedSubscription = null;
    await _closeObject(_sessionPath, _sessionInterface);
    _sessionPath = null;
    _client = null;
    await client.close();
  }
}

class _PortalResponse {
  const _PortalResponse(this.code, this.results);

  factory _PortalResponse.fromSignal(DBusSignal signal) => _PortalResponse(
    signal.values[0].asUint32(),
    signal.values[1].asStringVariantDict(),
  );

  final int code;
  final Map<String, DBusValue> results;
}
