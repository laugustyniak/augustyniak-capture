import 'dart:io';

/// Where the bundle puts a shim from `native/` on each platform that ships one.
///
/// Resolved relative to the running executable rather than by bare name: a bare
/// `dlopen` searches the system loader path, and a stray library of the same
/// name found there is a worse outcome than not finding one at all.
String bundledLibraryPath(String name) {
  final String executable = File(Platform.resolvedExecutable).parent.path;
  if (Platform.isLinux) return '$executable/lib/lib$name.so';
  if (Platform.isMacOS) return '$executable/../Frameworks/lib$name.dylib';
  if (Platform.isWindows) return '$executable\\$name.dll';
  // Android packages it under `lib/<abi>/` in the APK, where the loader finds
  // it by bare name — the one platform where a bare name is right, because the
  // APK's library path is the app's own and not a shared system one. iOS links
  // it into the application binary instead and will need
  // `DynamicLibrary.process()` rather than a path at all.
  return 'lib$name.so';
}

/// Leaves the machine usable while a capture transcribes. All of them would be
/// faster and would also stall the desktop it is running on.
int inferenceThreadCount() {
  final int cores = Platform.numberOfProcessors;
  if (cores <= 2) return 1;
  return (cores ~/ 2).clamp(2, 8);
}
