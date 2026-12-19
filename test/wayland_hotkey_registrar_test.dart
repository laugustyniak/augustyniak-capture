import 'package:augustyniak_capture/features/shortcuts/data/linux_hotkey_registrar.dart';
import 'package:augustyniak_capture/features/shortcuts/data/wayland_hotkey_registrar.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/hotkey_binding.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/shortcut_action.dart';
import 'package:augustyniak_capture/features/shortcuts/domain/window_presenter.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakePortal implements GlobalShortcutsPortal {
  Set<String> accepted = <String>{};
  Object? error;
  int closes = 0;
  int binds = 0;
  bool activateDuringBind = false;
  List<PortalShortcut> shortcuts = const <PortalShortcut>[];
  List<Set<String>> acceptedResponses = <Set<String>>[];
  Future<void> Function(String id, String? token)? onActivated;

  @override
  Future<Set<String>> bind(
    List<PortalShortcut> shortcuts,
    Future<void> Function(String id, String? token) onActivated,
  ) async {
    this.shortcuts = shortcuts;
    this.onActivated = onActivated;
    binds++;
    if (error case final Object failure) throw failure;
    if (activateDuringBind) {
      await onActivated(ShortcutAction.toggleRecording.name, 'token-$binds');
    }
    if (acceptedResponses.isNotEmpty) return acceptedResponses.removeAt(0);
    return accepted;
  }

  @override
  Future<void> close() async => closes++;
}

class _FakeLegacyShortcut implements LegacyRecordingShortcut {
  bool disableResult = true;
  String? trigger = 'CTRL+ALT+r';
  Object? preferredError;
  int disables = 0;
  int restores = 0;

  @override
  Future<String?> preferredTrigger() async {
    if (preferredError case final Object error) throw error;
    return trigger;
  }

  @override
  Future<bool> disable() async {
    disables++;
    return disableResult;
  }

  @override
  Future<void> restore() async => restores++;
}

HotkeyBinding _binding(
  PhysicalKeyboardKey physical,
  LogicalKeyboardKey logical,
) => HotkeyBinding.fromKeys(
  physical: physical,
  logical: logical,
  modifiers: const <HotkeyModifier>{HotkeyModifier.control, HotkeyModifier.alt},
);

