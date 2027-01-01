import 'package:flutter_test/flutter_test.dart';
import 'package:augustyniak_capture/features/settings/data/settings_repository.dart';
import 'package:augustyniak_capture/features/settings/domain/app_settings.dart';
import 'package:augustyniak_capture/features/settings/domain/session_host.dart';
import 'package:augustyniak_capture/features/settings/domain/animation_speed.dart';
import 'package:augustyniak_capture/features/settings/domain/app_theme_mode.dart';
import 'package:augustyniak_capture/features/settings/domain/audio_config.dart';
import 'package:augustyniak_capture/features/settings/domain/provider_profile.dart';
import 'package:augustyniak_capture/features/settings/domain/queue_density.dart';
import 'package:augustyniak_capture/features/settings/domain/queue_sort.dart';
import 'package:augustyniak_capture/features/settings/presentation/settings_controller.dart';
import 'package:augustyniak_capture/features/enrichment/data/http_chat_enrichment_service.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_defaults.dart';
import 'package:augustyniak_capture/features/enrichment/domain/enrichment_service.dart';
import 'package:augustyniak_capture/features/processing/data/http_vision_ocr_service.dart';
import 'package:augustyniak_capture/features/processing/data/ocr_service.dart';
import 'package:augustyniak_capture/features/recordings/domain/note_vault.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';

/// In-memory stand-in so controller tests need no path_provider bindings.
/// Extends the real repository and overrides only the IO methods, so
/// `settingsFile()` (which touches path_provider) is never reached.
class _FakeSettingsRepository extends SettingsRepository {
  AppSettings? stored;
  int saveCount = 0;

  @override
  Future<AppSettings?> load() async => stored;

  @override
  Future<void> save(AppSettings settings) async {
    stored = settings;
    saveCount++;
  }
}

/// A load that never succeeds — a malformed stored row, say. `initialize()`
/// catches this into `_error` and leaves settings at `AppSettings.empty`,
/// never actually loaded.
class _ThrowingLoadSettingsRepository extends SettingsRepository {
  int saveCount = 0;

  @override
  Future<AppSettings?> load() async => throw const FormatException('bad json');

  @override
  Future<void> save(AppSettings settings) async {
    saveCount++;
  }
}

