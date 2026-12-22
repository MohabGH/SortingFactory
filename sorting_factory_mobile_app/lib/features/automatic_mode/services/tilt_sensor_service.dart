import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// How close the phone's plane is to being parallel to the horizontal table.
enum TiltAlignmentStatus {
  /// Within `2.0°` of horizontal (`0°`).
  parallel('Parallel to table'),

  /// Between `2.0°` and `5.0°` of horizontal.
  nearlyParallel('Slightly tilted'),

  /// Tilted more than `5.0°` from horizontal.
  tilted('Tilted — level phone');

  const TiltAlignmentStatus(this.label);

  final String label;
}

/// Snapshot of the phone's tilt relative to a horizontal table (`0°` = flat /
/// parallel to the table surface).
@immutable
class TiltReading {
  const TiltReading({
    required this.tiltDegrees,
    required this.rollDegrees,
    required this.pitchDegrees,
    required this.bubbleX,
    required this.bubbleY,
  });

  const TiltReading.flat()
    : tiltDegrees = 0,
      rollDegrees = 0,
      pitchDegrees = 0,
      bubbleX = 0,
      bubbleY = 0;

  /// Angle threshold (`<= 2.0°`) considered parallel to the table.
  static const double parallelThresholdDeg = 2.0;

  /// Angle threshold (`<= 5.0°`) considered nearly parallel.
  static const double nearlyParallelThresholdDeg = 5.0;

  /// Full-scale angle (`12.0°`) corresponding to the outer rim of the 2D spirit
  /// bubble indicator.
  static const double bubbleFullScaleDeg = 12.0;

  /// Computes the phone's tilt angles from a 3-axis gravity / accelerometer
  /// vector `(x, y, z)` in `m/s²`.
  ///
  /// When the phone is parallel to the table (either screen-up with rear camera
  /// facing down, or screen-down), `x ≈ 0`, `y ≈ 0`, and `|z| ≈ 9.81`, giving
  /// `tiltDegrees = 0.0°`.
  factory TiltReading.fromGravity({
    required double x,
    required double y,
    required double z,
  }) {
    final magnitude = math.sqrt(x * x + y * y + z * z);
    if (magnitude < 0.5) {
      return const TiltReading.flat();
    }

    const radToDeg = 180.0 / math.pi;
    final xy = math.sqrt(x * x + y * y);
    final absZ = z.abs();

    final tilt = (math.atan2(xy, absZ) * radToDeg).clamp(0.0, 90.0);
    final roll = (math.atan2(x, absZ) * radToDeg).clamp(-90.0, 90.0);
    final pitch = (math.atan2(y, absZ) * radToDeg).clamp(-90.0, 90.0);

    final radial = (tilt / bubbleFullScaleDeg).clamp(0.0, 1.0);
    final dirX = xy > 1e-6 ? (-x / xy) : 0.0;
    final dirY = xy > 1e-6 ? (y / xy) : 0.0;

    return TiltReading(
      tiltDegrees: tilt,
      rollDegrees: roll,
      pitchDegrees: pitch,
      bubbleX: (dirX * radial).clamp(-1.0, 1.0),
      bubbleY: (dirY * radial).clamp(-1.0, 1.0),
    );
  }

  /// Total angle (`0.0°–90.0°`) between the phone plane and the horizontal table.
  final double tiltDegrees;

  /// Left-to-right tilt across the short axis of the phone (`-90.0°–+90.0°`).
  final double rollDegrees;

  /// Front-to-back tilt along the long axis of the phone (`-90.0°–+90.0°`).
  final double pitchDegrees;

  /// Normalized horizontal spirit-bubble offset (`-1.0..1.0`).
  final double bubbleX;

  /// Normalized vertical spirit-bubble offset (`-1.0..1.0`).
  final double bubbleY;

  bool get isParallel => tiltDegrees <= parallelThresholdDeg;

  TiltAlignmentStatus get status {
    if (tiltDegrees <= parallelThresholdDeg) {
      return TiltAlignmentStatus.parallel;
    }
    if (tiltDegrees <= nearlyParallelThresholdDeg) {
      return TiltAlignmentStatus.nearlyParallel;
    }
    return TiltAlignmentStatus.tilted;
  }

  String get formattedTilt => '${tiltDegrees.toStringAsFixed(1)}°';

  String get formattedRoll => _formatSigned(rollDegrees);

