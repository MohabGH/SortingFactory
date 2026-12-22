import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../encoding/frame_jpeg_encoder.dart';

/// Callback receiving raw frames captured from the device camera.
typedef RawFrameCallback = void Function(RawCameraFrame frame);

/// Abstraction over the device camera so Automatic Mode can be tested without
/// physical camera hardware while supporting live preview, lens switching,
/// torch lighting and frame streaming on phones.
abstract class CameraFeedSource extends ChangeNotifier {
  bool get isInitializing;
  bool get isInitialized;
  bool get isStreamingFrames;
  bool get canSwitchCamera;
  bool get isTorchOn;
  String? get errorMessage;
  String? get activeCameraLabel;
  double get aspectRatio;

  Future<void> initialize({
    ResolutionPreset resolution = ResolutionPreset.medium,
  });

  Future<void> setResolution(ResolutionPreset resolution);

  Future<void> switchCamera();

  Future<void> toggleTorch();

  Future<void> startFrameStream(
    RawFrameCallback onFrame, {
    bool Function()? shouldCaptureFrame,
  });

  Future<void> stopFrameStream();

  Future<void> pauseCamera();

  Widget buildPreview(BuildContext context);
}

/// Real device implementation backed by Flutter's `camera` plugin.
class DeviceCameraFeedSource extends CameraFeedSource {
  List<CameraDescription> _cameras = const [];
  int _selectedIndex = 0;
  ResolutionPreset _resolution = ResolutionPreset.medium;
  CameraController? _controller;
  RawFrameCallback? _activeCallback;
  bool Function()? _shouldCaptureFrame;

  bool _initializing = false;
  bool _torchOn = false;
  bool _disposed = false;
  String? _errorMessage;

  @override
  bool get isInitializing => _initializing;

  @override
  bool get isInitialized => _controller?.value.isInitialized ?? false;

  @override
  bool get isStreamingFrames => _controller?.value.isStreamingImages ?? false;

  @override
  bool get canSwitchCamera => _cameras.length > 1 && !_initializing;

  @override
  bool get isTorchOn => _torchOn;

  @override
  String? get errorMessage => _errorMessage;

  @override
  String? get activeCameraLabel {
    if (_cameras.isEmpty || _selectedIndex >= _cameras.length) return null;
    final lens = _cameras[_selectedIndex].lensDirection;
    return switch (lens) {
      CameraLensDirection.back => 'Rear camera',
      CameraLensDirection.front => 'Front camera',
      CameraLensDirection.external => 'External camera',
    };
  }

  @override
  double get aspectRatio {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return 4 / 3;
    final previewSize = controller.value.previewSize;
    if (previewSize == null || previewSize.height == 0) return 4 / 3;
    // CameraController reports landscape sensor dimensions; invert in portrait.
    return previewSize.height / previewSize.width;
  }

  @override
  Future<void> initialize({
    ResolutionPreset resolution = ResolutionPreset.medium,
  }) async {
    if (_initializing || _disposed) return;
    _resolution = resolution;

    if (!kIsWeb && !(Platform.isAndroid || Platform.isIOS)) {
      _errorMessage = 'Live camera capture requires an Android or iOS device.';
      _notifySafely();
      return;
    }

    _initializing = true;
    _errorMessage = null;
    _notifySafely();

    try {
      if (_cameras.isEmpty) {
        _cameras = await availableCameras();
        _selectedIndex = _pickPreferredCameraIndex(_cameras);
      }
      if (_cameras.isEmpty) {
        _errorMessage = 'No camera detected on this device.';
        return;
      }
      await _openSelectedCamera();
    } on CameraException catch (e) {
      _errorMessage = _describeCameraException(e);
    } on MissingPluginException {
      _errorMessage = 'Camera plugin is not available on this platform.';
    } on UnimplementedError {
      _errorMessage = 'Camera is not supported on this platform.';
    } on PlatformException catch (e) {
      _errorMessage = e.message ?? 'Could not access the device camera.';
    } catch (e) {
      _errorMessage = 'Could not initialize camera: $e';
    } finally {
      _initializing = false;
      _notifySafely();
    }
  }

  int _pickPreferredCameraIndex(List<CameraDescription> cameras) {
    final backIndex = cameras.indexWhere(
      (c) => c.lensDirection == CameraLensDirection.back,
    );
    return backIndex >= 0 ? backIndex : 0;
  }

