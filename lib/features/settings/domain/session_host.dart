/// Where a windowed agent handoff opens its session.
///
/// Pure Dart for the reason [AnimationSpeed] is: the settings round-trip tests
/// need no binding. Detached launches ignore this and stay on native jobs.
enum SessionHost {
  /// The default: a tab in the project's Herdr space.
  herdr('Herdr'),
  zellij('Zellij');

  const SessionHost(this.label);

  final String label;

  /// Unknown and absent both answer [herdr], so a `settings.json` written by a
  /// newer build that grew a third host still opens.
  static SessionHost fromName(String? name) => SessionHost.values.firstWhere(
    (SessionHost host) => host.name == name,
    orElse: () => herdr,
  );
}
