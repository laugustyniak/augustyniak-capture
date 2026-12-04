import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/settings/domain/app_settings.dart';
import 'package:augustyniak_capture/features/settings/presentation/settings_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

class _CountingRepository extends FakeSettingsRepository {
  int saves = 0;

  @override
  Future<void> save(AppSettings settings) async {
    saves++;
    await super.save(settings);
  }
}

void main() {
  group('AppSettings.primaryAgent', () {
    // AC-1
    test('AC-1: absent by default and out of the JSON while null', () {
      expect(AppSettings.empty.primaryAgent, isNull);
      expect(AppSettings.empty.toJson().containsKey('primaryAgent'), isFalse);
    });

    // AC-1
    test('AC-1: round-trips every AgentKind', () {
      for (final AgentKind kind in AgentKind.values) {
        final AppSettings set = AppSettings(primaryAgent: kind);
        expect(set.toJson()['primaryAgent'], kind.name);
        expect(AppSettings.fromJson(set.toJson()).primaryAgent, kind);
      }
    });

    // AC-1
    test('AC-1: an unknown or non-string value degrades to null', () {
      for (final Object? bad in <Object?>['hal9000', 7, true, <String>[]]) {
        expect(
          AppSettings.fromJson(<String, dynamic>{
            'primaryAgent': bad,
          }).primaryAgent,
          isNull,
          reason: '$bad',
        );
      }
    });

    // AC-1
    test('AC-1: copyWith keeps it, replaces it and clears it', () {
      const AppSettings set = AppSettings(primaryAgent: AgentKind.codex);
      expect(set.copyWith(timerMinutes: 5).primaryAgent, AgentKind.codex);
      expect(
        set.copyWith(primaryAgent: AgentKind.opencode).primaryAgent,
        AgentKind.opencode,
      );
      expect(set.copyWith(clearPrimaryAgent: true).primaryAgent, isNull);
    });
  });

  group('SettingsController.setPrimaryAgent', () {
    Future<(SettingsController, _CountingRepository)> build({
      AppSettings? stored,
    }) async {
      final _CountingRepository repository = _CountingRepository()
        ..stored = stored;
      final SettingsController controller = SettingsController(
        repository: repository,
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      repository.saves = 0;
      return (controller, repository);
    }

    // AC-1
    test('AC-1: persists the agent', () async {
      final (SettingsController c, _CountingRepository repo) = await build();
      await c.setPrimaryAgent(AgentKind.claudeCode);
      expect(c.settings.primaryAgent, AgentKind.claudeCode);
      expect(repo.stored!.primaryAgent, AgentKind.claudeCode);
      expect(repo.saves, 1);
    });

    // AC-1
    test('AC-1: null clears it', () async {
      final (SettingsController c, _CountingRepository repo) = await build(
        stored: const AppSettings(primaryAgent: AgentKind.codex),
      );
      await c.setPrimaryAgent(null);
      expect(c.settings.primaryAgent, isNull);
      expect(repo.stored!.primaryAgent, isNull);
      expect(repo.saves, 1);
    });

    // AC-1
    test('AC-1: an unchanged value is not written', () async {
      final (SettingsController c, _CountingRepository repo) = await build(
        stored: const AppSettings(primaryAgent: AgentKind.codex),
      );
      await c.setPrimaryAgent(AgentKind.codex);
      expect(repo.saves, 0);

      final (SettingsController c2, _CountingRepository repo2) = await build();
      await c2.setPrimaryAgent(null);
      expect(repo2.saves, 0);
    });
  });
}