  Future<void> _openSelectedCamera() async {
    final savedCallback = _activeCallback;
    await _disposeController();

    final description = _cameras[_selectedIndex];
    final formatGroup = Platform.isIOS
        ? ImageFormatGroup.bgra8888
        : ImageFormatGroup.yuv420;

    final controller = CameraController(
      description,
      _resolution,
      enableAudio: false,
      imageFormatGroup: formatGroup,
    );

    await controller.initialize();
    if (_disposed) {
      await controller.dispose();
      return;
    }

    _controller = controller;
    _torchOn = false;
    await _trySetFlashMode(controller, FlashMode.off);

    if (savedCallback != null) {
      await _startStreamOnController(controller);
    }
  }

  Future<void> _trySetFlashMode(
    CameraController controller,
    FlashMode mode,
  ) async {
    try {
      await controller.setFlashMode(mode);
    } on CameraException {
      // Front or external cameras often have no flash unit; ignore safely.
    }
  }

  @override
  Future<void> setResolution(ResolutionPreset resolution) async {
    if (_resolution == resolution && isInitialized) return;
    await initialize(resolution: resolution);
  }

  @override
  Future<void> switchCamera() async {
    if (!canSwitchCamera) return;
    _selectedIndex = (_selectedIndex + 1) % _cameras.length;
    await initialize(resolution: _resolution);
  }

  @override
  Future<void> toggleTorch() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final next = !_torchOn;
    try {
      await controller.setFlashMode(next ? FlashMode.torch : FlashMode.off);
      _torchOn = next;
      _notifySafely();
    } on CameraException {
      _torchOn = false;
      _notifySafely();
    }
  }

  @override
  Future<void> startFrameStream(
    RawFrameCallback onFrame, {
    bool Function()? shouldCaptureFrame,
  }) async {
    _activeCallback = onFrame;
    _shouldCaptureFrame = shouldCaptureFrame;
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (controller.value.isStreamingImages) return;
    await _startStreamOnController(controller);
    _notifySafely();
  }

  Future<void> _startStreamOnController(CameraController controller) async {
    await controller.startImageStream((CameraImage image) {
      final callback = _activeCallback;
      if (callback == null || _disposed) return;
      // Gate BEFORE copying multi-megabyte plane buffers on the UI thread!
      final gate = _shouldCaptureFrame;
      if (gate != null && !gate()) return;
      final rotation = _computeRotationDegrees(controller);
      callback(
        RawCameraFrame.fromCameraImage(image, rotationDegrees: rotation),
      );
    });
  }

  int _computeRotationDegrees(CameraController controller) {
    if (Platform.isIOS) return 0;
    final description = controller.description;
    final sensor = description.sensorOrientation;
    final deviceDegrees = switch (controller.value.deviceOrientation) {
      DeviceOrientation.portraitUp => 0,
      DeviceOrientation.landscapeLeft => 90,
      DeviceOrientation.portraitDown => 180,
      DeviceOrientation.landscapeRight => 270,
    };
    if (description.lensDirection == CameraLensDirection.front) {
      return (sensor + deviceDegrees) % 360;
    }
    return (sensor - deviceDegrees + 360) % 360;
  }

  @override
  Future<void> stopFrameStream() async {
    _activeCallback = null;
    _shouldCaptureFrame = null;
    final controller = _controller;
    if (controller != null &&
        controller.value.isInitialized &&
        controller.value.isStreamingImages) {
      try {
        await controller.stopImageStream();
      } on CameraException {
        // Ignore when stream already stopped during lifecycle transition.
      }
    }
    _notifySafely();
  }

  @override
  Future<void> pauseCamera() async {
    await _disposeController();
    _notifySafely();
  }

  Future<void> _disposeController() async {
    final controller = _controller;
    _controller = null;
    _torchOn = false;
    if (controller == null) return;
    try {
      if (controller.value.isInitialized &&
          controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (_) {}
    try {
      await controller.dispose();
    } catch (_) {}
  }

  String _describeCameraException(CameraException e) {
    final code = e.code.toLowerCase();
    if (code.contains('accessdenied') || code.contains('permission')) {
      return 'Camera permission was denied. Allow camera access in system '
          'settings and tap Retry.';
    }
    return e.description ?? 'Camera error (${e.code}).';
  }

  @override
  Widget buildPreview(BuildContext context) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const SizedBox.shrink();
    }
    return CameraPreview(controller);
  }

  void _notifySafely() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _activeCallback = null;
    _shouldCaptureFrame = null;
    final controller = _controller;
    _controller = null;
    controller?.dispose();
    super.dispose();
  }
}
