import 'dart:async';

import 'package:flutter/foundation.dart';

import 'encoding/frame_encoder_pool.dart';
import 'encoding/frame_jpeg_encoder.dart';
import 'models/stream_config.dart';
import 'services/camera_feed_source.dart';
import 'services/camera_http_stream_server.dart';
import 'services/tilt_sensor_service.dart';

/// Function signature used to encode a raw camera frame into JPEG bytes.
typedef FrameEncoderCallback =
    Future<EncodedJpegFrame> Function(
      RawCameraFrame frame, {
      int quality,
      int gridDivisions,
    });

/// Coordinates camera preview, pipelined multi-isolate JPEG encoding and the
/// phone-hosted HTTP browser / MJPEG stream server in Automatic Mode.
///
/// Intentionally sends **no** commands to the ESP32 firmware.
class AutomaticModeController extends ChangeNotifier {
  AutomaticModeController({
    CameraFeedSource? cameraSource,
    TiltSensorService? tiltSensor,
    CameraHttpStreamServerFactory? serverFactory,
    FrameEncoderCallback? frameEncoder,
    int encoderWorkers = 2,
  }) : camera = cameraSource ?? DeviceCameraFeedSource(),
       _ownsCamera = cameraSource == null,
       tilt = tiltSensor ?? PlatformTiltSensorService(),
       _ownsTilt = tiltSensor == null,
       _serverFactory = serverFactory ?? IoCameraHttpStreamServer.new,
       _customEncoder = frameEncoder,
       _maxConcurrentEncodes = frameEncoder != null ? 1 : encoderWorkers,
       _encoderPool = frameEncoder == null
           ? FrameEncoderPool(workerCount: encoderWorkers)
           : null {
    camera.addListener(_onCameraChanged);
  }

  static const Duration _idleSnapshotInterval = Duration(milliseconds: 1500);

  final CameraFeedSource camera;
  final bool _ownsCamera;
  final TiltSensorService tilt;
  final bool _ownsTilt;
  final CameraHttpStreamServerFactory _serverFactory;
  final FrameEncoderCallback? _customEncoder;
  final FrameEncoderPool? _encoderPool;
  final int _maxConcurrentEncodes;

  StreamServerConfig _config = const StreamServerConfig();
  int _lastEnabledGridDivisions = StreamServerConfig.defaultGridDivisions;
  StreamServerState _serverState = StreamServerState.stopped;
  String? _statusMessage;
  StreamStats _stats = const StreamStats();
  int _extraRotationDegrees = 0;

  CameraHttpStreamServer? _server;
  Timer? _telemetryTimer;
  DateTime? _lastFrameStartedAt;
  DateTime? _windowStartedAt;
  int _windowFrames = 0;
  int _windowBytes = 0;

  int _activeEncodes = 0;
  int _nextFrameSeq = 0;
  int _newestBroadcastSeq = 0;
  bool _hasInitialSnapshot = false;
  bool _disposed = false;

  StreamServerConfig get config => _config;
  StreamServerState get serverState => _serverState;
  String? get statusMessage => _statusMessage;
  StreamStats get stats => _stats;
  int get extraRotationDegrees => _extraRotationDegrees;

  bool get isRunning => _serverState == StreamServerState.running;
  bool get isStarting => _serverState == StreamServerState.starting;

  String? get browserUrl => _server?.browserUrl;
  String? get mjpegStreamUrl => _server?.mjpegStreamUrl;

  void _onCameraChanged() => _notifySafely();

  /// Initializes the camera preview and starts listening for phone tilt angles.
  Future<void> initializeCamera() async {
    tilt.start();
    await camera.initialize(resolution: _config.quality.resolution);
  }

  /// Updates the quality preset and reconfigures camera resolution if needed.
  Future<void> updateQuality(StreamQualityPreset quality) async {
    if (_config.quality == quality) return;
    _config = StreamServerConfig(
      port: _config.port,
      quality: quality,
      maxFps: _config.maxFps,
      gridDivisions: _config.gridDivisions,
      sendGridToLaptop: _config.sendGridToLaptop,
    );
    _notifySafely();
    await camera.setResolution(quality.resolution);
  }

