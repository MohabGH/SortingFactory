import 'dart:async';
import 'dart:isolate';

import 'package:camera/camera.dart';

import 'frame_jpeg_encoder.dart';

/// Pool of persistent background Dart isolates that encode raw camera frames
/// to JPEG in parallel using zero-copy [TransferableTypedData] buffers.
///
/// Keeping worker isolates warm eliminates the 15–40 ms per-frame isolate
/// startup overhead of `Isolate.run` and reuses `JpegEncoder` lookup tables
/// and scratch RGB buffers across frames.
class FrameEncoderPool {
  FrameEncoderPool({this.workerCount = 2}) : assert(workerCount >= 1);

  final int workerCount;
  final List<_EncoderWorkerHandle> _workers = [];
  Future<void>? _starting;
  int _nextWorker = 0;
  bool _disposed = false;

  /// Number of frames currently encoding across all workers.
  int get inFlightCount => _workers.fold(0, (sum, w) => sum + w.inFlight);

  /// True when at least one persistent worker is free to accept a frame now.
  bool get hasIdleWorker =>
      _workers.isEmpty || _workers.any((w) => w.inFlight == 0);

  /// Spawns the persistent worker isolates if not already running.
  Future<void> ensureStarted() async {
    if (_disposed || _workers.isNotEmpty) return;
    final existing = _starting;
    if (existing != null) {
      await existing;
      return;
    }

    final future = _spawnAll();
    _starting = future;
    try {
      await future;
    } finally {
      _starting = null;
    }
  }

  Future<void> _spawnAll() async {
    final spawned = await Future.wait([
      for (var i = 0; i < workerCount; i++) _EncoderWorkerHandle.spawn(),
    ]);
    if (_disposed) {
      for (final worker in spawned) {
        worker.dispose();
      }
      return;
    }
    _workers.addAll(spawned);
  }

  /// Dispatches [frame] to an idle worker (or round-robin fallback) using
  /// zero-copy transferable byte buffers.
  Future<EncodedJpegFrame> encode(
    RawCameraFrame frame, {
    int quality = 72,
    int gridDivisions = 5,
  }) async {
    if (_disposed) {
      throw StateError('FrameEncoderPool has been disposed.');
    }
    if (_workers.isEmpty) {
      await ensureStarted();
    }
    if (_disposed || _workers.isEmpty) {
      throw StateError('FrameEncoderPool could not start workers.');
    }

    final worker = _pickWorker();
    return worker.encode(frame, quality: quality, gridDivisions: gridDivisions);
  }

  _EncoderWorkerHandle _pickWorker() {
    for (var i = 0; i < _workers.length; i++) {
      final idx = (_nextWorker + i) % _workers.length;
      if (_workers[idx].inFlight == 0) {
        _nextWorker = (idx + 1) % _workers.length;
        return _workers[idx];
      }
    }
    final chosen = _workers[_nextWorker];
    _nextWorker = (_nextWorker + 1) % _workers.length;
    return chosen;
  }

  void dispose() {
    _disposed = true;
    for (final worker in _workers) {
      worker.dispose();
    }
    _workers.clear();
  }
}

class _EncoderWorkerHandle {
  _EncoderWorkerHandle._({
    required this.isolate,
    required this.commandPort,
    required this.responses,
  }) {
    _subscription = responses.listen(_onMessage);
  }

  final Isolate isolate;
  final SendPort commandPort;
  final ReceivePort responses;
  late final StreamSubscription<dynamic> _subscription;
  final Map<int, Completer<EncodedJpegFrame>> _pending = {};
  int _nextJobId = 0;
  bool _disposed = false;

  int get inFlight => _pending.length;

  static Future<_EncoderWorkerHandle> spawn() async {
    final initPort = ReceivePort();
    final isolate = await Isolate.spawn(
      _encoderWorkerEntryPoint,
      initPort.sendPort,
      debugName: 'CameraJpegWorker',
    );
    final commandPort = await initPort.first as SendPort;
    initPort.close();

    final responsePort = ReceivePort();
    commandPort.send(responsePort.sendPort);

    return _EncoderWorkerHandle._(
      isolate: isolate,
      commandPort: commandPort,
      responses: responsePort,
    );
  }

  Future<EncodedJpegFrame> encode(
    RawCameraFrame frame, {
    required int quality,
    required int gridDivisions,
  }) {
    if (_disposed) {
      return Future.error(StateError('Encoder worker disposed'));
    }
    final id = _nextJobId++;
    final completer = Completer<EncodedJpegFrame>();
    _pending[id] = completer;

    final planePayload = <List<Object?>>[
      for (final plane in frame.planes)
        [
          TransferableTypedData.fromList([plane.bytes]),
          plane.bytesPerRow,
          plane.bytesPerPixel,
        ],
    ];

    commandPort.send([
      id,
      frame.width,
      frame.height,
      frame.formatGroup.index,
      frame.rotationDegrees,
      quality,
      gridDivisions,
      planePayload,
    ]);

    return completer.future;
  }

  void _onMessage(dynamic raw) {
    if (raw is! List<Object?> || raw.isEmpty) return;
    final id = raw[0] as int;
    final completer = _pending.remove(id);
    if (completer == null || completer.isCompleted) return;

    final ok = raw[1] as bool;
    if (!ok) {
      completer.completeError(StateError('${raw[2]}'));
      return;
    }

    final transferable = raw[2] as TransferableTypedData;
    final width = raw[3] as int;
    final height = raw[4] as int;
    completer.complete(
      EncodedJpegFrame(
        bytes: transferable.materialize().asUint8List(),
        width: width,
        height: height,
      ),
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _subscription.cancel();
    responses.close();
    isolate.kill(priority: Isolate.immediate);
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('Encoder worker stopped'));
      }
    }
    _pending.clear();
  }
}

void _encoderWorkerEntryPoint(SendPort initReplyPort) {
  final commandPort = ReceivePort();
  initReplyPort.send(commandPort.sendPort);

  final converter = FastFrameJpegConverter();
  SendPort? replyPort;

  commandPort.listen((dynamic message) {
    if (message is SendPort) {
      replyPort = message;
      return;
    }
    final target = replyPort;
    if (target == null || message is! List<Object?>) return;

    final jobId = message[0] as int;
    try {
      final width = message[1] as int;
      final height = message[2] as int;
      final formatIndex = message[3] as int;
      final rotation = message[4] as int;
      final quality = message[5] as int;
      final gridDivisions = message[6] as int;
      final rawPlanes = message[7] as List<Object?>;

      final planes = <RawFramePlane>[
        for (final entry in rawPlanes.cast<List<Object?>>())
          RawFramePlane(
            bytes: (entry[0] as TransferableTypedData)
                .materialize()
                .asUint8List(),
            bytesPerRow: entry[1] as int,
            bytesPerPixel: entry[2] as int?,
          ),
      ];

      final frame = RawCameraFrame(
        width: width,
        height: height,
        formatGroup: ImageFormatGroup.values[formatIndex],
        rotationDegrees: rotation,
        planes: planes,
      );

      final encoded = converter.encode(
        frame,
        quality: quality,
        gridDivisions: gridDivisions,
      );
      target.send([
        jobId,
        true,
        TransferableTypedData.fromList([encoded.bytes]),
        encoded.width,
        encoded.height,
      ]);
    } catch (e) {
      target.send([jobId, false, e.toString()]);
    }
  });
}