void main() {
  group('ProviderProfile', () {
    test('JSON round-trip preserves every field', () {
      const ProviderProfile original = ProviderProfile(
        id: 'p1',
        name: 'OpenAI',
        endpoint: 'https://api.openai.com/v1/audio/transcriptions',
        model: 'whisper-1',
        language: 'pl',
        bearerToken: 'sk-secret',
      );

      final ProviderProfile restored = ProviderProfile.fromJson(
        original.toJson(),
      );

      expect(restored.id, 'p1');
      expect(restored.name, 'OpenAI');
      expect(restored.endpoint, original.endpoint);
      expect(restored.model, 'whisper-1');
      expect(restored.language, 'pl');
      expect(restored.bearerToken, 'sk-secret');
    });

    test('fromJson defaults name and endpoint when absent', () {
      final ProviderProfile restored = ProviderProfile.fromJson(
        <String, dynamic>{'id': 'x'},
      );

      expect(restored.id, 'x');
      expect(restored.name, 'Profile');
      expect(restored.endpoint, '');
      expect(restored.hasEndpoint, isFalse);
    });

    test('host extracts the domain from the endpoint', () {
      const ProviderProfile profile = ProviderProfile(
        id: 'p',
        name: 'Groq',
        endpoint: 'https://api.groq.com/openai/v1/audio/transcriptions',
      );
      expect(profile.host, 'api.groq.com');
    });

    test(
      'toService returns a configured HTTP service for a valid endpoint',
      () {
        const ProviderProfile profile = ProviderProfile(
          id: 'p',
          name: 'OpenAI',
          endpoint: 'https://api.openai.com/v1/audio/transcriptions',
          model: 'whisper-1',
        );
        expect(profile.toService(), isA<HttpWhisperTranscriptionService>());
      },
    );

    test(
      'toService degrades to disabled for a blank or schemeless endpoint',
      () {
        const ProviderProfile blank = ProviderProfile(
          id: 'p',
          name: 'x',
          endpoint: '',
        );
        const ProviderProfile schemeless = ProviderProfile(
          id: 'q',
          name: 'y',
          endpoint: 'not-a-url',
        );

        expect(blank.toService(), isA<DisabledTranscriptionService>());
        expect(schemeless.toService(), isA<DisabledTranscriptionService>());
      },
    );

    test('copyWith can clear nullable fields', () {
      const ProviderProfile profile = ProviderProfile(
        id: 'p',
        name: 'x',
        endpoint: 'https://h/e',
        model: 'm',
        bearerToken: 't',
      );
      final ProviderProfile cleared = profile.copyWith(
        clearModel: true,
        clearBearerToken: true,
      );

      expect(cleared.model, isNull);
      expect(cleared.bearerToken, isNull);
      expect(cleared.endpoint, 'https://h/e');
    });

    group('supportsVision', () {
      test('transcription and local profiles return false', () {
        const ProviderProfile transcription = ProviderProfile(
          id: 'p1',
          name: 'Whisper',
          endpoint: 'https://api.openai.com/v1/audio/transcriptions',
          kind: ProfileKind.transcription,
          model: 'whisper-1',
        );
        const ProviderProfile local = ProviderProfile(
          id: 'p2',
          name: 'Local',
          endpoint: '',
          kind: ProfileKind.localWhisper,
          model: 'ggml-base.bin',
        );

        expect(transcription.supportsVision, isFalse);
        expect(local.supportsVision, isFalse);
      });

      test('Groq enrichment endpoints return false', () {
        const ProviderProfile groqChat = ProviderProfile(
          id: 'p1',
          name: 'Groq Chat',
          endpoint: 'https://api.groq.com/openai/v1/chat/completions',
          kind: ProfileKind.enrichment,
          model: 'llama-3.3-70b-versatile',
        );
        const ProviderProfile groqNoModel = ProviderProfile(
          id: 'p2',
          name: 'Groq',
          endpoint: 'https://api.groq.com/openai/v1/chat/completions',
          kind: ProfileKind.enrichment,
        );

        expect(groqChat.supportsVision, isFalse);
        expect(groqNoModel.supportsVision, isFalse);
      });

      test('hosted vision presets return true', () {
        const ProviderProfile openAi = ProviderProfile(
          id: 'p1',
          name: 'OpenAI',
          endpoint: 'https://api.openai.com/v1/chat/completions',
          kind: ProfileKind.enrichment,
          model: 'gpt-5.6-luna',
        );
        const ProviderProfile anthropic = ProviderProfile(
          id: 'p2',
          name: 'Anthropic',
          endpoint: 'https://api.anthropic.com/v1/chat/completions',
          kind: ProfileKind.enrichment,
          model: 'claude-haiku-4-5',
        );
        const ProviderProfile gemini = ProviderProfile(
          id: 'p3',
          name: 'Gemini',
          endpoint:
              'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
          kind: ProfileKind.enrichment,
          model: 'gemini-3.6-flash',
        );

        expect(openAi.supportsVision, isTrue);
        expect(anthropic.supportsVision, isTrue);
        expect(gemini.supportsVision, isTrue);
      });

      test('local Ollama vision models return true, text-only return false', () {
        const ProviderProfile qwen = ProviderProfile(
          id: 'p1',
          name: 'Ollama Qwen',
          endpoint: 'http://localhost:11434/v1/chat/completions',
          kind: ProfileKind.enrichment,
          model: 'qwen2.5vl',
        );
        const ProviderProfile llamaVision = ProviderProfile(
          id: 'p2',
          name: 'Ollama Llama Vision',
          endpoint: 'http://localhost:11434/v1/chat/completions',
          kind: ProfileKind.enrichment,
          model: 'llama3.2-vision',
        );
        const ProviderProfile gemma3 = ProviderProfile(
          id: 'p3',
          name: 'Ollama Gemma3',
          endpoint: 'http://localhost:11434/v1/chat/completions',
          kind: ProfileKind.enrichment,
          model: 'gemma3',
        );
        const ProviderProfile textOnly = ProviderProfile(
          id: 'p4',
          name: 'Ollama Llama3',
          endpoint: 'http://localhost:11434/v1/chat/completions',
          kind: ProfileKind.enrichment,
          model: 'llama3:8b',
        );

        expect(qwen.supportsVision, isTrue);
        expect(llamaVision.supportsVision, isTrue);
        expect(gemma3.supportsVision, isTrue);
        expect(textOnly.supportsVision, isFalse);
      });

      test('custom endpoints default to true unless known text-only', () {
        const ProviderProfile customDefault = ProviderProfile(
          id: 'p1',
          name: 'Custom',
          endpoint: 'https://custom-ai.internal/v1/chat/completions',
          kind: ProfileKind.enrichment,
        );
        const ProviderProfile customUnknownModel = ProviderProfile(
          id: 'p2',
          name: 'Custom Model',
          endpoint: 'https://custom-ai.internal/v1/chat/completions',
          kind: ProfileKind.enrichment,
          model: 'internlm-xcomposer',
        );
        const ProviderProfile customTextOnly = ProviderProfile(
          id: 'p3',
          name: 'Custom Text',
          endpoint: 'https://custom-ai.internal/v1/chat/completions',
          kind: ProfileKind.enrichment,
          model: 'gpt-3.5-turbo',
        );
        const ProviderProfile customMistral = ProviderProfile(
          id: 'p4',
          name: 'Custom Mistral',
          endpoint: 'https://custom-ai.internal/v1/chat/completions',
          kind: ProfileKind.enrichment,
          model: 'mistral:latest',
        );

        expect(customDefault.supportsVision, isTrue);
        expect(customUnknownModel.supportsVision, isTrue);
        expect(customTextOnly.supportsVision, isFalse);
        expect(customMistral.supportsVision, isFalse);
      });
    });
  });

  group('AudioConfig', () {
    test('JSON round-trip', () {
      const AudioConfig original = AudioConfig(
        sampleRate: 44100,
        numChannels: 2,
        bitRate: 128000,
      );
      final AudioConfig restored = AudioConfig.fromJson(original.toJson());

      expect(restored, original);
      expect(restored.isMono, isFalse);
    });

    test('fromJson defaults every field on empty JSON', () {
      final AudioConfig restored = AudioConfig.fromJson(<String, dynamic>{});
      expect(restored, AudioConfig.defaults);
      expect(restored.sampleRate, 16000);
      expect(restored.isMono, isTrue);
    });

    test('value equality and hashCode', () {
      const AudioConfig a = AudioConfig(sampleRate: 16000);
      const AudioConfig b = AudioConfig(sampleRate: 16000);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });
  });

  group('AppSettings', () {
    test('JSON round-trip preserves profiles, active id and audio', () {
      const AppSettings original = AppSettings(
        profiles: <ProviderProfile>[
          ProviderProfile(id: 'p1', name: 'A', endpoint: 'https://a/e'),
          ProviderProfile(id: 'p2', name: 'B', endpoint: 'https://b/e'),
        ],
        activeProfileId: 'p2',
        audio: AudioConfig(sampleRate: 22050),
      );

      final AppSettings restored = AppSettings.fromJson(original.toJson());

      expect(restored.profiles, hasLength(2));
      expect(restored.activeProfileId, 'p2');
      expect(restored.audio.sampleRate, 22050);
    });

    test('fromJson defaults every field on legacy/partial JSON', () {
      final AppSettings restored = AppSettings.fromJson(<String, dynamic>{
        'activeProfileId': null,
      });

      expect(restored.profiles, isEmpty);
      expect(restored.activeProfileId, isNull);
      expect(restored.audio, AudioConfig.defaults);
      // A `settings.json` written before the theme existed follows the OS,
      // which is what the app did implicitly anyway.
      expect(restored.themeMode, AppThemeMode.system);
    });

    test('legacy Turso and R2 fields load and are dropped on the next write', () {
      // Written by a build that still synced through Turso and Cloudflare R2.
      // The fields are ignored on load and never written back, so the sealed
      // secrets leave disk with the first save after the upgrade.
      final Map<String, dynamic> legacy = <String, dynamic>{
        'activeProfileId': 'p1',
        'commandBaseUrl': 'https://command.example',
        'tursoDbUrl': 'libsql://db.turso.io',
        'tursoAuthToken': 'enc:v1:sealed-turso-token',
        'tursoSyncEnabled': true,
        'r2Endpoint': 'https://account.r2.cloudflarestorage.com',
        'r2Bucket': 'captures',
        'r2AccessKeyId': 'key-id',
        'r2SecretAccessKey': 'enc:v1:sealed-r2-secret',
        'r2MediaSyncEnabled': true,
      };

      final Map<String, dynamic> written = AppSettings.fromJson(
        legacy,
      ).toJson();

      expect(written['activeProfileId'], 'p1');
      expect(written['commandBaseUrl'], 'https://command.example');
      expect(
        written.keys.where(
          (String key) => key.startsWith('turso') || key.startsWith('r2'),
        ),
        isEmpty,
      );
    });

    test('theme mode survives a round-trip and degrades on a bad value', () {
      const AppSettings original = AppSettings(themeMode: AppThemeMode.light);

      expect(
        AppSettings.fromJson(original.toJson()).themeMode,
        AppThemeMode.light,
      );
      // Unlike `shortcuts`, this key is always written: `system` is a
      // delegation rather than a default a later build could improve on.
      expect(
        const AppSettings().toJson()['themeMode'],
        AppThemeMode.system.name,
      );
      // A newer build's fourth mode, or a hand-edited file, must not take the
      // profiles down with it.
      expect(
        AppSettings.fromJson(<String, dynamic>{'themeMode': 'sepia'}).themeMode,
        AppThemeMode.system,
      );
      expect(
        AppSettings.fromJson(<String, dynamic>{'themeMode': 7}).themeMode,
        AppThemeMode.system,
      );
    });

    test('queue density survives a round-trip and defaults to compact', () {
      const AppSettings original = AppSettings(
        queueDensity: QueueDensity.comfortable,
      );

      expect(
        AppSettings.fromJson(original.toJson()).queueDensity,
        QueueDensity.comfortable,
      );
      // The default is not written, so a file that never touched the toggle
      // serialises exactly as it did before the field existed.
      expect(const AppSettings().toJson().containsKey('queueDensity'), isFalse);
      expect(
        AppSettings.fromJson(<String, dynamic>{}).queueDensity,
        QueueDensity.compact,
      );
      expect(
        AppSettings.fromJson(<String, dynamic>{
          'queueDensity': 'spacious',
        }).queueDensity,
        QueueDensity.compact,
      );
      expect(
        original.copyWith(themeMode: AppThemeMode.dark).queueDensity,
        QueueDensity.comfortable,
      );
    });

    test('queue sort survives a round-trip and defaults to priority', () {
      const AppSettings original = AppSettings(queueSort: QueueSort.newest);

      expect(
        AppSettings.fromJson(original.toJson()).queueSort,
        QueueSort.newest,
      );
      // The default is not written, so an untouched file serialises as before.
      expect(const AppSettings().toJson().containsKey('queueSort'), isFalse);
      expect(const AppSettings().queueSort, QueueSort.priority);
      expect(
        AppSettings.fromJson(<String, dynamic>{}).queueSort,
        QueueSort.priority,
      );
      expect(
        AppSettings.fromJson(<String, dynamic>{'queueSort': 7}).queueSort,
        QueueSort.priority,
      );
      expect(
        AppSettings.fromJson(<String, dynamic>{
          'queueSort': 'sideways',
        }).queueSort,
        QueueSort.priority,
      );
      expect(
        original.copyWith(themeMode: AppThemeMode.dark).queueSort,
        QueueSort.newest,
      );
    });

    test('session host survives a round-trip and defaults to Herdr', () {
      const AppSettings zellij = AppSettings(sessionHost: SessionHost.zellij);
      expect(
        AppSettings.fromJson(zellij.toJson()).sessionHost,
        SessionHost.zellij,
      );
      // The default is not written: a legacy file serialises as before.
      expect(const AppSettings().toJson().containsKey('sessionHost'), isFalse);
      expect(
        AppSettings.fromJson(<String, dynamic>{}).sessionHost,
        SessionHost.herdr,
      );
      expect(
        AppSettings.fromJson(<String, dynamic>{
          'sessionHost': 'tmux',
        }).sessionHost,
        SessionHost.herdr,
      );
      expect(
        AppSettings.fromJson(<String, dynamic>{
          'sessionHost': 7,
        }).sessionHost,
        SessionHost.herdr,
      );
    });

    test('animation speed survives a round-trip and defaults to calm', () {
      const AppSettings original = AppSettings(
        animationSpeed: AnimationSpeed.drift,
      );

      expect(
        AppSettings.fromJson(original.toJson()).animationSpeed,
        AnimationSpeed.drift,
      );
      // The default is not written, so a file that never touched the choice
      // serialises exactly as it did before the field existed.
      expect(
        const AppSettings().toJson().containsKey('animationSpeed'),
        isFalse,
      );
      expect(
        AppSettings.fromJson(<String, dynamic>{}).animationSpeed,
        AnimationSpeed.calm,
      );
      expect(
        AppSettings.fromJson(<String, dynamic>{
          'animationSpeed': 'warp',
        }).animationSpeed,
        AnimationSpeed.calm,
      );
      expect(
        original.copyWith(themeMode: AppThemeMode.dark).animationSpeed,
        AnimationSpeed.drift,
      );
    });

    test('the original speed round-trips and every speed is usable', () {
      const AppSettings original = AppSettings(
        animationSpeed: AnimationSpeed.original,
      );
      expect(
        AppSettings.fromJson(original.toJson()).animationSpeed,
        AnimationSpeed.original,
      );
      expect(AnimationSpeed.original.factor, 1);
      expect(AnimationSpeed.original.label, 'ORIGINAL ×1');
      expect(AnimationSpeed.values.first, AnimationSpeed.original);
      expect(AnimationSpeed.values, hasLength(5));
      for (final AnimationSpeed speed in AnimationSpeed.values) {
        expect(speed.factor, lessThanOrEqualTo(1));
        expect(speed.factor, greaterThan(0));
      }
    });

    test('rail expansion survives a round-trip and defaults to collapsed', () {
      const AppSettings original = AppSettings(navRailExpanded: true);
      expect(AppSettings.fromJson(original.toJson()).navRailExpanded, isTrue);
      expect(
        const AppSettings().toJson().containsKey('navRailExpanded'),
        isFalse,
      );
      expect(AppSettings.fromJson(<String, dynamic>{}).navRailExpanded, isFalse);
      expect(
        AppSettings.fromJson(<String, dynamic>{
          'navRailExpanded': 'yes',
        }).navRailExpanded,
        isFalse,
      );
    });

    test('textScale survives a round-trip and clamps bounds', () {
      const AppSettings original = AppSettings(textScale: 1.25);

      expect(AppSettings.fromJson(original.toJson()).textScale, 1.25);

      // Default (1.0) is omitted from JSON to keep payloads clean
      expect(const AppSettings().toJson().containsKey('textScale'), isFalse);

      // Clamping out-of-range values
      expect(
        AppSettings.fromJson(<String, dynamic>{'textScale': 3.5}).textScale,
        2.0,
      );
      expect(
        AppSettings.fromJson(<String, dynamic>{'textScale': 0.2}).textScale,
        0.75,
      );
      // Non-num defaults to 1.0
      expect(
        AppSettings.fromJson(<String, dynamic>{'textScale': 'big'}).textScale,
        1.0,
      );
    });

    test('layout sizes survive a round-trip, omit defaults, and clamp bounds', () {
      expect(const AppSettings().hasCustomLayoutSizes, isFalse);
      expect(const AppSettings().navRailWidth, AppSettings.defaultNavRailWidth);
      expect(const AppSettings().queueSplitRatio, AppSettings.defaultQueueSplitRatio);
      expect(const AppSettings().detailReadingWidth, AppSettings.defaultDetailReadingWidth);
      expect(const AppSettings().detailMetaWidth, AppSettings.defaultDetailMetaWidth);
      expect(const AppSettings().pageMaxWidth, AppSettings.defaultPageMaxWidth);

      // Defaults omitted from JSON
      final Map<String, dynamic> defaultJson = const AppSettings().toJson();
      expect(defaultJson.containsKey('navRailWidth'), isFalse);
      expect(defaultJson.containsKey('queueSplitRatio'), isFalse);
      expect(defaultJson.containsKey('detailReadingWidth'), isFalse);
      expect(defaultJson.containsKey('detailMetaWidth'), isFalse);
      expect(defaultJson.containsKey('pageMaxWidth'), isFalse);

      // Custom values survive round trip
      const AppSettings custom = AppSettings(
        navRailWidth: 260.0,
        queueSplitRatio: 0.40,
        detailReadingWidth: 820.0,
        detailMetaWidth: 360.0,
        pageMaxWidth: 1280.0,
      );
      expect(custom.hasCustomLayoutSizes, isTrue);

      final AppSettings restored = AppSettings.fromJson(custom.toJson());
      expect(restored.navRailWidth, 260.0);
      expect(restored.queueSplitRatio, 0.40);
      expect(restored.detailReadingWidth, 820.0);
      expect(restored.detailMetaWidth, 360.0);
      expect(restored.pageMaxWidth, 1280.0);
      expect(restored.hasCustomLayoutSizes, isTrue);

      final Map<String, dynamic> customJson = custom.toJson();
      expect(customJson['navRailWidth'], 260.0);
      expect(customJson['queueSplitRatio'], 0.40);
      expect(customJson['detailReadingWidth'], 820.0);
      expect(customJson['detailMetaWidth'], 360.0);
      expect(customJson['pageMaxWidth'], 1280.0);

      // Clamping out-of-range values and non-numeric fallback
      final AppSettings clampedHigh = AppSettings.fromJson(<String, dynamic>{
        'navRailWidth': 999.0,
        'queueSplitRatio': 0.99,
        'detailReadingWidth': 2500.0,
        'detailMetaWidth': 999.0,
        'pageMaxWidth': 3000.0,
      });
      expect(clampedHigh.navRailWidth, AppSettings.maxNavRailWidth);
      expect(clampedHigh.queueSplitRatio, AppSettings.maxQueueSplitRatio);
      expect(clampedHigh.detailReadingWidth, AppSettings.maxDetailReadingWidth);
      expect(clampedHigh.detailMetaWidth, AppSettings.maxDetailMetaWidth);
      expect(clampedHigh.pageMaxWidth, AppSettings.maxPageMaxWidth);

      final AppSettings clampedLow = AppSettings.fromJson(<String, dynamic>{
        'navRailWidth': 10.0,
        'queueSplitRatio': 0.05,
        'detailReadingWidth': 100.0,
        'detailMetaWidth': 10.0,
        'pageMaxWidth': 200.0,
      });
      expect(clampedLow.navRailWidth, AppSettings.minNavRailWidth);
      expect(clampedLow.queueSplitRatio, AppSettings.minQueueSplitRatio);
      expect(clampedLow.detailReadingWidth, AppSettings.minDetailReadingWidth);
      expect(clampedLow.detailMetaWidth, AppSettings.minDetailMetaWidth);
      expect(clampedLow.pageMaxWidth, AppSettings.minPageMaxWidth);

      final AppSettings fallback = AppSettings.fromJson(<String, dynamic>{
        'navRailWidth': 'invalid',
        'queueSplitRatio': null,
        'detailReadingWidth': true,
        'detailMetaWidth': 'bad',
        'pageMaxWidth': <String>[],
      });
      expect(fallback.navRailWidth, AppSettings.defaultNavRailWidth);
      expect(fallback.queueSplitRatio, AppSettings.defaultQueueSplitRatio);
      expect(fallback.detailReadingWidth, AppSettings.defaultDetailReadingWidth);
      expect(fallback.detailMetaWidth, AppSettings.defaultDetailMetaWidth);
      expect(fallback.pageMaxWidth, AppSettings.defaultPageMaxWidth);

      // copyWith modifications and resets
      final AppSettings copied = custom.copyWith(detailMetaWidth: 260.0);
      expect(copied.detailMetaWidth, 260.0);
      final AppSettings resetMeta = custom.copyWith(resetDetailMetaWidth: true);
      expect(resetMeta.detailMetaWidth, AppSettings.defaultDetailMetaWidth);
    });

    test('vault settings survive a round-trip', () {
      const AppSettings original = AppSettings(
        vaultPath: '/Users/me/Vault',
        vaultFolder: 'Inbox/Capture',
        vaultCopySources: false,
      );

      final AppSettings restored = AppSettings.fromJson(original.toJson());

      expect(restored.vaultPath, '/Users/me/Vault');
      expect(restored.vaultFolder, 'Inbox/Capture');
      expect(restored.vaultCopySources, isFalse);
      expect(restored.mirrorsToVault, isTrue);
    });

    test('an install that mirrors nothing writes no vault keys', () {
      const AppSettings fresh = AppSettings();

      expect(fresh.mirrorsToVault, isFalse);
      expect(fresh.toJson().containsKey('vaultPath'), isFalse);
      expect(fresh.toJson().containsKey('vaultFolder'), isFalse);
      // A settings.json written before the vault existed loads with the mirror
      // off and the shipped subfolder, exactly like a fresh install.
      final AppSettings legacy = AppSettings.fromJson(<String, dynamic>{
        'profiles': <dynamic>[],
      });
      expect(legacy.vaultPath, isNull);
      expect(legacy.vaultFolder, VaultDefaults.folder);
      expect(legacy.vaultCopySources, isTrue);
    });

    test('syncDeviceId is absent in legacy JSON and survives a round-trip '
        'once set', () {
      final AppSettings legacy = AppSettings.fromJson(<String, dynamic>{
        'profiles': <dynamic>[],
      });
      expect(legacy.syncDeviceId, isNull);
      expect(legacy.toJson().containsKey('syncDeviceId'), isFalse);

      const AppSettings withDevice = AppSettings(
        syncDeviceId: '3f6a1b2c-0000-4000-8000-000000000000',
      );
      final AppSettings restored = AppSettings.fromJson(withDevice.toJson());
      expect(restored.syncDeviceId, '3f6a1b2c-0000-4000-8000-000000000000');
    });

    test('a hand-edited vault path of the wrong type is ignored', () {
      final AppSettings restored = AppSettings.fromJson(<String, dynamic>{
        'vaultPath': 42,
        'vaultFolder': <String>['nope'],
        'vaultCopySources': 'yes',
      });

      expect(restored.vaultPath, isNull);
      expect(restored.vaultFolder, VaultDefaults.folder);
      expect(restored.vaultCopySources, isTrue);
    });

    test('clipboard retention and sync survive a round-trip', () {
      const AppSettings original = AppSettings(
        clipboardRetentionDays: 7,
        syncClipboard: true,
      );

      final AppSettings restored = AppSettings.fromJson(original.toJson());

      expect(restored.clipboardRetentionDays, 7);
      expect(restored.syncClipboard, isTrue);
    });

    test('legacy JSON keeps 30 days of clipboard and no clipboard sync', () {
      final AppSettings legacy = AppSettings.fromJson(<String, dynamic>{
        'profiles': <dynamic>[],
      });

      expect(legacy.clipboardRetentionDays, 30);
      expect(legacy.syncClipboard, isFalse);
    });

    test('hand-edited clipboard values of the wrong type fall back', () {
      final AppSettings restored = AppSettings.fromJson(<String, dynamic>{
        'clipboardRetentionDays': 'forever',
        'syncClipboard': 'yes',
      });
      expect(restored.clipboardRetentionDays, 30);
      expect(restored.syncClipboard, isFalse);

      expect(
        AppSettings.fromJson(<String, dynamic>{
          'clipboardRetentionDays': -5,
        }).clipboardRetentionDays,
        0,
      );
    });

    test('a retention past a hundred years is capped, not wrapped', () {
      // `Duration(days: 999999999)` is negative once its microseconds wrap;
      // a negative window would put the cutoff in the future and prune the
      // whole history.
      expect(
        AppSettings.fromJson(<String, dynamic>{
          'clipboardRetentionDays': 999999999,
        }).clipboardRetentionDays,
        AppSettings.maxClipboardRetentionDays,
      );
      expect(
        Duration(days: AppSettings.maxClipboardRetentionDays).isNegative,
        isFalse,
      );
    });

    test('clearing the vault path is a decision copyWith preserves', () {
      const AppSettings mirroring = AppSettings(vaultPath: '/Users/me/Vault');

      expect(mirroring.copyWith(clearVaultPath: true).vaultPath, isNull);
      // An unrelated save carries it through, like every other field here.
      expect(
        mirroring
            .copyWith(audio: const AudioConfig(sampleRate: 44100))
            .vaultPath,
        '/Users/me/Vault',
      );
    });

    test('copyWith carries the theme through an unrelated save', () {
      const AppSettings dark = AppSettings(themeMode: AppThemeMode.dark);

      expect(
        dark.copyWith(audio: const AudioConfig(sampleRate: 44100)).themeMode,
        AppThemeMode.dark,
      );
    });

    test('an untouched install resolves to the shipped default', () {
      const AppSettings fresh = AppSettings();

      expect(fresh.hasCustomEnrichmentInstructions, isFalse);
      expect(fresh.enrichmentInstructions, EnrichmentProfileDefaults.text);
      // Absent from JSON too, so a later build shipping a better default still
      // reaches everyone who never wrote their own — the `shortcuts` rule.
      expect(fresh.toJson().containsKey('enrichmentInstructions'), isFalse);
      expect(
        AppSettings.fromJson(<String, dynamic>{}).enrichmentInstructions,
        EnrichmentProfileDefaults.text,
      );
    });

    test('a stored value round-trips and wins over the default', () {
      const AppSettings original = AppSettings(
        enrichmentInstructions: 'I collect specs and meeting notes.',
      );

      expect(original.hasCustomEnrichmentInstructions, isTrue);
      final AppSettings restored = AppSettings.fromJson(original.toJson());
      expect(
        restored.enrichmentInstructions,
        'I collect specs and meeting notes.',
      );
      expect(restored.hasCustomEnrichmentInstructions, isTrue);
    });

    test('a deliberately emptied profile is not the default coming back', () {
      // The distinction the three-state rule exists for: "send no profile" has
      // to survive a restart rather than springing the default back.
      const AppSettings emptied = AppSettings(enrichmentInstructions: '');

      expect(emptied.hasCustomEnrichmentInstructions, isTrue);
      expect(emptied.enrichmentInstructions, isEmpty);
      expect(
        AppSettings.fromJson(emptied.toJson()).enrichmentInstructions,
        isEmpty,
      );
    });

    test('a wrong type in the file degrades to the default, not a throw', () {
      expect(
        AppSettings.fromJson(<String, dynamic>{
          'enrichmentInstructions': 42,
        }).enrichmentInstructions,
        EnrichmentProfileDefaults.text,
      );
    });

    test('reset goes back to the default, and copyWith does not promote', () {
      const AppSettings custom = AppSettings(enrichmentInstructions: 'x');

      expect(
        custom
            .copyWith(resetEnrichmentInstructions: true)
            .hasCustomEnrichmentInstructions,
        isFalse,
      );
      expect(custom.copyWith().enrichmentInstructions, 'x');
      // An unrelated save must not turn an untouched install into a custom one.
      expect(
        const AppSettings()
            .copyWith(audio: const AudioConfig(sampleRate: 22050))
            .hasCustomEnrichmentInstructions,
        isFalse,
      );
    });

    test('activeProfile is null when the active id dangles', () {
      const AppSettings settings = AppSettings(
        profiles: <ProviderProfile>[
          ProviderProfile(id: 'p1', name: 'A', endpoint: 'https://a/e'),
        ],
        activeProfileId: 'gone',
      );
      expect(settings.activeProfile, isNull);
    });

    test('activeProfile resolves the matching profile', () {
      const AppSettings settings = AppSettings(
        profiles: <ProviderProfile>[
          ProviderProfile(id: 'p1', name: 'A', endpoint: 'https://a/e'),
        ],
        activeProfileId: 'p1',
      );
      expect(settings.activeProfile?.name, 'A');
    });
  });

  group('SettingsController', () {
    test('addProfile activates the first profile and persists', () async {
      final _FakeSettingsRepository repo = _FakeSettingsRepository();
      final SettingsController controller = SettingsController(
        repository: repo,
      );
      await controller.initialize();

      final ProviderProfile added = await controller.addProfile(
        name: 'OpenAI',
        endpoint: 'https://api.openai.com/v1/audio/transcriptions',
        bearerToken: 'sk',
      );

      expect(controller.profiles, hasLength(1));
      expect(controller.activeProfile?.id, added.id);
      expect(
        controller.transcriptionService,
        isA<HttpWhisperTranscriptionService>(),
      );
      expect(repo.saveCount, greaterThan(0));
    });

    test('setClipboardRetentionDays caps the window and clamps negatives',
        () async {
      final SettingsController controller = SettingsController(
        repository: _FakeSettingsRepository(),
      );
      await controller.initialize();

      await controller.setClipboardRetentionDays(999999999);
      expect(
        controller.clipboardRetentionDays,
        AppSettings.maxClipboardRetentionDays,
      );
      expect(controller.clipboardRetention!.isNegative, isFalse);

      await controller.setClipboardRetentionDays(-1);
      expect(controller.clipboardRetentionDays, 0);
      expect(controller.clipboardRetention, isNull);
    });

    test('deleting the active profile falls back to a remaining one', () async {
      final SettingsController controller = SettingsController(
        repository: _FakeSettingsRepository(),
      );
      await controller.initialize();

      final ProviderProfile first = await controller.addProfile(
        name: 'A',
        endpoint: 'https://a/e',
      );
      final ProviderProfile second = await controller.addProfile(
        name: 'B',
        endpoint: 'https://b/e',
      );
      expect(controller.activeProfile?.id, second.id);

      await controller.deleteProfile(second.id);

      expect(controller.profiles, hasLength(1));
      expect(controller.activeProfile?.id, first.id);
    });

    test(
      'deleting the only profile clears the active id and disables service',
      () async {
        final SettingsController controller = SettingsController(
          repository: _FakeSettingsRepository(),
        );
        await controller.initialize();

        final ProviderProfile only = await controller.addProfile(
          name: 'A',
          endpoint: 'https://a/e',
        );
        await controller.deleteProfile(only.id);

        expect(controller.profiles, isEmpty);
        expect(controller.activeProfile, isNull);
        expect(
          controller.transcriptionService,
          isA<DisabledTranscriptionService>(),
        );
      },
    );

    test('the profile starts at the default and reset returns to it', () async {
      final SettingsController controller = SettingsController(
        repository: _FakeSettingsRepository(),
      );
      await controller.initialize();

      expect(controller.hasCustomEnrichmentInstructions, isFalse);
      expect(controller.enrichmentInstructions, EnrichmentProfileDefaults.text);

      await controller.setEnrichmentInstructions('  I collect specs.  ');
      expect(controller.enrichmentInstructions, 'I collect specs.');
      expect(controller.hasCustomEnrichmentInstructions, isTrue);

      // Blank is a decision, not a clear: it must not resurrect the default.
      await controller.setEnrichmentInstructions('   ');
      expect(controller.enrichmentInstructions, isEmpty);
      expect(controller.hasCustomEnrichmentInstructions, isTrue);

      await controller.resetEnrichmentInstructions();
      expect(controller.enrichmentInstructions, EnrichmentProfileDefaults.text);
      expect(controller.hasCustomEnrichmentInstructions, isFalse);
    });

    test('updateAudio then resetAudio round-trips back to defaults', () async {
      final SettingsController controller = SettingsController(
        repository: _FakeSettingsRepository(),
      );
      await controller.initialize();

      await controller.updateAudio(
        const AudioConfig(sampleRate: 44100, bitRate: 128000),
      );
      expect(controller.audio.sampleRate, 44100);

      await controller.resetAudio();
      expect(controller.audio, AudioConfig.defaults);
    });

    test('ensureSyncDeviceId mints one id and persists it, then reuses it',
        () async {
      final _FakeSettingsRepository repository = _FakeSettingsRepository();
      final SettingsController controller = SettingsController(
        repository: repository,
      );
      await controller.initialize();

      final String? first = await controller.ensureSyncDeviceId();
      expect(first, isNotNull);
      expect(first, isNotEmpty);
      expect(repository.stored?.syncDeviceId, first);

      final int savesAfterFirst = repository.saveCount;
      final String? second = await controller.ensureSyncDeviceId();
      expect(second, first);
      // Already had one — no second write.
      expect(repository.saveCount, savesAfterFirst);
    });

    test(
      'ensureSyncDeviceId returns null without persisting when the load failed',
      () async {
        final _ThrowingLoadSettingsRepository repository =
            _ThrowingLoadSettingsRepository();
        final SettingsController controller = SettingsController(
          repository: repository,
        );
        await controller.initialize();
        expect(controller.error, isNotNull);

        final String? id = await controller.ensureSyncDeviceId();

        expect(id, isNull);
        expect(repository.saveCount, 0);
      },
    );

    test('reuses the same service until the active profile changes', () async {
      final SettingsController controller = SettingsController(
        repository: _FakeSettingsRepository(),
      );
      await controller.initialize();
      final ProviderProfile profile = await controller.addProfile(
        name: 'A',
        endpoint: 'https://a/e',
      );

      final TranscriptionService first = controller.transcriptionService;
      // Unrelated change: must not spawn a new service (and a new http.Client).
      await controller.updateAudio(const AudioConfig(sampleRate: 44100));
      expect(identical(controller.transcriptionService, first), isTrue);

      await controller.updateProfile(profile.copyWith(endpoint: 'https://b/e'));
      expect(identical(controller.transcriptionService, first), isFalse);
    });

    test('setActiveProfile(null) disables transcription', () async {
      final SettingsController controller = SettingsController(
        repository: _FakeSettingsRepository(),
      );
      await controller.initialize();
      await controller.addProfile(name: 'A', endpoint: 'https://a/e');

      await controller.setActiveProfile(null);

      expect(controller.activeProfile, isNull);
      expect(
        controller.transcriptionService,
        isA<DisabledTranscriptionService>(),
      );
    });
  });

  group('enrichment profiles', () {
    test('a legacy profile row defaults to the transcription kind', () {
      final ProviderProfile restored =
          ProviderProfile.fromJson(<String, dynamic>{
            'id': 'p1',
            'name': 'Whisper',
            'endpoint': 'https://api.openai.com/v1/audio/transcriptions',
          });

      expect(restored.kind, ProfileKind.transcription);
    });

    test('kind round-trips, and an unknown kind degrades to transcription', () {
      const ProviderProfile profile = ProviderProfile(
        id: 'p2',
        name: 'GPT',
        endpoint: 'https://api.openai.com/v1/chat/completions',
        kind: ProfileKind.enrichment,
      );

      expect(
        ProviderProfile.fromJson(profile.toJson()).kind,
        ProfileKind.enrichment,
      );
      expect(ProfileKind.fromName('embedding'), ProfileKind.transcription);
      expect(ProfileKind.fromName(null), ProfileKind.transcription);
    });

    test('toEnrichmentService degrades on a blank or schemeless endpoint', () {
      const ProviderProfile blank = ProviderProfile(
        id: 'x',
        name: 'x',
        endpoint: '  ',
      );
      const ProviderProfile schemeless = ProviderProfile(
        id: 'y',
        name: 'y',
        endpoint: 'api.example.com/v1',
      );
      const ProviderProfile usable = ProviderProfile(
        id: 'z',
        name: 'z',
        endpoint: 'https://api.example.com/v1/chat/completions',
      );

      expect(blank.toEnrichmentService(), isA<DisabledEnrichmentService>());
      expect(
        schemeless.toEnrichmentService(),
        isA<DisabledEnrichmentService>(),
      );
      expect(usable.toEnrichmentService(), isA<HttpChatEnrichmentService>());
    });

    test('activeEnrichmentProfile is null for a dangling id', () {
      const AppSettings settings = AppSettings(
        profiles: <ProviderProfile>[],
        activeEnrichmentProfileId: 'gone',
      );

      expect(settings.activeEnrichmentProfile, isNull);
    });

    test('activeEnrichmentProfileId survives a JSON round-trip and is absent '
        'from legacy files', () {
      const AppSettings settings = AppSettings(
        profiles: <ProviderProfile>[
          ProviderProfile(
            id: 'e1',
            name: 'GPT',
            endpoint: 'https://api.openai.com/v1/chat/completions',
            kind: ProfileKind.enrichment,
          ),
        ],
        activeEnrichmentProfileId: 'e1',
      );

      expect(
        AppSettings.fromJson(settings.toJson()).activeEnrichmentProfile?.id,
        'e1',
      );
      expect(
        AppSettings.fromJson(<String, dynamic>{}).activeEnrichmentProfileId,
        isNull,
      );
    });

    test('the two active ids are independent', () async {
      final SettingsController controller = SettingsController(
        repository: _FakeSettingsRepository(),
      );

      final ProviderProfile whisper = await controller.addProfile(
        name: 'Whisper',
        endpoint: 'https://api.openai.com/v1/audio/transcriptions',
      );
      final ProviderProfile gpt = await controller.addProfile(
        name: 'GPT',
        endpoint: 'https://api.openai.com/v1/chat/completions',
        kind: ProfileKind.enrichment,
        model: 'gpt-4o-mini',
      );

      // Adding the enrichment profile must not repoint transcription.
      expect(controller.settings.activeProfileId, whisper.id);
      expect(controller.settings.activeEnrichmentProfileId, gpt.id);
      expect(
        controller.transcriptionService,
        isA<HttpWhisperTranscriptionService>(),
      );
      expect(controller.enrichmentService, isA<HttpChatEnrichmentService>());
      expect(
        controller.profilesOfKind(ProfileKind.enrichment).single.id,
        gpt.id,
      );
    });

    test(
      'deleting the active enrichment profile falls back, never dangles',
      () async {
        final SettingsController controller = SettingsController(
          repository: _FakeSettingsRepository(),
        );

        final ProviderProfile first = await controller.addProfile(
          name: 'GPT',
          endpoint: 'https://api.openai.com/v1/chat/completions',
          kind: ProfileKind.enrichment,
        );
        final ProviderProfile second = await controller.addProfile(
          name: 'Groq',
          endpoint: 'https://api.groq.com/openai/v1/chat/completions',
          kind: ProfileKind.enrichment,
        );

        await controller.deleteProfile(second.id);
        expect(controller.settings.activeEnrichmentProfileId, first.id);

        await controller.deleteProfile(first.id);
        expect(controller.settings.activeEnrichmentProfileId, isNull);
        expect(controller.enrichmentService, isA<DisabledEnrichmentService>());
      },
    );

    test('deleting a transcription profile never falls back to an enrichment '
        'one', () async {
      final SettingsController controller = SettingsController(
        repository: _FakeSettingsRepository(),
      );

      final ProviderProfile whisper = await controller.addProfile(
        name: 'Whisper',
        endpoint: 'https://api.openai.com/v1/audio/transcriptions',
      );
      final ProviderProfile gpt = await controller.addProfile(
        name: 'GPT',
        endpoint: 'https://api.openai.com/v1/chat/completions',
        kind: ProfileKind.enrichment,
      );

      await controller.deleteProfile(whisper.id);

      // The chat endpoint cannot transcribe; no active profile beats a wrong one.
      expect(controller.settings.activeProfileId, isNull);
      expect(controller.settings.activeEnrichmentProfileId, gpt.id);
      expect(
        controller.transcriptionService,
        isA<DisabledTranscriptionService>(),
      );
    });

    test(
      'enrichmentService is cached until the connection details change',
      () async {
        final SettingsController controller = SettingsController(
          repository: _FakeSettingsRepository(),
        );

        final ProviderProfile gpt = await controller.addProfile(
          name: 'GPT',
          endpoint: 'https://api.openai.com/v1/chat/completions',
          kind: ProfileKind.enrichment,
          model: 'gpt-4o-mini',
        );

        final EnrichmentService first = controller.enrichmentService;
        expect(identical(controller.enrichmentService, first), isTrue);

        await controller.updateProfile(gpt.copyWith(model: 'gpt-4.1-mini'));
        expect(identical(controller.enrichmentService, first), isFalse);
      },
    );

    test('setActiveEnrichmentProfile(null) disables enrichment', () async {
      final SettingsController controller = SettingsController(
        repository: _FakeSettingsRepository(),
      );

      await controller.addProfile(
        name: 'GPT',
        endpoint: 'https://api.openai.com/v1/chat/completions',
        kind: ProfileKind.enrichment,
      );
      await controller.setActiveEnrichmentProfile(null);

      expect(controller.settings.activeEnrichmentProfileId, isNull);
      expect(controller.enrichmentService, isA<DisabledEnrichmentService>());
    });
  });

  group('OCR service off the enrichment profile', () {
    test('active enrichment profile powers OCR; none means disabled', () async {
      final SettingsController controller = SettingsController(
        repository: _FakeSettingsRepository(),
      );

      expect(controller.ocrService, isA<DisabledOcrService>());

      await controller.addProfile(
        name: 'GPT',
        endpoint: 'https://api.openai.com/v1/chat/completions',
        kind: ProfileKind.enrichment,
        model: 'gpt-4o-mini',
      );

      expect(controller.ocrService, isA<HttpVisionOcrService>());
    });

    test('cached until the shared connection details change', () async {
      final SettingsController controller = SettingsController(
        repository: _FakeSettingsRepository(),
      );

      final ProviderProfile gpt = await controller.addProfile(
        name: 'GPT',
        endpoint: 'https://api.openai.com/v1/chat/completions',
        kind: ProfileKind.enrichment,
        model: 'gpt-4o-mini',
      );

      final OcrService first = controller.ocrService;
      expect(identical(controller.ocrService, first), isTrue);

      await controller.updateProfile(gpt.copyWith(model: 'gpt-4.1-mini'));
      expect(identical(controller.ocrService, first), isFalse);
    });

    test('a transcription profile never powers OCR', () async {
      final SettingsController controller = SettingsController(
        repository: _FakeSettingsRepository(),
      );

      await controller.addProfile(
        name: 'Whisper',
        endpoint: 'https://api.openai.com/v1/audio/transcriptions',
        kind: ProfileKind.transcription,
      );

      expect(controller.ocrService, isA<DisabledOcrService>());
    });
  });

  group('ProviderPreset', () {
    test('the enrichment section has presets with model suggestions', () {
      final List<ProviderPreset> enrichment = ProviderPreset.all
          .where((ProviderPreset p) => p.kind == ProfileKind.enrichment)
          .toList();
      expect(enrichment, isNotEmpty);
      expect(
        enrichment.where((ProviderPreset p) => p.models.isNotEmpty),
        isNotEmpty,
      );
    });

    // OCR has no local engine behind it on any platform: an image capture works
    // only through a hosted vision endpoint.
    // These three are what the README offers as the ready-made way to get one,
    // so a preset that quietly stopped building a real service — a typo in the
    // endpoint is enough, since `toOcrService` degrades rather than throwing —
    // would turn every image capture into a `failed` row with nothing on screen
    // pointing at the cause.
    test(
      'the vision-capable defaults build real enrichment and OCR services',
      () {
        for (final String name in <String>[
          'OpenAI',
          'Anthropic',
          'Google Gemini',
        ]) {
          final ProviderPreset preset = ProviderPreset.all.singleWhere(
            (ProviderPreset p) =>
                p.name == name && p.kind == ProfileKind.enrichment,
            orElse: () => throw StateError('missing enrichment preset: $name'),
          );
          final ProviderProfile profile = ProviderProfile(
            id: 'p',
            name: preset.name,
            endpoint: preset.endpoint,
            kind: preset.kind,
            model: preset.model,
          );

          expect(
            profile.toEnrichmentService(),
            isA<HttpChatEnrichmentService>(),
            reason: name,
          );
          expect(
            profile.toOcrService(),
            isA<HttpVisionOcrService>(),
            reason: name,
          );
          expect(preset.model, isNotNull, reason: name);
          expect(preset.models, contains(preset.model), reason: name);
        }
      },
    );

    test('every non-custom preset endpoint parses with a scheme and host', () {
      for (final ProviderPreset preset in ProviderPreset.all) {
        if (preset.endpoint.isEmpty) continue;
        final Uri? uri = Uri.tryParse(preset.endpoint);
        expect(uri, isNotNull, reason: preset.name);
        expect(
          uri!.hasScheme && uri.host.isNotEmpty,
          isTrue,
          reason: preset.name,
        );
      }
    });
  });

  group('SettingsController.sealedTokensUnreadable', () {
    Future<SettingsController> controllerWith(AppSettings settings) async {
      final _FakeSettingsRepository repo = _FakeSettingsRepository()
        ..stored = settings;
      final SettingsController controller = SettingsController(
        repository: repo,
      );
      await controller.initialize();
      return controller;
    }

    AppSettings withProfileToken(String? token) => AppSettings(
      profiles: <ProviderProfile>[
        ProviderProfile(
          id: 'p1',
          name: 'OpenAI',
          endpoint: 'https://api.openai.com/v1/audio/transcriptions',
          bearerToken: token,
        ),
      ],
      activeProfileId: 'p1',
    );

    test(
      'is true when encryption is off and a stored token stayed sealed',
      () async {
        // The state that cost a day: requests go out with no Authorization
        // header at all, and the provider answers 401 "you didn't provide an API
        // key". Nothing on screen connected that to the key store.
        final SettingsController controller = await controllerWith(
          withProfileToken('enc:v1:unreadable-blob'),
        );

        expect(controller.sealedTokensUnreadable, isTrue);
      },
    );

    test('is false for the ordinary plaintext fallback', () async {
      // No keyring, but nothing was ever encrypted either — tokens work, and
      // the existing amber "stored as plaintext" note is the right message.
      final SettingsController controller = await controllerWith(
        withProfileToken('sk-secret'),
      );

      expect(controller.sealedTokensUnreadable, isFalse);
    });

    test('is false when there are no tokens at all', () async {
      final SettingsController controller = await controllerWith(
        withProfileToken(null),
      );

      expect(controller.sealedTokensUnreadable, isFalse);
    });

    test('a sealed Command token counts too', () async {
      // The queue's 401 is the loud symptom, but an unopenable Command token
      // fails just as silently and from the same cause.
      final SettingsController controller = await controllerWith(
        const AppSettings(commandToken: 'enc:v1:unreadable-blob'),
      );

      expect(controller.sealedTokensUnreadable, isTrue);
    });
  });

  group('SettingsController textScale', () {
    test('setTextScale, zoomIn, zoomOut and resetZoom persist and notify', () async {
      final _FakeSettingsRepository repo = _FakeSettingsRepository();
      final SettingsController controller = SettingsController(repository: repo);
      await controller.initialize();

      expect(controller.textScale, 1.0);

      await controller.setTextScale(1.25);
      expect(controller.textScale, 1.25);
      expect(repo.stored?.textScale, 1.25);

      await controller.zoomIn();
      expect(controller.textScale, 1.35);

      await controller.zoomOut();
      expect(controller.textScale, 1.25);

      await controller.resetZoom();
      expect(controller.textScale, 1.0);
    });

    test('SettingsController layout sizes getters, setters, and reset', () async {
      final _FakeSettingsRepository repository = _FakeSettingsRepository();
      final SettingsController controller = SettingsController(repository: repository);
      await controller.initialize();

      expect(controller.navRailWidth, AppSettings.defaultNavRailWidth);
      expect(controller.queueSplitRatio, AppSettings.defaultQueueSplitRatio);
      expect(controller.detailReadingWidth, AppSettings.defaultDetailReadingWidth);
      expect(controller.detailMetaWidth, AppSettings.defaultDetailMetaWidth);
      expect(controller.pageMaxWidth, AppSettings.defaultPageMaxWidth);
      expect(controller.hasCustomLayoutSizes, isFalse);

      final int savesBefore = repository.saveCount;

      // Update navRailWidth
      await controller.setNavRailWidth(250.0);
      expect(controller.navRailWidth, 250.0);
      expect(controller.hasCustomLayoutSizes, isTrue);
      expect(repository.saveCount, savesBefore + 1);

      // Dead-zone check: no-op does not persist
      await controller.setNavRailWidth(250.2);
      expect(repository.saveCount, savesBefore + 1);

      // Update queueSplitRatio
      await controller.setQueueSplitRatio(0.45);
      expect(controller.queueSplitRatio, 0.45);
      expect(repository.saveCount, savesBefore + 2);

      // Dead-zone check for queueSplitRatio
      await controller.setQueueSplitRatio(0.452);
      expect(repository.saveCount, savesBefore + 2);

      // Update detailReadingWidth
      await controller.setDetailReadingWidth(800.0);
      expect(controller.detailReadingWidth, 800.0);
      expect(repository.saveCount, savesBefore + 3);

      // Dead-zone check for detailReadingWidth
      await controller.setDetailReadingWidth(800.1);
      expect(repository.saveCount, savesBefore + 3);

      // Update detailMetaWidth
      await controller.setDetailMetaWidth(360.0);
      expect(controller.detailMetaWidth, 360.0);
      expect(repository.saveCount, savesBefore + 4);

      // Dead-zone check for detailMetaWidth
      await controller.setDetailMetaWidth(360.2);
      expect(repository.saveCount, savesBefore + 4);

      // Update pageMaxWidth
      await controller.setPageMaxWidth(1200.0);
      expect(controller.pageMaxWidth, 1200.0);
      expect(repository.saveCount, savesBefore + 5);

      // Dead-zone check for pageMaxWidth
      await controller.setPageMaxWidth(1200.4);
      expect(repository.saveCount, savesBefore + 5);

      // resetLayoutSizes resets all 5 in a single persist
      await controller.resetLayoutSizes();
      expect(controller.navRailWidth, AppSettings.defaultNavRailWidth);
      expect(controller.queueSplitRatio, AppSettings.defaultQueueSplitRatio);
      expect(controller.detailReadingWidth, AppSettings.defaultDetailReadingWidth);
      expect(controller.detailMetaWidth, AppSettings.defaultDetailMetaWidth);
      expect(controller.pageMaxWidth, AppSettings.defaultPageMaxWidth);
      expect(controller.hasCustomLayoutSizes, isFalse);
      expect(repository.saveCount, savesBefore + 6);

      // Calling reset again when already default does not persist
      await controller.resetLayoutSizes();
      expect(repository.saveCount, savesBefore + 6);
    });

    group('ByocS3Storage Settings', () {
      test('SettingsController can update and clear S3 config', () async {
        final repository = _FakeSettingsRepository();
        final controller = SettingsController(repository: repository);
        await controller.initialize();

        await controller.updateS3Storage(
          endpoint: 'https://test-endpoint.com',
          bucket: 'my-test-bucket',
          region: 'us-east-1',
          accessKeyId: 'test-key',
          secretAccessKey: 'test-secret',
          prefix: 'data/',
        );

        expect(controller.settings.s3Endpoint, 'https://test-endpoint.com');
        expect(controller.settings.s3Bucket, 'my-test-bucket');
        expect(controller.settings.s3Region, 'us-east-1');
        expect(controller.settings.s3AccessKeyId, 'test-key');
        expect(controller.settings.s3SecretAccessKey, 'test-secret');
        expect(controller.settings.s3Prefix, 'data/');
        expect(controller.settings.hasCustomS3Storage, isTrue);

        await controller.clearS3Storage();

        expect(controller.settings.s3Endpoint, isNull);
        expect(controller.settings.s3Bucket, isNull);
        expect(controller.settings.s3Region, isNull);
        expect(controller.settings.s3AccessKeyId, isNull);
        expect(controller.settings.s3SecretAccessKey, isNull);
        expect(controller.settings.s3Prefix, isNull);
        expect(controller.settings.hasCustomS3Storage, isFalse);
      });
    });

    group('Calls library settings', () {
      test('omits unset calls keys and round-trips custom values', () {
        const AppSettings defaults = AppSettings();
        final Map<String, dynamic> defaultJson = defaults.toJson();
        expect(defaultJson.containsKey('callsIndexPath'), isFalse);
        expect(defaultJson.containsKey('callsDir'), isFalse);
        expect(defaultJson.containsKey('callsLiveDir'), isFalse);
        expect(defaultJson.containsKey('callsArchiveDir'), isFalse);
        expect(defaultJson.containsKey('callsWebSearchUrl'), isFalse);

        const AppSettings custom = AppSettings(
          callsIndexPath: '/tmp/calls.sqlite',
          callsDir: '/tmp/calls',
          callsLiveDir: '/tmp/live',
          callsArchiveDir: '/tmp/archive',
          callsWebSearchUrl: 'http://localhost:8888/search',
        );
        final AppSettings restored = AppSettings.fromJson(custom.toJson());
        expect(restored.callsIndexPath, '/tmp/calls.sqlite');
        expect(restored.callsDir, '/tmp/calls');
        expect(restored.callsLiveDir, '/tmp/live');
        expect(restored.callsArchiveDir, '/tmp/archive');
        expect(restored.callsWebSearchUrl, 'http://localhost:8888/search');
      });

      test('SettingsController updates paths and guards callsWebSearchUrl transport', () async {
        final _FakeSettingsRepository repo = _FakeSettingsRepository();
        final SettingsController controller = SettingsController(repository: repo);
        await controller.initialize();

        await controller.setCallsDir('/data/calls');
        await controller.setCallsIndexPath('/data/index.sqlite');
        await controller.setCallsLiveDir('/data/live');
        await controller.setCallsArchiveDir('/data/archive');
        await controller.setCallsWebSearchUrl('http://127.0.0.1:8888/search');

        expect(controller.callsConfig.callsDir, '/data/calls');
        expect(controller.callsConfig.indexDbPath, '/data/index.sqlite');
        expect(controller.callsConfig.liveDir, '/data/live');
        expect(controller.callsConfig.archiveDir, '/data/archive');
        expect(controller.callsConfig.webSearchUrl, 'http://127.0.0.1:8888/search');

        await expectLater(
          controller.setCallsWebSearchUrl('http://example.com/search'),
          throwsArgumentError,
        );
        await controller.setCallsWebSearchUrl('');
        expect(controller.callsWebSearchUrl, isNull);
      });
    });
  });
}