  /// Updates the target frame-rate cap immediately (even while running).
  void updateMaxFps(int maxFps) {
    if (_config.maxFps == maxFps) return;
    _config = StreamServerConfig(
      port: _config.port,
      quality: _config.quality,
      maxFps: maxFps,
      gridDivisions: _config.gridDivisions,
      sendGridToLaptop: _config.sendGridToLaptop,
    );
    _notifySafely();
  }

  /// Updates the square coordinate grid density immediately (or `0` to disable
  /// the grid overlay, even while live).
  void updateGridDivisions(int divisions) {
    final normalized = divisions <= 0
        ? StreamServerConfig.disabledGridDivisions
        : divisions;
    if (normalized > 0) {
      _lastEnabledGridDivisions = normalized;
    }
    if (_config.gridDivisions == normalized) return;
    _config = StreamServerConfig(
      port: _config.port,
      quality: _config.quality,
      maxFps: _config.maxFps,
      gridDivisions: normalized,
      sendGridToLaptop: _config.sendGridToLaptop,
    );
    _notifySafely();
  }

  /// Controls whether the coordinate grid is burned into the JPEG frames sent
  /// to the laptop (`true`) or shown only on the phone's local preview (`false`).
  void updateSendGridToLaptop(bool sendToLaptop) {
    if (_config.sendGridToLaptop == sendToLaptop) return;
    _config = StreamServerConfig(
      port: _config.port,
      quality: _config.quality,
      maxFps: _config.maxFps,
      gridDivisions: _config.gridDivisions,
      sendGridToLaptop: sendToLaptop,
    );
    _notifySafely();
  }

  /// Toggles the camera coordinate grid overlay off and back on to the last
  /// selected grid density.
  void toggleGrid() {
    updateGridDivisions(
      _config.isGridEnabled
          ? StreamServerConfig.disabledGridDivisions
          : _lastEnabledGridDivisions,
    );
  }

  /// Cycles an extra 90° clockwise rotation offset for overhead camera mounts.
  void rotateQuarterTurn() {
    _extraRotationDegrees = (_extraRotationDegrees + 90) % 360;
    _notifySafely();
  }

  /// Starts the local HTTP browser & MJPEG stream server over Wi-Fi.
  Future<void> startServer(StreamServerConfig serverConfig) async {
    if (isStarting || isRunning || _disposed) return;

    if (serverConfig.gridDivisions > 0) {
      _lastEnabledGridDivisions = serverConfig.gridDivisions;
    }
    _config = serverConfig;
    _serverState = StreamServerState.starting;
    _statusMessage = 'Starting Wi-Fi HTTP stream server…';
    _stats = const StreamStats();
    _resetPipelineState();
    _notifySafely();

    if (!camera.isInitialized) {
      await camera.initialize(resolution: serverConfig.quality.resolution);
    }
    if (!camera.isInitialized) {
      _serverState = StreamServerState.error;
      _statusMessage =
          camera.errorMessage ??
          'Camera must be available before starting the browser stream server.';
      _notifySafely();
      return;
    }

    final server = _serverFactory();
    _server = server;

    try {
      await Future.wait([
        if (_encoderPool != null) _encoderPool.ensureStarted(),
        server.start(
          port: serverConfig.port,
          onViewerCountChanged: _onViewerCountChanged,
        ),
      ]);
      if (_disposed) {
        await server.stop();
        return;
      }

      await camera.startFrameStream(
        _onRawCameraFrame,
        shouldCaptureFrame: _canAcceptNextCameraFrame,
      );
      _startTelemetryWindow();
      _serverState = StreamServerState.running;
      final url = server.browserUrl ?? 'port ${serverConfig.port}';
      _statusMessage = 'Stream live — open $url in any browser on your Wi-Fi.';
      _notifySafely();
    } on CameraStreamServerException catch (e) {
      await _cleanupServer();
      _serverState = StreamServerState.error;
      _statusMessage = e.message;
      _notifySafely();
    } catch (e) {
      await _cleanupServer();
      _serverState = StreamServerState.error;
      _statusMessage = 'Failed to start browser stream server: $e';
      _notifySafely();
    }
  }

