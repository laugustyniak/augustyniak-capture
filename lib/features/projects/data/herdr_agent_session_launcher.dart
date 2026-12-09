import 'dart:convert';
import 'dart:io';

import '../domain/agent_session_launcher.dart';
import 'executable_resolver.dart';
import 'process_runner.dart';

/// Windowed launcher that opens each handoff as a new tab in the project's
/// Herdr space.
///
/// **Every handoff is its own tab with its own prompt.** Unlike Zellij, where
/// one session per project and agent is reused and a running agent never sees
/// the new prompt, nothing here is "already running": the result always says
/// `attachedToExistingSession: false`.
///
/// **The agent argv is built here, never through `task`.** `herdr-app` appends
/// a task as a bare positional, which bypasses [ProjectAgent.promptArguments]
/// (Antigravity needs `--prompt-interactive`) and the option-lookalike guard.
/// Every `herdr-app do` call carries one JSON object as a single argument, and
/// no shell is involved anywhere.
///
/// A returned `{terminal}` is not proof (#291): the terminal is confirmed
/// through `herdr-core get`, and a terminal that exited is reported with the
/// tail of its screen.
class HerdrAgentSessionLauncher implements AgentSessionLauncher {
  HerdrAgentSessionLauncher({
    ProcessRunner processRunner = const SystemProcessRunner(),
    ExecutableResolver? executables,
    Future<void> Function(String executable)? startApp,
    Future<void> Function(Duration delay)? pollDelay,
  }) : _processRunner = processRunner,
       _executables =
           executables ?? PathExecutableResolver(processRunner: processRunner),
       _startApp = startApp ?? _startDetached,
       _pollDelay = pollDelay ?? Future<void>.delayed;

  /// Polls are bounded by a count, not a clock: how slow the machine is to run
  /// each poll must not decide the answer.
  static const int windowPolls = 20;
  static const int terminalPolls = 10;
  static const Duration pollInterval = Duration(milliseconds: 500);

  final ProcessRunner _processRunner;
  final ExecutableResolver _executables;

  /// Starts `herdr-app` without waiting for it: the window lives until the
  /// user closes it, so `run` would never return.
  final Future<void> Function(String executable) _startApp;
  final Future<void> Function(Duration delay) _pollDelay;

  static Future<void> _startDetached(String executable) async {
    await Process.start(
      executable,
      const <String>[],
      mode: ProcessStartMode.detached,
    );
  }

  @override
  Future<AgentSessionLaunchResult> launch(
    AgentSessionLaunchRequest request,
  ) async {
    request.validate();
    final Directory repo = Directory(request.repoPath);
    if (!repo.existsSync()) {
      throw AgentSessionLaunchException(
        'Repository directory does not exist: ${request.repoPath}',
      );
    }
    final String app = await requireExecutable(_executables, 'herdr-app');
    final String core = await requireExecutable(_executables, 'herdr-core');
    final String agent = await requireExecutable(
      _executables,
      request.agent.executable,
    );
    // Resolved, so a symlinked or trailing-slash path still matches the folder
    // Herdr reports and the same checkout never gets a second space.
    final String repoPath = _canonical(repo);

    await _ensureWindow(app);

    final List<String> argv = <String>[agent, ...request.agentArguments];
    final String tabName =
        '${request.agent.executable} · ${request.projectName}';
    final String? spaceId = await _findSpace(app, repoPath);
    final Map<String, dynamic> created = spaceId == null
        ? await _do(app, 'space.new', <String, dynamic>{
            'name': request.projectName,
            'folder': repoPath,
            'tab': tabName,
            'argv': argv,
          })
        : await _do(app, 'tab.new', <String, dynamic>{
            'name': tabName,
            'space': spaceId,
            'folder': repoPath,
            'argv': argv,
          });
    final Object? terminal = created['terminal'];
    if (terminal is! String || terminal.isEmpty) {
      throw const AgentSessionLaunchException(
        'Herdr did not return a terminal for the new session.',
      );
    }
    await _awaitLive(core, terminal);

    return AgentSessionLaunchResult(
      sessionName: terminal,
      attachedToExistingSession: false,
      attachCommand: attachCommandForTerminal(terminal),
    );
  }

  static final RegExp _terminalAddress = RegExp(r'^t[0-9a-z]+$');

  static String _canonical(Directory repo) {
    try {
      return repo.resolveSymbolicLinksSync();
    } on FileSystemException {
      return repo.absolute.path;
    }
  }

