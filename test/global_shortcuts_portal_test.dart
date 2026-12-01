import 'dart:async';
import 'dart:io';

import 'package:augustyniak_capture/features/shortcuts/data/wayland_hotkey_registrar.dart';
import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';

const String _globalInterface = 'org.freedesktop.portal.GlobalShortcuts';
const String _registryInterface = 'org.freedesktop.host.portal.Registry';
const String _requestInterface = 'org.freedesktop.portal.Request';

class _CloseObject extends DBusObject {
  _CloseObject(super.path);

  int closes = 0;

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.name == 'Close') {
      closes++;
      return DBusMethodSuccessResponse();
    }
    return DBusMethodErrorResponse.unknownMethod();
  }
}

class _PortalObject extends DBusObject {
  _PortalObject(this.service)
    : super(DBusObjectPath('/org/freedesktop/portal/desktop'));

  final DBusClient service;
  late _CloseObject session;
  final List<String> calls = <String>[];
  int serial = 0;
  int bindResponseCode = 0;
  bool hangBind = false;
  bool returnDisabledShortcut = false;
  bool registered = false;

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    calls.add('${call.interface}.${call.name}');
    if (call.interface == _registryInterface && call.name == 'Register') {
      expect(call.values.first.asString(), DBusGlobalShortcutsPortal.appId);
      registered = true;
      return DBusMethodSuccessResponse();
    }
    if (call.interface != _globalInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    if (call.name == 'CreateSession') {
      if (!registered) {
        return DBusMethodErrorResponse(
          'org.freedesktop.portal.Error.NotAllowed',
          const <DBusValue>[DBusString('An app id is required')],
        );
      }
      session = _CloseObject(
        DBusObjectPath('/org/freedesktop/portal/desktop/session/test/current'),
      );
      await service.registerObject(session);
      return _respond(<String, DBusValue>{
        'session_handle': DBusString(session.path.value),
      });
    }
    if (call.name == 'BindShortcuts') {
      if (hangBind) return Completer<DBusMethodResponse>().future;
      expect(
        call.values.map((DBusValue value) => value.signature.value),
        <String>['o', 'a(sa{sv})', 's', 'a{sv}'],
      );
      final DBusArray requested = call.values[1] as DBusArray;
      return _respond(<String, DBusValue>{
        'shortcuts': DBusArray(
          DBusSignature('(sa{sv})'),
          requested.children.whereType<DBusStruct>().map(
            (DBusStruct shortcut) => DBusStruct(<DBusValue>[
              shortcut.children.first,
              DBusDict.stringVariant(<String, DBusValue>{
                if (!returnDisabledShortcut)
                  'trigger_description': const DBusString('Ctrl+Alt+R'),
              }),
            ]),
          ),
        ),
      }, code: bindResponseCode);
    }
    return DBusMethodErrorResponse.unknownMethod();
  }

  Future<DBusMethodSuccessResponse> _respond(
    Map<String, DBusValue> results, {
    int code = 0,
  }) async {
    final _CloseObject request = _CloseObject(
      DBusObjectPath(
        '/org/freedesktop/portal/desktop/request/test/${serial++}',
      ),
    );
    await service.registerObject(request);
    // Deliberately signal before returning the request path. Real portals are
    // allowed to complete this quickly, so the client must buffer it.
    await request.emitSignal(_requestInterface, 'Response', <DBusValue>[
      DBusUint32(code),
      DBusDict.stringVariant(results),
    ]);
    return DBusMethodSuccessResponse(<DBusValue>[request.path]);
  }

  Future<void> activate(DBusObjectPath sessionPath, String token) =>
      emitSignal(_globalInterface, 'Activated', <DBusValue>[
        sessionPath,
        const DBusString('toggleRecording'),
        const DBusUint64(1),
        DBusDict.stringVariant(<String, DBusValue>{
          'activation_token': DBusString(token),
        }),
      ]);
}

class _Fixture {
  _Fixture._(this.server, this.service, this.object, this.portal);

  final DBusServer server;
  final DBusClient service;
  final _PortalObject object;
  final DBusGlobalShortcutsPortal portal;

  static Future<_Fixture> create({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final DBusServer server = DBusServer();
    final DBusAddress address = await server.listenAddress(
      DBusAddress.unix(dir: Directory.systemTemp),
    );
    final DBusClient service = DBusClient(address);
    await service.requestName(DBusGlobalShortcutsPortal.service);
    final _PortalObject object = _PortalObject(service);
    await service.registerObject(object);
    return _Fixture._(
      server,
      service,
      object,
      DBusGlobalShortcutsPortal(
        responseTimeout: timeout,
        clientFactory: () => DBusClient(address),
      ),
    );
  }

  Future<void> close() async {
    await portal.close();
    await service.close();
    await server.close();
  }
}

const List<PortalShortcut> _recordShortcut = <PortalShortcut>[
  PortalShortcut(
    id: 'toggleRecording',
    description: 'Start/stop recording',
    preferredTrigger: 'CTRL+ALT+r',
  ),
];

void main() {
  test(
    'registers the host app before creating and binding a session',
    () async {
      final _Fixture fixture = await _Fixture.create();
      addTearDown(fixture.close);

      expect(
        await fixture.portal.bind(_recordShortcut, (_, _) async {}),
        <String>{'toggleRecording'},
      );
      expect(fixture.object.calls.take(3), <String>[
        '$_registryInterface.Register',
        '$_globalInterface.CreateSession',
        '$_globalInterface.BindShortcuts',
      ]);
    },
  );

  test('forwards only activations for the current session', () async {
    final _Fixture fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final List<String> activations = <String>[];
    final Completer<void> activated = Completer<void>();
    await fixture.portal.bind(_recordShortcut, (
      String id,
      String? token,
    ) async {
      activations.add('$id:$token');
      activated.complete();
    });

    await fixture.object.activate(
      DBusObjectPath('/org/freedesktop/portal/desktop/session/test/stale'),
      'stale',
    );
    await fixture.object.activate(fixture.object.session.path, 'fresh');
    await activated.future.timeout(const Duration(seconds: 2));

    expect(activations, <String>['toggleRecording:fresh']);
  });

  test('a denied binding closes its granted session', () async {
    final _Fixture fixture = await _Fixture.create();
    addTearDown(fixture.close);
    fixture.object.bindResponseCode = 1;

    expect(
      await fixture.portal.bind(_recordShortcut, (_, _) async {}),
      isEmpty,
    );
    expect(fixture.object.session.closes, 1);
  });

  test(
    'an id without a compositor trigger is not an accepted binding',
    () async {
      final _Fixture fixture = await _Fixture.create();
      addTearDown(fixture.close);
      fixture.object.returnDisabledShortcut = true;

      expect(
        await fixture.portal.bind(_recordShortcut, (_, _) async {}),
        isEmpty,
      );
    },
  );

  test('a timed-out bind closes its granted session', () async {
    final _Fixture fixture = await _Fixture.create(
      timeout: const Duration(milliseconds: 50),
    );
    addTearDown(fixture.close);
    fixture.object.hangBind = true;

    await expectLater(
      fixture.portal.bind(_recordShortcut, (_, _) async {}),
      throwsA(isA<TimeoutException>()),
    );
    expect(fixture.object.session.closes, 1);
  });
}
