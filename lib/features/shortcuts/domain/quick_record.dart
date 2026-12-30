/// What an Android quick-record trigger asks for.
///
/// Three commands rather than one toggle, because the triggers do not mean the
/// same thing: the "Record" launcher entry and app shortcut only ever start, the
/// Quick Settings tile toggles, and the notification action only ever stops — a
/// stale notification tap must never open the microphone.
enum QuickRecordCommand {
  record,
  toggle,
  stop;

  /// Null for anything unknown: there is no safe command to default to.
  static QuickRecordCommand? fromName(String? name) {
    for (final QuickRecordCommand command in values) {
      if (command.name == name) return command;
    }
    return null;
  }
}

/// The native side of the triggers. It holds at most one command until [take]
/// collects it, so nothing is lost while the app is still loading and nothing
/// runs twice.
abstract interface class QuickRecordSource {
  /// Returns the held command and forgets it.
  Future<QuickRecordCommand?> take();

  /// [onAvailable] is called when a command arrives at a running app.
  void listen(void Function() onAvailable);
}

/// Every platform without the triggers, and every test.
class NoopQuickRecordSource implements QuickRecordSource {
  const NoopQuickRecordSource();

  @override
  Future<QuickRecordCommand?> take() async => null;

  @override
  void listen(void Function() onAvailable) {}
}