  String get formattedPitch => _formatSigned(pitchDegrees);

  static String _formatSigned(double degrees) {
    final rounded = degrees.abs() < 0.05 ? 0.0 : degrees;
    final prefix = rounded > 0 ? '+' : '';
    return '$prefix${rounded.toStringAsFixed(1)}°';
  }
}

/// Service abstraction exposing live phone tilt angle updates to Camera Mode.
abstract class TiltSensorService extends ChangeNotifier {
  /// Latest smoothed tilt measurement, or `null` before the first sample
  /// arrives (or when the device has no motion sensor).
  TiltReading? get reading;

  /// `false` only after the platform reports no gravity/accelerometer sensor.
  bool get isAvailable;

  /// Whether sensor updates are actively subscribed.
  bool get isListening;

  void start();

  void stop();
}

/// Android platform implementation backed by `DeviceTiltSensorPlugin` over an
/// [EventChannel], with exponential low-pass smoothing for jitter-free degree
/// readouts.
class PlatformTiltSensorService extends TiltSensorService {
  PlatformTiltSensorService({
    EventChannel? channel,
    this.smoothingFactor = 0.25,
    this.minUpdateInterval = const Duration(milliseconds: 80),
  }) : _channel = channel ?? const EventChannel(_channelName);

  static const String _channelName =
      'com.example.sorting_factory_mobile_app/tilt_sensor/events';

  final EventChannel _channel;
  final double smoothingFactor;
  final Duration minUpdateInterval;

  StreamSubscription<dynamic>? _subscription;
  TiltReading? _reading;
  bool _available = true;
  bool _disposed = false;

  double? _smoothX;
  double? _smoothY;
  double? _smoothZ;
  DateTime? _lastNotifiedAt;

  @override
  TiltReading? get reading => _reading;

  @override
  bool get isAvailable => _available;

  @override
  bool get isListening => _subscription != null;

  @override
  void start() {
    if (_disposed || _subscription != null) return;
    try {
      _subscription = _channel.receiveBroadcastStream().listen(
        _onEvent,
        onError: (_) => _markUnavailable(),
      );
    } on MissingPluginException {
      _markUnavailable();
    } on PlatformException {
      _markUnavailable();
    }
  }

  @override
  void stop() {
    final sub = _subscription;
    _subscription = null;
    _smoothX = null;
    _smoothY = null;
    _smoothZ = null;
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
  }

  void _onEvent(dynamic payload) {
    if (_disposed) return;

    if (payload is Map && payload['available'] == false) {
      _markUnavailable();
      return;
    }

    if (payload is List && payload.length >= 3) {
      final rawX = (payload[0] as num).toDouble();
      final rawY = (payload[1] as num).toDouble();
      final rawZ = (payload[2] as num).toDouble();
      _ingestSample(rawX, rawY, rawZ);
    }
  }

  void _ingestSample(double x, double y, double z) {
    final alpha = smoothingFactor.clamp(0.05, 1.0);
    final sx = _smoothX == null ? x : (_smoothX! + alpha * (x - _smoothX!));
    final sy = _smoothY == null ? y : (_smoothY! + alpha * (y - _smoothY!));
    final sz = _smoothZ == null ? z : (_smoothZ! + alpha * (z - _smoothZ!));
    _smoothX = sx;
    _smoothY = sy;
    _smoothZ = sz;

    final next = TiltReading.fromGravity(x: sx, y: sy, z: sz);
    final prev = _reading;
    final now = DateTime.now();

    final statusChanged = prev == null || prev.status != next.status;
    final intervalElapsed =
        _lastNotifiedAt == null ||
        now.difference(_lastNotifiedAt!) >= minUpdateInterval;
    final deltaSignificant =
        prev == null ||
        (prev.tiltDegrees - next.tiltDegrees).abs() >= 0.08 ||
        (prev.rollDegrees - next.rollDegrees).abs() >= 0.1 ||
        (prev.pitchDegrees - next.pitchDegrees).abs() >= 0.1;

    _reading = next;
    _available = true;

    if (statusChanged || (intervalElapsed && deltaSignificant)) {
      _lastNotifiedAt = now;
      if (!_disposed) notifyListeners();
    }
  }

  void _markUnavailable() {
    stop();
    if (!_available && _reading == null) return;
    _available = false;
    _reading = null;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    super.dispose();
  }
}
