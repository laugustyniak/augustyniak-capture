import 'dart:io';

/// Takes a photo or records a video with the device camera and writes it where
/// it is told.
///
/// The same seam shape as `ScreenshotTaker`: an interface here, a default that
/// degrades at use ([UnavailableCameraCapture]), and the plugin-backed
/// implementation in `data/`. The camera only ever *writes* [destination] — it
/// never indexes, never deletes and never decides whether a capture happened.
/// That decision belongs to `RecordingsController.capturePhoto` and
/// `captureVideo`, which judge the file the way every other capture path does:
/// present and non-empty, or nothing was captured.
abstract interface class CameraCapture {
  /// Whether this platform has a camera the app can drive.
  bool get isAvailable;

  /// Shows the camera and writes one JPEG to [destination].
  ///
  /// Returns [destination]'s path, or null when the user backed out. Throws
  /// [CameraPermissionDeniedException] when camera access was refused and
  /// [CameraUnavailableException] when there is no camera to use.
  Future<String?> takePhoto(File destination);

  /// Shows the camera, records video with sound into [destination] and
  /// completes once the recording has ended — the user pressed stop, or
  /// [stopVideo] was called. Returns the path, or null when the user backed out
  /// without a take. Throws like [takePhoto].
  Future<String?> startVideo(File destination);

  /// Ends the recording that [startVideo] is waiting on. A no-op when none is
  /// running.
  Future<void> stopVideo();
}

/// Camera (or microphone, for video) access was refused by the user or policy.
class CameraPermissionDeniedException implements Exception {
  const CameraPermissionDeniedException([
    this.message = 'Camera permission denied.',
  ]);

  final String message;

  @override
  String toString() => message;
}

/// No camera on this platform, or none the app could open.
class CameraUnavailableException implements Exception {
  const CameraUnavailableException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The default: wiring never throws, use does.
class UnavailableCameraCapture implements CameraCapture {
  const UnavailableCameraCapture();

  static const String _message =
      'Camera capture is not available on this platform.';

  @override
  bool get isAvailable => false;

  @override
  Future<String?> takePhoto(File destination) async =>
      throw const CameraUnavailableException(_message);

  @override
  Future<String?> startVideo(File destination) async =>
      throw const CameraUnavailableException(_message);

  @override
  Future<void> stopVideo() async {}
}