  /// Stops camera frame capture and shuts down the HTTP stream server cleanly.
  Future<void> stopServer({String? reason, bool isError = false}) async {
    _stopTelemetryWindow();
    _resetPipelineState();
    await camera.stopFrameStream();
    await _cleanupServer();

    _serverState = isError
        ? StreamServerState.error
        : StreamServerState.stopped;
    _statusMessage = reason;
    _stats = StreamStats(
      framesSent: _stats.framesSent,
      framesDropped: _stats.framesDropped,
      bytesSent: _stats.bytesSent,
      lastFrameBytes: _stats.lastFrameBytes,
      frameWidth: _stats.frameWidth,
      frameHeight: _stats.frameHeight,
    );
    _notifySafely();
  }

  void _resetPipelineState() {
    _activeEncodes = 0;
    _nextFrameSeq = 0;
    _newestBroadcastSeq = 0;
    _hasInitialSnapshot = false;
    _lastFrameStartedAt = null;
  }

  void _onViewerCountChanged(int activeViewers) {
    if (_disposed) return;
    _stats = StreamStats(
      activeViewers: activeViewers,
      framesSent: _stats.framesSent,
      framesDropped: _stats.framesDropped,
      bytesSent: _stats.bytesSent,
      lastFrameBytes: _stats.lastFrameBytes,
      currentFps: _stats.currentFps,
      kilobytesPerSecond: _stats.kilobytesPerSecond,
      frameWidth: _stats.frameWidth,
      frameHeight: _stats.frameHeight,
    );
    _notifySafely();
  }

  /// Lightweight gate checked BEFORE copying native camera plane buffers on the
  /// main UI isolate. Returns `false` (0 bytes allocated) whenever a frame
  /// would be throttled by FPS/idle interval or dropped due to backpressure.
  bool _canAcceptNextCameraFrame() {
    final server = _server;
    if (!isRunning || server == null || _disposed) return false;

    final now = DateTime.now();
    final hasViewers = server.activeViewerCount > 0;
    final requiredInterval = hasViewers
        ? _config.minFrameInterval
        : _idleSnapshotInterval;

    final last = _lastFrameStartedAt;
    if (_hasInitialSnapshot &&
        last != null &&
        now.difference(last) < requiredInterval) {
      return false;
    }

    if (_activeEncodes >= _maxConcurrentEncodes) {
      if (hasViewers) _recordDroppedFrame();
      return false;
    }
    return true;
  }

  void _onRawCameraFrame(RawCameraFrame frame) {
    if (!_canAcceptNextCameraFrame()) return;

    _lastFrameStartedAt = DateTime.now();
    final seq = ++_nextFrameSeq;
    _activeEncodes++;
    unawaited(_encodeAndBroadcast(seq, frame));
  }

  Future<void> _encodeAndBroadcast(int seq, RawCameraFrame rawFrame) async {
    try {
      if (!isRunning || _disposed) return;

      final combinedRotation =
          (rawFrame.rotationDegrees + _extraRotationDegrees) % 360;
      final orientedInput = combinedRotation == rawFrame.rotationDegrees
          ? rawFrame
          : RawCameraFrame(
              width: rawFrame.width,
              height: rawFrame.height,
              formatGroup: rawFrame.formatGroup,
              planes: rawFrame.planes,
              rotationDegrees: combinedRotation,
            );

      final quality = _config.quality.jpegQuality;
      final gridDivisions = _config.streamedGridDivisions;
      final encoded = _customEncoder != null
          ? await _customEncoder(
              orientedInput,
              quality: quality,
              gridDivisions: gridDivisions,
            )
          : await _encoderPool!.encode(
              orientedInput,
              quality: quality,
              gridDivisions: gridDivisions,
            );

      final server = _server;
      if (!isRunning || server == null || !server.isRunning || _disposed) {
        return;
      }

      if (seq <= _newestBroadcastSeq) {
        _recordDroppedFrame();
        return;
      }
      _newestBroadcastSeq = seq;
      _hasInitialSnapshot = true;

      final delivered = server.broadcastFrame(
        encoded.bytes,
        width: encoded.width,
        height: encoded.height,
      );
      _recordServedFrame(encoded, deliveredCount: delivered);
    } catch (e) {
      if (!_disposed && isRunning) {
        await stopServer(
          reason: 'Frame encoding failed: $e',
          isError: true,
        );
      }
    } finally {
      if (_activeEncodes > 0) _activeEncodes--;
    }
  }

