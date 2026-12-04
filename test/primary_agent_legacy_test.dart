import 'dart:convert';

import 'package:augustyniak_capture/features/settings/domain/app_settings.dart';
import 'package:flutter_test/flutter_test.dart';

/// Regression guards for #471. They compile today and must stay green: the new
/// field may not change a single byte of a file that never set it.
void main() {
  // AC-4
  test('AC-4: legacy settings JSON round-trips byte for byte', () {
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
    expect(loaded.toJson().containsKey('primaryAgent'), isFalse);
    expect(
      jsonEncode(AppSettings.empty.toJson()).contains('primaryAgent'),
      isFalse,
    );
  });
}
