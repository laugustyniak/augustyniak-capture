import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/camera_capture.dart';

/// Full-screen camera: a preview and one button.
///
/// Photo mode shows a shutter. Video mode starts recording with sound as soon
/// as the camera is ready — the user already chose video — and the button
/// stops it. The page pops with the destination path once the file is written,
/// with null when the user backed out, or with the exception it could not
/// recover from (see `AndroidCameraCapture`).
class CameraCapturePage extends StatefulWidget {
  const CameraCapturePage({
    super.key,
    required this.destination,
    required this.video,
    required this.stopRequests,
  });

  final File destination;
  final bool video;

  /// Bumped by `CameraCapture.stopVideo` to end the recording from outside.
  final ValueListenable<int> stopRequests;

  @override
  State<CameraCapturePage> createState() => _CameraCapturePageState();
}

class _CameraCapturePageState extends State<CameraCapturePage> {
  CameraController? _camera;
  bool _recording = false;
  bool _finishing = false;

  @override
  void initState() {
    super.initState();
    widget.stopRequests.addListener(_onStopRequested);
    _open();
  }

  @override
  void dispose() {
    widget.stopRequests.removeListener(_onStopRequested);
    // Disposing mid-recording discards the take: a back-out is a cancel.
    _camera?.dispose();
    super.dispose();
  }

  /// The plugin's permission failures, for the camera and for the microphone.
  static bool _isDenied(String code) =>
      code.startsWith('CameraAccess') || code.startsWith('AudioAccess');

  Future<void> _open() async {
    try {
      final List<CameraDescription> cameras = await availableCameras();
      if (cameras.isEmpty) {
        throw const CameraUnavailableException('No camera found.');
      }
      final CameraDescription chosen = cameras.firstWhere(
        (CameraDescription c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      final CameraController camera = CameraController(
        chosen,
        ResolutionPreset.high,
        enableAudio: widget.video,
      );
      _camera = camera;
      await camera.initialize();
      if (!mounted) return;
      setState(() {});
      if (widget.video) {
        await camera.startVideoRecording();
        if (mounted) setState(() => _recording = true);
      }
    } on CameraException catch (exception) {
      _close(
        _isDenied(exception.code)
            ? const CameraPermissionDeniedException()
            : CameraUnavailableException(
                exception.description ?? exception.code,
              ),
      );
    } on CameraUnavailableException catch (exception) {
      _close(exception);
    }
  }

  void _close(Object? result) {
    if (!mounted) return;
    Navigator.of(context).pop(result);
  }

  void _onStopRequested() {
    if (_recording) _finish();
  }

  Future<void> _finish() async {
    final CameraController? camera = _camera;
    if (camera == null || _finishing) return;
    _finishing = true;
    try {
      final XFile taken = widget.video
          ? await camera.stopVideoRecording()
          : await camera.takePicture();
      await taken.saveTo(widget.destination.path);
      try {
        await File(taken.path).delete();
      } catch (_) {
        // The plugin's cache copy; the app's own file is already written.
      }
      _close(widget.destination.path);
    } on CameraException catch (exception) {
      _finishing = false;
      _close(
        CameraUnavailableException(exception.description ?? exception.code),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final CameraController? camera = _camera;
    final bool ready = camera != null && camera.value.isInitialized;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: ready
                  ? Center(child: CameraPreview(camera))
                  : const Center(child: CircularProgressIndicator()),
            ),
            Positioned(
              top: 8,
              left: 8,
              child: IconButton(
                tooltip: 'Close camera',
                icon: const Icon(Icons.close_rounded, color: Colors.white),
                onPressed: () => _close(null),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 24,
              child: Center(
                child: Semantics(
                  button: true,
                  label: widget.video ? 'Stop recording' : 'Take photo',
                  child: InkResponse(
                    onTap: ready && (!widget.video || _recording)
                        ? _finish
                        : null,
                    radius: 44,
                    child: Container(
                      width: 72,
                      height: 72,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 4),
                      ),
                      child: Container(
                        width: widget.video ? 28 : 56,
                        height: widget.video ? 28 : 56,
                        decoration: BoxDecoration(
                          color: widget.video ? Colors.red : Colors.white,
                          shape: widget.video
                              ? BoxShape.rectangle
                              : BoxShape.circle,
                          borderRadius: widget.video
                              ? BorderRadius.circular(6)
                              : null,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
