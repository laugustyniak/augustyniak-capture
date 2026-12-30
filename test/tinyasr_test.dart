import 'dart:convert';
import 'dart:io';

import 'package:augustyniak_capture/features/settings/domain/app_settings.dart';
import 'package:augustyniak_capture/features/settings/domain/provider_profile.dart';
import 'package:augustyniak_capture/features/settings/presentation/settings_controller.dart';
import 'package:augustyniak_capture/features/transcription/data/audio_decoder.dart';
import 'package:augustyniak_capture/features/transcription/data/local_transcription_service.dart';
import 'package:augustyniak_capture/features/transcription/data/tinyasr_ffi_engine.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:augustyniak_capture/features/transcription/data/whisper_model_store.dart';
import 'package:augustyniak_capture/features/transcription/domain/local_transcription_engine.dart';
import 'package:augustyniak_capture/features/transcription/domain/tinyasr_model.dart';
import 'package:augustyniak_capture/features/transcription/domain/whisper_model.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'support/harness.dart';

/// Serves one body per URL, so the pack and its VAD are told apart.
class _FakeHttp extends http.BaseClient {
  _FakeHttp(this.bodies);

  final Map<String, List<int>> bodies;
  final List<String> requested = <String>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final String name = request.url.pathSegments.last;
    requested.add(name);
    final List<int>? body = bodies[name];
    return http.StreamedResponse(
      Stream<List<int>>.value(body ?? const <int>[]),
      body == null ? 404 : 200,
      contentLength: body?.length,
    );
  }
}

class _AvailableDecoder implements AudioDecoder {
  @override
  bool get isAvailable => true;
  @override
  Future<DecodedAudio> decodeToPcm(File audio) async =>
      throw UnimplementedError();
}

class _ReadyEngine implements LocalTranscriptionEngine {
  @override
  bool get isAvailable => true;
  @override
  String? get unavailableReason => null;
  @override
  Future<String> transcribe({
    required File audio,
    required String modelPath,
    String? language,
  }) async {
    this.modelPath = modelPath;
    return 'text';
  }

  String? modelPath;
}

WhisperModel _gzModel(
  String id,
  List<int> packed, {
  WhisperModel? companion,
  String? pin,
}) => WhisperModel(
  id: id,
  label: id,
  url: Uri.parse('https://models.invalid/$id.gz'),
  approximateBytes: packed.length,
  note: 'a fixture',
  sha256: pin ?? sha256.convert(packed).toString(),
  fileName: '$id.bin',
  gzipped: true,
  companion: companion,
);

