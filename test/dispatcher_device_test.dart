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

/// #553 AC4: whether this device is the dispatcher. Device-local, off by
/// default, and out of the JSON until it is on.
void main() {
  group('AppSettings.dispatcherDevice', () {
    test('AC4: off by default and out of the JSON while false', () {
      expect(AppSettings.empty.dispatcherDevice, isFalse);
      expect(
        AppSettings.empty.toJson().containsKey('dispatcherDevice'),
        isFalse,
      );
    });

    test('AC4: true round-trips', () {
      const AppSettings set = AppSettings(dispatcherDevice: true);
      expect(set.toJson()['dispatcherDevice'], isTrue);
      expect(AppSettings.fromJson(set.toJson()).dispatcherDevice, isTrue);
    });

    test('AC4: a non-bool value degrades to false', () {
      for (final Object? bad in <Object?>['true', 1, 'yes', <bool>[], null]) {
        expect(
          AppSettings.fromJson(<String, dynamic>{
            'dispatcherDevice': bad,
          }).dispatcherDevice,
          isFalse,
          reason: '$bad',
        );
      }
    });

    test('AC4: copyWith keeps it and replaces it', () {
      const AppSettings set = AppSettings(dispatcherDevice: true);
      expect(set.copyWith(timerMinutes: 5).dispatcherDevice, isTrue);
      expect(set.copyWith(dispatcherDevice: false).dispatcherDevice, isFalse);
      expect(
        AppSettings.empty.copyWith(dispatcherDevice: true).dispatcherDevice,
        isTrue,
      );
    });
  });

  group('SettingsController.setDispatcherDevice', () {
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

    test('AC4: persists and notifies', () async {
      final (SettingsController c, _CountingRepository repo) = await build();
      expect(c.dispatcherDevice, isFalse);
      int notified = 0;
      c.addListener(() => notified++);

      await c.setDispatcherDevice(true);

      expect(c.dispatcherDevice, isTrue);
      expect(c.settings.dispatcherDevice, isTrue);
      expect(repo.stored!.dispatcherDevice, isTrue);
      expect(repo.saves, 1);
      expect(notified, greaterThan(0));
    });

    test('AC4: turning it off persists too', () async {
      final (SettingsController c, _CountingRepository repo) = await build(
        stored: const AppSettings(dispatcherDevice: true),
      );

      await c.setDispatcherDevice(false);

      expect(c.dispatcherDevice, isFalse);
      expect(repo.stored!.dispatcherDevice, isFalse);
      expect(repo.saves, 1);
    });

    test('AC4: an unchanged value is not written', () async {
      final (SettingsController c, _CountingRepository repo) = await build();
      await c.setDispatcherDevice(false);
      expect(repo.saves, 0);
    });
  });
}