WaylandHotkeyRegistrar _registrar(
  _FakePortal portal,
  _FakeLegacyShortcut legacy,
) => WaylandHotkeyRegistrar(
  portal: portal,
  legacyShortcut: legacy,
  delay: (_) async {},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('native Wayland selects the portal and X11 keeps keybinder', () {
    expect(
      buildLinuxHotkeyRegistrar(
        environment: const <String, String>{'XDG_SESSION_TYPE': 'wayland'},
      ),
      isA<WaylandHotkeyRegistrar>(),
    );
    expect(
      buildLinuxHotkeyRegistrar(
        environment: const <String, String>{'WAYLAND_DISPLAY': 'wayland-0'},
      ),
      isA<WaylandHotkeyRegistrar>(),
    );
    expect(
      buildLinuxHotkeyRegistrar(
        environment: const <String, String>{
          'XDG_SESSION_TYPE': 'x11',
          'WAYLAND_DISPLAY': 'wayland-0',
        },
      ),
      isA<LinuxHotkeyRegistrar>(),
    );
  });

  test('grant migrates only after the recording binding is accepted', () async {
    final _FakePortal portal = _FakePortal()
      ..accepted = <String>{ShortcutAction.toggleRecording.name};
    final _FakeLegacyShortcut legacy = _FakeLegacyShortcut();
    final WaylandHotkeyRegistrar registrar = _registrar(portal, legacy);

    final Set<ShortcutAction> rejected = await registrar
        .apply(<ShortcutAction, HotkeyBinding>{
          ShortcutAction.toggleRecording: _binding(
            PhysicalKeyboardKey.keyR,
            LogicalKeyboardKey.keyR,
          ),
          ShortcutAction.newTextNote: _binding(
            PhysicalKeyboardKey.keyN,
            LogicalKeyboardKey.keyN,
          ),
        }, (_) async {});

    expect(legacy.disables, 1);
    expect(portal.binds, 4);
    expect(rejected, isEmpty);
    expect(portal.shortcuts, hasLength(1));
    expect(portal.shortcuts.single.id, 'toggleRecording');
    expect(portal.shortcuts.single.preferredTrigger, 'CTRL+ALT+r');
  });

  test('portal denial leaves the cold-start shortcut untouched', () async {
    final _FakePortal portal = _FakePortal();
    final _FakeLegacyShortcut legacy = _FakeLegacyShortcut();
    final WaylandHotkeyRegistrar registrar = _registrar(portal, legacy);
    final Map<ShortcutAction, HotkeyBinding> bindings =
        <ShortcutAction, HotkeyBinding>{
          ShortcutAction.toggleRecording: _binding(
            PhysicalKeyboardKey.keyR,
            LogicalKeyboardKey.keyR,
          ),
        };

    expect(
      await registrar.apply(bindings, (_) async {}),
      bindings.keys.toSet(),
    );
    expect(legacy.disables, 0);
  });

  test('valid portal grant needs no migration without active legacy', () async {
    final _FakePortal portal = _FakePortal()
      ..accepted = <String>{ShortcutAction.toggleRecording.name}
      ..activateDuringBind = true;
    final _FakeLegacyShortcut legacy = _FakeLegacyShortcut()..trigger = null;
    final List<ShortcutAction> triggered = <ShortcutAction>[];

    final Set<ShortcutAction> rejected = await _registrar(portal, legacy)
        .apply(<ShortcutAction, HotkeyBinding>{
          ShortcutAction.toggleRecording: _binding(
            PhysicalKeyboardKey.keyR,
            LogicalKeyboardKey.keyR,
          ),
        }, triggered.add);

    expect(rejected, isEmpty);
    expect(portal.binds, 1);
    expect(legacy.disables, 0);
    expect(triggered, <ShortcutAction>[ShortcutAction.toggleRecording]);
  });

  test('legacy inspection failure leaves its binding untouched', () async {
    final _FakePortal portal = _FakePortal()
      ..accepted = <String>{ShortcutAction.toggleRecording.name};
    final _FakeLegacyShortcut legacy = _FakeLegacyShortcut()
      ..preferredError = StateError('channel unavailable');
    final Map<ShortcutAction, HotkeyBinding> bindings =
        <ShortcutAction, HotkeyBinding>{
          ShortcutAction.toggleRecording: _binding(
            PhysicalKeyboardKey.keyR,
            LogicalKeyboardKey.keyR,
          ),
        };

    expect(
      await _registrar(portal, legacy).apply(bindings, (_) async {}),
      bindings.keys.toSet(),
    );
    expect(portal.binds, 0);
    expect(legacy.disables, 0);
  });

  test('portal preference uses the machine-readable cold-start key', () async {
    final _FakePortal portal = _FakePortal()
      ..accepted = <String>{ShortcutAction.toggleRecording.name};
    final _FakeLegacyShortcut legacy = _FakeLegacyShortcut()
      ..trigger = 'CTRL+ALT+F9';

    await _registrar(portal, legacy).apply(<ShortcutAction, HotkeyBinding>{
      ShortcutAction.toggleRecording: _binding(
        PhysicalKeyboardKey.keyR,
        LogicalKeyboardKey.keyR,
      ),
    }, (_) async {});

    expect(portal.shortcuts.single.preferredTrigger, 'CTRL+ALT+F9');
  });

  test('failed migration releases the portal and reports refusal', () async {
    final _FakePortal portal = _FakePortal()
      ..accepted = <String>{ShortcutAction.toggleRecording.name};
    final _FakeLegacyShortcut legacy = _FakeLegacyShortcut()
      ..disableResult = false;
    final WaylandHotkeyRegistrar registrar = _registrar(portal, legacy);
    final Map<ShortcutAction, HotkeyBinding> bindings =
        <ShortcutAction, HotkeyBinding>{
          ShortcutAction.toggleRecording: _binding(
            PhysicalKeyboardKey.keyR,
            LogicalKeyboardKey.keyR,
          ),
        };

    expect(
      await registrar.apply(bindings, (_) async {}),
      bindings.keys.toSet(),
    );
    expect(portal.closes, 2);
  });

  test('failed re-grab restores cold start and reports refusal', () async {
    final _FakePortal portal = _FakePortal()
      ..acceptedResponses = <Set<String>>[
        <String>{ShortcutAction.toggleRecording.name},
        <String>{ShortcutAction.toggleRecording.name},
        <String>{ShortcutAction.toggleRecording.name},
        <String>{},
      ];
    final _FakeLegacyShortcut legacy = _FakeLegacyShortcut();
    final WaylandHotkeyRegistrar registrar = _registrar(portal, legacy);
    final Map<ShortcutAction, HotkeyBinding> bindings =
        <ShortcutAction, HotkeyBinding>{
          ShortcutAction.toggleRecording: _binding(
            PhysicalKeyboardKey.keyR,
            LogicalKeyboardKey.keyR,
          ),
        };

    expect(
      await registrar.apply(bindings, (_) async {}),
      bindings.keys.toSet(),
    );
    expect(portal.binds, 4);
    // Initial unregister plus rollback after the second bind was inactive.
    expect(legacy.restores, 2);
  });

  test(
    'the permission bind cannot duplicate the legacy recording action',
    () async {
      final _FakePortal portal = _FakePortal()
        ..accepted = <String>{ShortcutAction.toggleRecording.name}
        ..activateDuringBind = true;
      final List<ShortcutAction> triggered = <ShortcutAction>[];
      final WaylandHotkeyRegistrar registrar = _registrar(
        portal,
        _FakeLegacyShortcut(),
      );

      await registrar.apply(<ShortcutAction, HotkeyBinding>{
        ShortcutAction.toggleRecording: _binding(
          PhysicalKeyboardKey.keyR,
          LogicalKeyboardKey.keyR,
        ),
      }, triggered.add);

      expect(portal.binds, 4);
      expect(triggered, <ShortcutAction>[ShortcutAction.toggleRecording]);
    },
  );

  test(
    'normal unregister restores cold start before releasing portal',
    () async {
      final List<String> order = <String>[];
      final _OrderedPortal portal = _OrderedPortal(order)
        ..accepted = <String>{ShortcutAction.toggleRecording.name};
      final _OrderedLegacyShortcut legacy = _OrderedLegacyShortcut(order);
      final WaylandHotkeyRegistrar registrar = _registrar(portal, legacy);
      await registrar.apply(<ShortcutAction, HotkeyBinding>{
        ShortcutAction.toggleRecording: _binding(
          PhysicalKeyboardKey.keyR,
          LogicalKeyboardKey.keyR,
        ),
      }, (_) async {});
      order.clear();

      await registrar.unregisterAll();

      expect(order, <String>['restore', 'close']);
    },
  );

  test('a failing restore degrades apply instead of throwing', () async {
    final _FakePortal portal = _FakePortal()
      ..accepted = <String>{ShortcutAction.toggleRecording.name};
    final _ThrowingRestoreLegacyShortcut legacy =
        _ThrowingRestoreLegacyShortcut();
    final WaylandHotkeyRegistrar registrar = _registrar(portal, legacy);

    final Set<ShortcutAction> rejected = await registrar
        .apply(<ShortcutAction, HotkeyBinding>{
          ShortcutAction.toggleRecording: _binding(
            PhysicalKeyboardKey.keyR,
            LogicalKeyboardKey.keyR,
          ),
        }, (_) async {});

    expect(legacy.restores, greaterThan(0));
    expect(rejected, isEmpty);
  });

  test('activation token exists only while the action is dispatched', () async {
    final _FakePortal portal = _FakePortal()
      ..accepted = <String>{ShortcutAction.toggleRecording.name};
    final WaylandHotkeyRegistrar registrar = _registrar(
      portal,
      _FakeLegacyShortcut(),
    );
    final List<String?> seen = <String?>[];
    await registrar.apply(
      <ShortcutAction, HotkeyBinding>{
        ShortcutAction.toggleRecording: _binding(
          PhysicalKeyboardKey.keyR,
          LogicalKeyboardKey.keyR,
        ),
      },
      (_) async {
        await Future<void>.delayed(Duration.zero);
        seen.add(WindowActivation.token);
      },
    );

    await portal.onActivated!('toggleRecording', 'compositor-token');

    expect(seen, <String?>['compositor-token']);
    expect(WindowActivation.token, isNull);
  });

  test('native migration toggles only the recording URL entry', () async {
    const MethodChannel channel = MethodChannel('test/legacy-recording');
    final List<MethodCall> calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          calls.add(call);
          return call.method == 'legacyRecordingShortcutTrigger'
              ? 'CTRL+ALT+r'
              : true;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    const NativeLegacyRecordingShortcut shortcut =
        NativeLegacyRecordingShortcut(channel: channel);

    expect(await shortcut.disable(), isTrue);
    await shortcut.restore();
    await shortcut.preferredTrigger();

    expect(calls.map((MethodCall call) => call.method), <String>[
      'setLegacyRecordingShortcutEnabled',
      'setLegacyRecordingShortcutEnabled',
      'legacyRecordingShortcutTrigger',
    ]);
    expect(calls.map((MethodCall call) => call.arguments), <Object?>[
      false,
      true,
      null,
    ]);
  });
}

class _OrderedPortal extends _FakePortal {
  _OrderedPortal(this.order);

  final List<String> order;

  @override
  Future<void> close() async {
    order.add('close');
    await super.close();
  }
}

class _ThrowingRestoreLegacyShortcut extends _FakeLegacyShortcut {
  @override
  Future<void> restore() async {
    restores++;
    throw MissingPluginException('no window channel');
  }
}

class _OrderedLegacyShortcut extends _FakeLegacyShortcut {
  _OrderedLegacyShortcut(this.order);

  final List<String> order;

  @override
  Future<void> restore() async {
    order.add('restore');
    await super.restore();
  }
}
