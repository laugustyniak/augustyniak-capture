import 'dart:convert';

import 'package:augustyniak_capture/features/projects/data/executable_resolver.dart';
import 'package:augustyniak_capture/features/projects/data/process_runner.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/data/hermes_router.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_router.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/route_record.dart';
import 'package:flutter_test/flutter_test.dart';

class _Resolver implements ExecutableResolver {
  const _Resolver();

  @override
  Future<String?> resolve(String name) async => '/opt/fake/bin/$name';
}

/// Answers `kanban create` like the live CLI: one task per idempotency key.
class _Hermes implements ProcessRunner {
  final Map<String, String> idsByKey = <String, String>{};
  final List<String> keys = <String>[];

  @override
  Future<CommandResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) async {
    const String prefix = '--idempotency-key=';
    final String key = arguments
        .firstWhere((String a) => a.startsWith(prefix))
        .substring(prefix.length);
    keys.add(key);
    final String id = idsByKey.putIfAbsent(
      key,
      () => 't_${(idsByKey.length + 1).toString().padLeft(8, '0')}',
    );
    return CommandResult(
      exitCode: 0,
      stdout: jsonEncode(<String, Object?>{'id': id}),
      stderr: '',
    );
  }
}

RoutedCapture _capture({required int deliveries}) => RoutedCapture(
  id: 'cap-1',
  projectId: 'p1',
  title: 'Split the router',
  rawTitle: 'Split the router',
  body: 'Split the router, then add the follow-up.',
  type: CaptureType.audioRecording,
  capturedAt: DateTime.utc(2026, 1, 1),
  deliveries: deliveries,
);

void main() {
  late _Hermes hermes;
  late HermesRouter router;

  setUp(() {
    hermes = _Hermes();
    router = HermesRouter(
      projectById: (String id) => const Project(
        id: 'p1',
        name: 'Acme',
        repoPath: '/work/acme',
        hermesProfile: 'default',
      ),
      runner: hermes,
      executables: const _Resolver(),
      available: () => true,
    );
  });

  test(
    'a retry of the first delivery keeps the capture id as its key',
    () async {
      final RouteRecord first = await router.route(_capture(deliveries: 0));
      final RouteRecord retry = await router.route(_capture(deliveries: 0));

      expect(hermes.keys, <String>['cap-1', 'cap-1']);
      expect(retry.outcome!.briefId, first.outcome!.briefId);
    },
  );

  test('a follow-up after a delivered route files a new task', () async {
    // REPLY reopens the capture for a dictated follow-up; routing it again
    // must not be swallowed by the first task's idempotency key.
    final RouteRecord first = await router.route(_capture(deliveries: 0));
    final RouteRecord followUp = await router.route(_capture(deliveries: 1));
    final RouteRecord followUpRetry = await router.route(
      _capture(deliveries: 1),
    );

    expect(hermes.keys, <String>['cap-1', 'cap-1-1', 'cap-1-1']);
    expect(followUp.outcome!.briefId, isNot(first.outcome!.briefId));
    expect(followUpRetry.outcome!.briefId, followUp.outcome!.briefId);
  });
}
