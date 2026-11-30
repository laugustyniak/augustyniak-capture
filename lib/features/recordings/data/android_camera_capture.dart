import 'dart:io';

import 'package:flutter/material.dart';

import '../domain/camera_capture.dart';
import '../presentation/camera_capture_page.dart';

/// [CameraCapture] over the official `camera` plugin (CameraX on Android).
///
/// Opens a full-screen [CameraCapturePage] on the app's navigator and waits for
/// it to close. The page writes [File] destinations itself; what comes back is
/// the path, null for a back-out, or the exception the page could not recover
/// from (permission refused, no camera), which is rethrown here so the
/// controller reports it like any other capture failure.
class AndroidCameraCapture implements CameraCapture {
  AndroidCameraCapture({required NavigatorState Function() navigator})
    : _navigator = navigator;

  final NavigatorState Function() _navigator;
  final ValueNotifier<int> _stopRequests = ValueNotifier<int>(0);

  @override
  bool get isAvailable => true;

  @override
  Future<String?> takePhoto(File destination) =>
      _open(destination, video: false);

  @override
  Future<String?> startVideo(File destination) =>
      _open(destination, video: true);

  @override
  Future<void> stopVideo() async => _stopRequests.value++;

  Future<String?> _open(File destination, {required bool video}) async {
    final Object? result = await _navigator().push<Object?>(
      MaterialPageRoute<Object?>(
        fullscreenDialog: true,
        builder: (BuildContext context) => CameraCapturePage(
          destination: destination,
          video: video,
          stopRequests: _stopRequests,
        ),
      ),
    );
    if (result is Exception) throw result;
    return result as String?;
  }
}
