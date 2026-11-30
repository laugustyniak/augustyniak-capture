import 'dart:io';

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/camera_capture.dart';

/// Whether leaving the page keeps the take. Only a video that is recording has
/// one worth keeping — the user asked for it and has been speaking into it — so
/// Back, Close and the app leaving the screen all save it rather than discard
/// it. Everything else is a cancel.
bool savesTakeOnExit({required bool video, required bool recording}) =>
    video && recording;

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
  });

  final File destination;
  final bool video;

  @override
  State<CameraCapturePage> createState() => _CameraCapturePageState();
}

class _CameraCapturePageState extends State<CameraCapturePage>
    with WidgetsBindingObserver {
  CameraController? _camera;
  bool _recording = false;
  bool _finishing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _open();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Only reached mid-recording when the route was removed from outside; the
    // normal exits finish the take first.
    _camera?.dispose();
    super.dispose();
  }

  /// Android takes the camera and microphone away from an app that leaves the
  /// screen, so a recording running underneath would end with nothing saved.
  /// Finish it while the camera is still ours.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Not `inactive`: the notification shade and split-screen fire it while
    // the camera is still ours, and must not end a take.
    if (state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden) {
      return;
    }
    if (savesTakeOnExit(video: widget.video, recording: _recording)) {
      _finish();
    }
  }

  Future<void> _open() async {
    CameraController? camera;
    try {
      final List<CameraDescription> cameras = await availableCameras();
      if (!mounted) return;
      if (cameras.isEmpty) {
        throw const CameraUnavailableException('No camera found.');
      }
      final CameraDescription chosen = cameras.firstWhere(
        (CameraDescription c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      camera = CameraController(
        chosen,
        ResolutionPreset.high,
        enableAudio: widget.video,
      );
      await camera.initialize();
      // Popped while the camera was opening: nothing else holds it, and an
      // undisposed controller keeps the camera and microphone for the process.
      if (!mounted) {
        await camera.dispose();
        return;
      }
      _camera = camera;
      setState(() {});
      if (widget.video) {
        await camera.startVideoRecording();
        if (mounted) setState(() => _recording = true);
      }
    } on CameraException catch (exception) {
      if (_camera == null) await camera?.dispose();
      _close(
        isCameraPermissionDenied(exception.code)
            ? const CameraPermissionDeniedException()
            : CameraUnavailableException(
                exception.description ?? exception.code,
              ),
      );
    } on CameraUnavailableException catch (exception) {
      if (_camera == null) await camera?.dispose();
      _close(exception);
    } catch (exception) {
      // Anything else (a platform error, a failed start): the page must still
      // pop, or `startVideo` never completes and the controller stays busy.
      if (_camera == null) await camera?.dispose();
      _close(
        CameraUnavailableException('Could not open the camera: $exception'),
      );
    }
  }

  void _close(Object? result) {
    if (!mounted) return;
    Navigator.of(context).pop(result);
  }

  /// The Close button and Back: keep a recording, otherwise cancel.
  void _exit() {
    // A photo is mid-write: popping now would race the copy.
    if (_finishing) return;
    if (savesTakeOnExit(video: widget.video, recording: _recording)) {
      _finish();
    } else {
      _close(null);
    }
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
      // A short or empty copy after a take is a failure, not a cancel. The
      // plugin's cache file is left in place, but nothing in the app finds it
      // again, so this reports the failure rather than promising recovery.
      final int sourceLength = await taken.length();
      if (!widget.destination.existsSync() ||
          widget.destination.lengthSync() == 0 ||
          widget.destination.lengthSync() != sourceLength) {
        throw const FileSystemException('The take was not copied completely');
      }
      try {
        await File(taken.path).delete();
      } catch (_) {
        // The plugin's cache copy; the app's own file is already written.
      }
      _close(widget.destination.path);
    } catch (exception) {
      _finishing = false;
      _recording = false;
      try {
        if (widget.destination.existsSync()) widget.destination.deleteSync();
      } catch (_) {
        // Best-effort: the controller deletes a failed take as well.
      }
      _close(
        CameraUnavailableException(
          exception is CameraException
              ? (exception.description ?? exception.code)
              : 'Could not save the take: $exception',
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final CameraController? camera = _camera;
    final bool ready = camera != null && camera.value.isInitialized;
    return PopScope<Object?>(
      // A recording is saved, not discarded, on Back: the page pops itself
      // once the file is written.
      canPop: !savesTakeOnExit(video: widget.video, recording: _recording),
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (!didPop) _exit();
      },
      child: Scaffold(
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
                  onPressed: _exit,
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
      ),
    );
  }
}