void main() {
  group('catalog', () {
    test('every artifact is pinned to a commit and a checksum', () {
      final WhisperModel pl = TinyAsrModelCatalog.all.single;
      expect(pl.language, 'pl');
      expect(pl.companion, isNotNull);
      for (final WhisperModel model in <WhisperModel>[pl, pl.companion!]) {
        expect(model.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
        expect(model.gzipped, isTrue);
        // A branch name would let upstream replace the file under the pin.
        expect(model.url.path, matches(RegExp(r'/[0-9a-f]{40}/models/')));
        expect(model.url.path, endsWith('.gz'));
      }
    });

    test('the pins belong to the commit the library is built from', () {
      final String cmake = File('native/tinyasr.cmake').readAsStringSync();
      final String ref = RegExp(
        r'AUG_TINYASR_REF "([0-9a-f]{40})"',
      ).firstMatch(cmake)!.group(1)!;
      expect(TinyAsrModelCatalog.all.single.url.path, contains(ref));
    });

    test('one lookup covers both engines and ids do not collide', () {
      final List<String> ids = <String>[
        for (final WhisperModel model in LocalModelCatalog.all) model.id,
      ];
      expect(ids.toSet(), hasLength(ids.length));
      expect(
        LocalModelCatalog.byId(TinyAsrModelCatalog.all.single.id),
        isNotNull,
      );
      expect(LocalModelCatalog.byId('tiny-q5_1'), isNotNull);
    });
  });

  group('the profile kind', () {
    const ProviderProfile local = ProviderProfile(
      id: 't1',
      name: 'TinyASR',
      endpoint: '',
      kind: ProfileKind.localTinyAsr,
      model: 'tinyasr-pl-cs-sk',
      language: 'pl',
    );

    test('round-trips and never becomes a remote service', () {
      final ProviderProfile read = ProviderProfile.fromJson(local.toJson());
      expect(read.kind, ProfileKind.localTinyAsr);
      expect(read.language, 'pl');
      expect(ProfileKind.localTinyAsr.isRemote, isFalse);
      expect(
        read
            .copyWith(
              endpoint: 'https://api.openai.com/v1/audio/transcriptions',
            )
            .toService(),
        isA<DisabledTranscriptionService>(),
      );
    });

    test(
      'legacy: settings written before this kind existed load unchanged',
      () {
        final AppSettings settings = AppSettings.fromJson(<String, dynamic>{
          'profiles': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'a',
              'name': 'Old',
              'endpoint': 'https://x.pl',
            },
            <String, dynamic>{
              'id': 'b',
              'name': 'Base',
              'endpoint': '',
              'kind': 'localWhisper',
              'model': 'base-q5_1',
            },
          ],
          'activeProfileId': 'b',
        });

        expect(
          settings.profiles.map((ProviderProfile it) => it.kind),
          <ProfileKind>[ProfileKind.transcription, ProfileKind.localWhisper],
        );
        expect(settings.activeProfile!.model, 'base-q5_1');
        expect(settings.activeProfile!.language, isNull);
      },
    );

    test('a build that lacks a kind reads it inertly', () {
      final ProviderProfile asOldBuildReadsIt = ProviderProfile.fromJson(
        <String, dynamic>{...local.toJson(), 'kind': 'aKindFromTheFuture'},
      );
      expect(asOldBuildReadsIt.kind, ProfileKind.transcription);
      expect(
        asOldBuildReadsIt.toService(),
        isA<DisabledTranscriptionService>(),
      );
    });

    test('choosing the model creates one profile with its language', () async {
      final SettingsController controller = buildSettingsController(
        tinyAsrEngine: _ReadyEngine(),
      );
      await controller.initialize();
      final WhisperModel pl = TinyAsrModelCatalog.all.single;

      await controller.useLocalModel(pl);
      await controller.useLocalModel(pl);

      final ProviderProfile made = controller.profiles.single;
      expect(made.kind, ProfileKind.localTinyAsr);
      expect(made.model, pl.id);
      expect(made.language, 'pl');
      expect(controller.activeLocalModelId, pl.id);
      expect(controller.transcriptionService, isA<LocalTranscriptionService>());
    });

    test('each kind asks its own engine', () async {
      final SettingsController controller = buildSettingsController(
        stored: const AppSettings(
          profiles: <ProviderProfile>[local],
          activeProfileId: 't1',
        ),
        localEngine: _ReadyEngine(),
      );
      await controller.initialize();

      // Whisper is available; this build offers no TinyASR, and the capture
      // must say so rather than run a tinyasr pack through whisper.
      await expectLater(
        controller.transcriptionService.transcribe(File('/nonexistent')),
        throwsA(isA<LocalTranscriptionUnavailableException>()),
      );
    });
  });

  group('availability', () {
    test('a missing library names the path rather than throwing', () {
      final TinyAsrFfiEngine engine = TinyAsrFfiEngine(
        decoder: _AvailableDecoder(),
        libraryPath: '/nonexistent/libaugustyniak_tinyasr.so',
      );
      expect(engine.isAvailable, isFalse);
      expect(
        engine.unavailableReason,
        contains('/nonexistent/libaugustyniak_tinyasr.so'),
      );
      expect(
        engine.transcribe(audio: File('/x.m4a'), modelPath: '/m.tzf'),
        throwsA(isA<LocalTranscriptionUnavailableException>()),
      );
    });

    test('a build with no decoder says so', () {
      final TinyAsrFfiEngine engine = TinyAsrFfiEngine(
        libraryPath: '/nonexistent/libaugustyniak_tinyasr.so',
      );
      expect(engine.isAvailable, isFalse);
      expect(engine.unavailableReason, contains('decoder'));
    });

    test('the library is found beside the executable, never by bare name', () {
      expect(
        TinyAsrFfiEngine.defaultLibraryPath(),
        endsWith('libaugustyniak_tinyasr.so'),
      );
      if (Platform.isLinux) {
        expect(TinyAsrFfiEngine.defaultLibraryPath(), contains('/lib/'));
      }
    });
  });

  group('joining words', () {
    test('spaces words, except the ones written without one', () {
      expect(
        joinTinyAsrWords(
          '[[{"text":"Zażółć","start":0.0,"end":0.5},'
          '{"text":"gęślą","start":0.5,"end":0.9}],'
          '[{"text":"jaźń.","start":1.0,"end":1.4},'
          '{"text":"\\u0009\\"x\\"","start":1.4,"end":1.5,"join":true}]]',
        ),
        'Zażółć gęślą jaźń.\t"x"',
      );
    });

    test('no speech is empty text', () {
      expect(joinTinyAsrWords('[]'), '');
    });
  });

  group('installing a gzipped pack with its VAD', () {
    late Directory dir;
    final List<int> weights = utf8.encode('weights ' * 100);
    final List<int> vadBytes = utf8.encode('vad ' * 100);
    final List<int> packed = gzip.encode(weights);
    final List<int> packedVad = gzip.encode(vadBytes);

    setUp(() => dir = Directory.systemTemp.createTempSync('aug_tinyasr_'));
    tearDown(() => dir.deleteSync(recursive: true));

    WhisperModelStore storeWith(http.Client client) =>
        WhisperModelStore(directoryProvider: () async => dir, client: client);

    List<String> names() => <String>[
      for (final FileSystemEntity entry in dir.listSync())
        p.basename(entry.path),
    ]..sort();

    test('verifies the download, then unpacks both', () async {
      final WhisperModel vad = _gzModel('vad', packedVad);
      final WhisperModel model = _gzModel('pack', packed, companion: vad);
      final _FakeHttp client = _FakeHttp(<String, List<int>>{
        'pack.gz': packed,
        'vad.gz': packedVad,
      });

      final InstalledModel installed = await storeWith(client).download(model);

      expect(File(installed.path).readAsBytesSync(), weights);
      expect(installed.bytes, weights.length);
      expect(installed.verified, isTrue);
      expect(File(p.join(dir.path, 'vad.bin')).readAsBytesSync(), vadBytes);
      expect(names(), <String>[
        'pack.bin',
        'pack.bin.sha256',
        'vad.bin',
        'vad.bin.sha256',
      ]);
    });

    test('a wrong checksum leaves nothing behind', () async {
      final WhisperModel model = _gzModel('pack', packed, pin: 'a' * 64);
      final _FakeHttp client = _FakeHttp(<String, List<int>>{
        'pack.gz': packed,
      });

      await expectLater(
        storeWith(client).download(model),
        throwsA(isA<ModelDownloadException>()),
      );
      expect(names(), isEmpty);
    });

    test('bytes that do not unpack leave nothing behind', () async {
      final List<int> junk = utf8.encode('not gzip at all');
      final _FakeHttp client = _FakeHttp(<String, List<int>>{'pack.gz': junk});

      await expectLater(
        storeWith(client).download(_gzModel('pack', junk)),
        throwsA(isA<ModelDownloadException>()),
      );
      expect(names(), isEmpty);
    });

    test('a failed pack download does not leave its VAD behind', () async {
      final WhisperModel model = _gzModel(
        'pack',
        packed,
        companion: _gzModel('vad', packedVad),
      );
      final _FakeHttp client = _FakeHttp(<String, List<int>>{
        'vad.gz': packedVad,
      });

      await expectLater(
        storeWith(client).download(model),
        throwsA(isA<ModelDownloadException>()),
      );
      expect(names(), isEmpty);
    });

    test('a changed VAD pin fetches it again', () async {
      final _FakeHttp client = _FakeHttp(<String, List<int>>{
        'pack.gz': packed,
        'vad.gz': packedVad,
      });
      await storeWith(client).download(
        _gzModel('pack', packed, companion: _gzModel('vad', packedVad)),
      );

      final List<int> newVad = utf8.encode('newer vad ' * 50);
      client.bodies['vad.gz'] = gzip.encode(newVad);
      final InstalledModel installed = await storeWith(client).download(
        _gzModel(
          'pack',
          packed,
          companion: _gzModel('vad', client.bodies['vad.gz']!),
        ),
      );

      expect(File(p.join(dir.path, 'vad.bin')).readAsBytesSync(), newVad);
      expect(installed.verified, isTrue);
    });

    test('verified means the pack and its VAD both are', () async {
      final WhisperModel pl = TinyAsrModelCatalog.all.single;
      final WhisperModelStore store = storeWith(
        _FakeHttp(<String, List<int>>{}),
      );
      File marker(WhisperModel model) => File(
        p.join(
          dir.path,
          '${model.fileName}${WhisperModelStore.verifiedSuffix}',
        ),
      );
      for (final WhisperModel model in <WhisperModel>[pl, pl.companion!]) {
        File(p.join(dir.path, model.fileName)).writeAsStringSync('bytes');
        marker(model).writeAsStringSync(model.sha256!);
      }
      expect((await store.installed()).single.verified, isTrue);

      marker(pl.companion!).writeAsStringSync('b' * 64);
      expect((await store.installed()).single.verified, isFalse);
    });

    test('the store resolves an installed pack for a local profile', () async {
      final WhisperModel pl = TinyAsrModelCatalog.all.single;
      for (final WhisperModel model in <WhisperModel>[pl, pl.companion!]) {
        File(p.join(dir.path, model.fileName)).writeAsStringSync('bytes');
      }
      final _ReadyEngine engine = _ReadyEngine();
      final SettingsController controller = SettingsController(
        repository: FakeSettingsRepository(),
        tinyAsrEngine: engine,
        localModelPath: storeWith(_FakeHttp(<String, List<int>>{})).pathFor,
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      await controller.useLocalModel(pl);
      final File audio = File(p.join(dir.path, 'a.m4a'))
        ..writeAsStringSync('audio');

      await controller.transcriptionService.transcribe(audio);

      expect(engine.modelPath, p.join(dir.path, pl.fileName));
    });

    test('a pack without its VAD is not installed', () async {
      final WhisperModel pl = TinyAsrModelCatalog.all.single;
      final WhisperModelStore store = storeWith(
        _FakeHttp(<String, List<int>>{}),
      );
      File(p.join(dir.path, pl.fileName)).writeAsStringSync('pack');

      expect(await store.pathFor(pl.id), isNull);
      expect(await store.installed(), isEmpty);

      File(p.join(dir.path, pl.companion!.fileName)).writeAsStringSync('vad');
      expect(await store.pathFor(pl.id), endsWith(pl.fileName));
      expect((await store.installed()).single.id, pl.id);

      expect(await store.delete(pl.id), isTrue);
      expect(names(), isEmpty);
    });
  });

  test('the shell hands the settings controller the model store', () {
    // Without it every local profile reports its model as not installed, and
    // no unit test of the controller can see that: the default answers null.
    final String shell = File(
      'lib/features/recordings/presentation/recordings_page.dart',
    ).readAsStringSync();
    expect(
      shell,
      matches(RegExp(r'localModelPath:\s*WhisperModelStore\(\)\.pathFor')),
    );
    expect(shell, contains('TinyAsrFfiEngine('));
  });
}