  @override
  Future<void> attach(String sessionName) async {
    if (!_terminalAddress.hasMatch(sessionName)) {
      throw AgentSessionLaunchException(
        '`$sessionName` is not a Herdr terminal: it was started under another '
        'session host (Zellij). Switch SESSION HOST back to Zellij in Config '
        'to attach it.',
      );
    }
    final String app = await requireExecutable(_executables, 'herdr-app');
    final String core = await requireExecutable(_executables, 'herdr-core');
    if (await _terminalState(core, sessionName) != 'live') {
      throw AgentSessionLaunchException(
        'Terminal `$sessionName` is not running. Hand the capture off again '
        'to start a new one.',
      );
    }
    await _ensureWindow(app);
    await _do(app, 'agent.focus', <String, dynamic>{'terminal': sessionName});
  }

  /// What to type in a terminal to join [terminal].
  static String attachCommandForTerminal(String terminal) =>
      'herdr-core attach $terminal';

  Future<void> _ensureWindow(String app) async {
    if (await _windowRunning(app)) return;
    try {
      await _startApp(app);
    } on ProcessException catch (error) {
      throw AgentSessionLaunchException(
        'Could not start herdr-app: ${error.message}',
      );
    }
    for (int poll = 0; poll < windowPolls; poll++) {
      await _pollDelay(pollInterval);
      if (await _windowRunning(app)) return;
    }
    throw const AgentSessionLaunchException(
      'herdr-app did not open a window. Start herdr-app yourself, then hand '
      'the capture off again.',
    );
  }

  Future<bool> _windowRunning(String app) async =>
      (await _run(app, const <String>['status'])).exitCode == 0;

  /// The id of the space whose folder is [repoPath] and that lives on this
  /// machine. By folder, never by name: two projects can share a name.
  Future<String?> _findSpace(String app, String repoPath) async {
    final CommandResult result = await _run(app, const <String>['ls']);
    if (result.exitCode != 0) {
      throw AgentSessionLaunchException(
        'Could not list Herdr spaces: ${_errorText(result)}',
      );
    }
    final Object? decoded = _decode(result.stdout);
    final Object? spaces = decoded is Map ? decoded['spaces'] : null;
    if (spaces is! List) return null;
    for (final Object? space in spaces) {
      if (space is Map &&
          space['folder'] == repoPath &&
          space['machine'] == null &&
          space['id'] is String) {
        return space['id'] as String;
      }
    }
    return null;
  }

  Future<Map<String, dynamic>> _do(
    String app,
    String command,
    Map<String, dynamic> arguments,
  ) async {
    final CommandResult result = await _run(app, <String>[
      'do',
      command,
      jsonEncode(arguments),
    ]);
    if (result.exitCode != 0) {
      throw AgentSessionLaunchException(
        'Herdr `$command` failed: ${_errorText(result)}',
      );
    }
    final Object? decoded = _decode(result.stdout);
    return decoded is Map ? Map<String, dynamic>.from(decoded) : const {};
  }

  /// Two live readings in a row, so an agent that dies on its first breath
  /// (a flag it rejects) is not reported as started.
  Future<void> _awaitLive(String core, String terminal) async {
    int live = 0;
    for (int poll = 0; poll < terminalPolls; poll++) {
      if (poll > 0) await _pollDelay(pollInterval);
      final String? state = await _terminalState(core, terminal);
      if (state == null) {
        live = 0;
        continue;
      }
      if (state != 'live') {
        throw AgentSessionLaunchException(
          'The agent exited right after starting in Herdr terminal '
          '`$terminal`:\n${await _screenTail(core, terminal)}',
        );
      }
      if (++live >= 2) return;
    }
    throw AgentSessionLaunchException(
      'Herdr terminal `$terminal` did not come up. Check the Herdr window.',
    );
  }

  /// `state` from `herdr-core get`, or null when the terminal is unknown.
  Future<String?> _terminalState(String core, String terminal) async {
    final CommandResult result = await _run(core, <String>[
      'get',
      terminal,
      '--json',
    ]);
    if (result.exitCode != 0) return null;
    final Object? decoded = _decode(result.stdout);
    final Object? state = decoded is Map ? decoded['state'] : null;
    return state is String ? state : null;
  }

  Future<String> _screenTail(String core, String terminal) async {
    final CommandResult result = await _run(core, <String>[
      'read',
      '--lines',
      '0',
      terminal,
    ]);
    final List<String> lines = result.stdout
        .split('\n')
        .where((String line) => line.trim().isNotEmpty)
        .toList();
    return lines.skip(lines.length > 10 ? lines.length - 10 : 0).join('\n');
  }

  static Object? _decode(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  Future<CommandResult> _run(String executable, List<String> arguments) async {
    try {
      return await _processRunner.run(executable, arguments);
    } on ProcessException catch (error) {
      throw AgentSessionLaunchException(
        'Could not run $executable: ${error.message}',
      );
    } on FileSystemException catch (error) {
      throw AgentSessionLaunchException(
        'Could not run $executable: ${error.message}',
      );
    }
  }

  static String _errorText(CommandResult result) {
    final String stderr = result.stderr.trim();
    return stderr.isEmpty ? 'exit code ${result.exitCode}' : stderr;
  }
}
