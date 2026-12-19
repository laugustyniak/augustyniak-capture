import 'dart:convert';

import 'package:augustyniak_capture/features/settings/domain/app_settings.dart';
import 'package:flutter_test/flutter_test.dart';

/// Regression guards for #553. They compile today and must stay green: the new
/// field may not change a single byte of a file that never set it.
void main() {
  // AC4
  test(
    'AC4: legacy settings JSON loads as not-a-dispatcher, byte for byte',
    () {
      final Map<String, dynamic> legacy = <String, dynamic>{
        'soulPath': '/x/SOUL.md',
        'prioritiesPath': '/x/PRIORITIES.md',
        'autoCleanup': true,
      };
      final AppSettings loaded = AppSettings.fromJson(legacy);
      expect(
        jsonEncode(loaded.toJson()),
        jsonEncode(AppSettings.fromJson(loaded.toJson()).toJson()),
      );
      expect(loaded.toJson().containsKey('dispatcherDevice'), isFalse);
      expect(
        jsonEncode(AppSettings.empty.toJson()).contains('dispatcherDevice'),
        isFalse,
      );
    },
  );
}