  void _recordDroppedFrame() {
    _stats = StreamStats(
      activeViewers: _stats.activeViewers,
      framesSent: _stats.framesSent,
      framesDropped: _stats.framesDropped + 1,
      bytesSent: _stats.bytesSent,
      lastFrameBytes: _stats.lastFrameBytes,
      currentFps: _stats.currentFps,
      kilobytesPerSecond: _stats.kilobytesPerSecond,
      frameWidth: _stats.frameWidth,
      frameHeight: _stats.frameHeight,
    );
  }

  void _recordServedFrame(
    EncodedJpegFrame encoded, {
    required int deliveredCount,
  }) {
    final size = encoded.bytes.length;
    final sentIncrement = deliveredCount > 0 ? 1 : 0;
    final bytesIncrement = size * deliveredCount;
    _windowFrames += sentIncrement;
    _windowBytes += bytesIncrement;

    final wasFirstResolution = _stats.frameWidth == 0;
    _stats = StreamStats(
      activeViewers: _server?.activeViewerCount ?? _stats.activeViewers,
      framesSent: _stats.framesSent + sentIncrement,
      framesDropped: _stats.framesDropped,
      bytesSent: _stats.bytesSent + bytesIncrement,
      lastFrameBytes: size,
      currentFps: _stats.currentFps,
      kilobytesPerSecond: _stats.kilobytesPerSecond,
      frameWidth: encoded.width,
      frameHeight: encoded.height,
    );
    if (wasFirstResolution || (_stats.framesSent == 1 && sentIncrement == 1)) {
      _notifySafely();
    }
  }

  void _startTelemetryWindow() {
    _stopTelemetryWindow();
    _windowStartedAt = DateTime.now();
    _windowFrames = 0;
    _windowBytes = 0;
    _telemetryTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _flushTelemetryWindow(),
    );
  }

  void _flushTelemetryWindow() {
    if (_disposed || !isRunning) return;
    final now = DateTime.now();
    final started = _windowStartedAt ?? now;
    final elapsedSeconds = now.difference(started).inMilliseconds / 1000.0;
    final safeSeconds = elapsedSeconds <= 0 ? 1.0 : elapsedSeconds;

    final fps = _windowFrames / safeSeconds;
    final kbps = (_windowBytes / 1024.0) / safeSeconds;

    _windowStartedAt = now;
    _windowFrames = 0;
    _windowBytes = 0;

    final nextStats = StreamStats(
      activeViewers: _server?.activeViewerCount ?? _stats.activeViewers,
      framesSent: _stats.framesSent,
      framesDropped: _stats.framesDropped,
      bytesSent: _stats.bytesSent,
      lastFrameBytes: _stats.lastFrameBytes,
      currentFps: fps,
      kilobytesPerSecond: kbps,
      frameWidth: _stats.frameWidth,
      frameHeight: _stats.frameHeight,
    );
    if (nextStats == _stats) return;
    _stats = nextStats;
    _notifySafely();
  }

  void _stopTelemetryWindow() {
    _telemetryTimer?.cancel();
    _telemetryTimer = null;
    _windowFrames = 0;
    _windowBytes = 0;
    _windowStartedAt = null;
  }

  Future<void> _cleanupServer() async {
    final server = _server;
    _server = null;
    if (server != null) {
      await server.stop();
    }
  }

  /// Releases the camera, pauses the tilt sensor, and stops the server when the
  /// app moves to background.
  Future<void> handleAppPaused() async {
    tilt.stop();
    if (isRunning || isStarting) {
      await stopServer(
        reason: 'Stream server paused when the app moved to the background.',
      );
    }
    await camera.pauseCamera();
  }

  /// Re-opens the camera preview and tilt sensor when returning to foreground.
  Future<void> handleAppResumed() async {
    if (_disposed) return;
    tilt.start();
    await camera.initialize(resolution: _config.quality.resolution);
  }

  void _notifySafely() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopTelemetryWindow();
    camera.removeListener(_onCameraChanged);
    tilt.stop();
    final server = _server;
    _server = null;
    if (server != null) {
      unawaited(server.stop());
    }
    _encoderPool?.dispose();
    if (_ownsTilt) {
      tilt.dispose();
    }
    if (_ownsCamera) {
      camera.dispose();
    }
    super.dispose();
  }
}
