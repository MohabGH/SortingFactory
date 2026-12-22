import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';

/// Resolution and JPEG compression preset for live browser & AI streaming.
enum StreamQualityPreset {
  low('Low (240p)', ResolutionPreset.low, 62),
  medium('Medium (480p)', ResolutionPreset.medium, 72),
  high('High (720p)', ResolutionPreset.high, 80);

  const StreamQualityPreset(this.label, this.resolution, this.jpegQuality);

  final String label;
  final ResolutionPreset resolution;
  final int jpegQuality;
}

/// Lifecycle state of the phone-hosted Wi-Fi HTTP camera stream server.
enum StreamServerState {
  stopped('Server stopped'),
  starting('Starting server…'),
  running('Live on Wi-Fi'),
  error('Server error');

  const StreamServerState(this.label);

  final String label;

  bool get isActive => this == starting || this == running;
}

/// Configuration for the local HTTP browser & MJPEG stream server hosted on the
/// mobile device.
@immutable
class StreamServerConfig {
  const StreamServerConfig({
    this.port = defaultPort,
    this.quality = StreamQualityPreset.medium,
    this.maxFps = defaultMaxFps,
    this.gridDivisions = defaultGridDivisions,
    this.sendGridToLaptop = true,
  });

  static const int defaultPort = 8080;
  static const int defaultMaxFps = 30;
  static const int disabledGridDivisions = 0;
  static const int defaultGridDivisions = 5;
  static const List<int> supportedFpsOptions = [10, 15, 24, 30, 60];
  static const List<int> supportedGridOptions = [0, 3, 5, 7, 9];

  final int port;
  final StreamQualityPreset quality;
  final int maxFps;

  /// `0` when the grid overlay is disabled; otherwise an odd number of uniform
  /// square cells across the shorter frame side with the center cell `(0, 0)`
  /// highlighted in red.
  final int gridDivisions;

  /// When `false` and [isGridEnabled] is `true`, the grid and red center square
  /// remain visible on the phone preview for alignment, while clean un-annotated
  /// video frames are sent to the AI laptop.
  final bool sendGridToLaptop;

  bool get isGridEnabled => gridDivisions > 0;

  /// Grid divisions burned onto outgoing JPEG frames sent to the laptop (`0`
  /// when the grid is disabled OR kept phone-only).
  int get streamedGridDivisions =>
      (isGridEnabled && sendGridToLaptop) ? gridDivisions : disabledGridDivisions;

  /// Minimum interval between two encoded frames when viewers are connected.
  Duration get minFrameInterval =>
      Duration(microseconds: (1000000 / maxFps.clamp(1, 60)).round());

  /// Browser viewer page URL (`http://<host>:<port>`).
  static String buildBrowserUrl(String host, int port) =>
      Uri(scheme: 'http', host: host, port: port).toString();

  /// Raw multipart MJPEG stream URL (`http://<host>:<port>/stream`) for
  /// `<img src>` and OpenCV `cv2.VideoCapture(url)`.
  static String buildMjpegUrl(String host, int port) =>
      Uri(scheme: 'http', host: host, port: port, path: '/stream').toString();

  /// Single-frame JPEG snapshot URL (`http://<host>:<port>/snapshot.jpg`).
  static String buildSnapshotUrl(String host, int port) => Uri(
    scheme: 'http',
    host: host,
    port: port,
    path: '/snapshot.jpg',
  ).toString();

  /// Validates a TCP port number entered in the UI (`1024–65535`).
  static String? validatePort(String? raw) {
    final value = raw?.trim() ?? '';
    if (value.isEmpty) return 'Required';
    final port = int.tryParse(value);
    if (port == null || port < 1024 || port > 65535) {
      return '1024–65535';
    }
    return null;
  }
}

/// Live telemetry counters for the HTTP camera stream server.
@immutable
class StreamStats {
  const StreamStats({
    this.activeViewers = 0,
    this.framesSent = 0,
    this.framesDropped = 0,
    this.bytesSent = 0,
    this.lastFrameBytes = 0,
    this.currentFps = 0,
    this.kilobytesPerSecond = 0,
    this.frameWidth = 0,
    this.frameHeight = 0,
  });

  final int activeViewers;
  final int framesSent;
  final int framesDropped;
  final int bytesSent;
  final int lastFrameBytes;
  final double currentFps;
  final double kilobytesPerSecond;
  final int frameWidth;
  final int frameHeight;

  String get resolutionLabel =>
      frameWidth > 0 && frameHeight > 0 ? '$frameWidth×$frameHeight' : '—';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is StreamStats &&
          other.activeViewers == activeViewers &&
          other.framesSent == framesSent &&
          other.framesDropped == framesDropped &&
          other.bytesSent == bytesSent &&
          other.lastFrameBytes == lastFrameBytes &&
          other.currentFps == currentFps &&
          other.kilobytesPerSecond == kilobytesPerSecond &&
          other.frameWidth == frameWidth &&
          other.frameHeight == frameHeight);

  @override
  int get hashCode => Object.hash(
    activeViewers,
    framesSent,
    framesDropped,
    bytesSent,
    lastFrameBytes,
    currentFps,
    kilobytesPerSecond,
    frameWidth,
    frameHeight,
  );
}
