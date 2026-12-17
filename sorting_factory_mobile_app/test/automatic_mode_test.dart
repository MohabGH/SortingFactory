import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sorting_factory_mobile_app/core/communication/communication_scope.dart';
import 'package:sorting_factory_mobile_app/core/communication/unconfigured_communication_service.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/automatic_mode_page.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/encoding/frame_encoder_pool.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/encoding/frame_jpeg_encoder.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/models/stream_config.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/services/camera_feed_source.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/services/camera_http_stream_server.dart';

class _DirectHttpOverrides extends HttpOverrides {}

class FakeCameraFeedSource extends CameraFeedSource {
  FakeCameraFeedSource({this.available = true, this.cameraCount = 2});

  bool available;
  final int cameraCount;
  int _cameraIdx = 0;
  bool _initialized = false;
  bool _torch = false;
  RawFrameCallback? _onFrame;
  ResolutionPreset lastResolution = ResolutionPreset.medium;

  @override
  bool get isInitializing => false;

  @override
  bool get isInitialized => _initialized;

  @override
  bool get isStreamingFrames => _onFrame != null;

  @override
  bool get canSwitchCamera => cameraCount > 1;

  @override
  bool get isTorchOn => _torch;

  @override
  String? get errorMessage =>
      available ? null : 'Fake camera unavailable for test.';

  @override
  String? get activeCameraLabel =>
      _cameraIdx == 0 ? 'Rear camera' : 'Front camera';

  @override
  double get aspectRatio => 4 / 3;

  @override
  Future<void> initialize({
    ResolutionPreset resolution = ResolutionPreset.medium,
  }) async {
    lastResolution = resolution;
    _initialized = available;
    notifyListeners();
  }

  @override
  Future<void> setResolution(ResolutionPreset resolution) async {
    lastResolution = resolution;
    notifyListeners();
  }

  @override
  Future<void> switchCamera() async {
    _cameraIdx = (_cameraIdx + 1) % cameraCount;
    notifyListeners();
  }

  @override
  Future<void> toggleTorch() async {
    _torch = !_torch;
    notifyListeners();
  }

  @override
  Future<void> startFrameStream(RawFrameCallback onFrame) async {
    _onFrame = onFrame;
    notifyListeners();
  }

  @override
  Future<void> stopFrameStream() async {
    _onFrame = null;
    notifyListeners();
  }

  @override
  Future<void> pauseCamera() async {
    _initialized = false;
    _onFrame = null;
    notifyListeners();
  }

  void emitBgraFrame({int width = 16, int height = 12}) {
    final callback = _onFrame;
    if (callback == null) return;
    final bytes = Uint8List(width * height * 4);
    for (var i = 0; i < bytes.length; i += 4) {
      bytes[i] = 40;
      bytes[i + 1] = 180;
      bytes[i + 2] = 220;
      bytes[i + 3] = 255;
    }
    callback(
      RawCameraFrame(
        width: width,
        height: height,
        formatGroup: ImageFormatGroup.bgra8888,
        planes: [RawFramePlane(bytes: bytes, bytesPerRow: width * 4)],
      ),
    );
  }

  @override
  Widget buildPreview(BuildContext context) =>
      const ColoredBox(key: ValueKey('fake-camera-preview'), color: Colors.teal);
}

class FakeCameraHttpStreamServer implements CameraHttpStreamServer {
  FakeCameraHttpStreamServer({this.fakeIp = '192.168.1.45'});

  final String fakeIp;
  bool _running = false;
  int? _port;
  int _viewers = 0;
  ViewerCountChangedCallback? _onViewersChanged;
  final List<Uint8List> broadcastedFrames = [];

  @override
  bool get isRunning => _running;

  @override
  String? get hostIp => _running ? fakeIp : null;

  @override
  int? get boundPort => _port;

  @override
  int get activeViewerCount => _viewers;

  @override
  String? get browserUrl => _running && _port != null
      ? StreamServerConfig.buildBrowserUrl(fakeIp, _port!)
      : null;

  @override
  String? get mjpegStreamUrl => _running && _port != null
      ? StreamServerConfig.buildMjpegUrl(fakeIp, _port!)
      : null;

  void simulateViewerCount(int count) {
    _viewers = count;
    _onViewersChanged?.call(count);
  }

  @override
  Future<void> start({
    required int port,
    required ViewerCountChangedCallback onViewerCountChanged,
  }) async {
    _port = port;
    _running = true;
    _onViewersChanged = onViewerCountChanged;
  }

  @override
  int broadcastFrame(
    Uint8List jpegBytes, {
    required int width,
    required int height,
  }) {
    broadcastedFrames.add(jpegBytes);
    return _viewers;
  }

  @override
  Future<void> stop() async {
    _running = false;
    _port = null;
    _viewers = 0;
    _onViewersChanged?.call(0);
  }
}

void main() {
  group('StreamServerConfig', () {
    test('validates HTTP ports and constructs browser & MJPEG URLs', () {
      expect(StreamServerConfig.validatePort(''), isNotNull);
      expect(StreamServerConfig.validatePort('80'), isNotNull);
      expect(StreamServerConfig.validatePort('70000'), isNotNull);
      expect(StreamServerConfig.validatePort('8080'), isNull);

      expect(
        StreamServerConfig.buildBrowserUrl('192.168.1.45', 8080),
        'http://192.168.1.45:8080',
      );
      expect(
        StreamServerConfig.buildMjpegUrl('192.168.1.45', 8080),
        'http://192.168.1.45:8080/stream',
      );
      expect(
        StreamServerConfig.buildSnapshotUrl('192.168.1.45', 8080),
        'http://192.168.1.45:8080/snapshot.jpg',
      );
    });
  });

  group('FrameJpegEncoder & FrameEncoderPool', () {
    test('encodes 3-plane YUV420, biplanar YUV420, NV21 and BGRA8888', () {
      const w = 16;
      const h = 10;

      final threePlane = RawCameraFrame(
        width: w,
        height: h,
        formatGroup: ImageFormatGroup.yuv420,
        rotationDegrees: 90,
        planes: [
          RawFramePlane(bytes: Uint8List(w * h), bytesPerRow: w),
          RawFramePlane(
            bytes: Uint8List((w ~/ 2) * (h ~/ 2)),
            bytesPerRow: w ~/ 2,
          ),
          RawFramePlane(
            bytes: Uint8List((w ~/ 2) * (h ~/ 2)),
            bytesPerRow: w ~/ 2,
          ),
        ],
      );
      final encoded = FrameJpegEncoder.encodeSync(threePlane, quality: 80);
      expect(encoded.width, h);
      expect(encoded.height, w);
      expect(img.decodeJpg(encoded.bytes), isNotNull);

      final biplanar = RawCameraFrame(
        width: w,
        height: h,
        formatGroup: ImageFormatGroup.yuv420,
        planes: [
          RawFramePlane(bytes: Uint8List(w * h), bytesPerRow: w),
          RawFramePlane(bytes: Uint8List(w * (h ~/ 2)), bytesPerRow: w),
        ],
      );
      expect(
        img.decodeJpg(FrameJpegEncoder.encodeSync(biplanar).bytes),
        isNotNull,
      );

      final nv21 = RawCameraFrame(
        width: w,
        height: h,
        formatGroup: ImageFormatGroup.nv21,
        planes: [
          RawFramePlane(
            bytes: Uint8List(w * h + w * (h ~/ 2)),
            bytesPerRow: w,
          ),
        ],
      );
      expect(img.decodeJpg(FrameJpegEncoder.encodeSync(nv21).bytes), isNotNull);
    });

    test('rotates 0/90/180/270 in single pass and encodes via persistent pool', () async {
      const w = 32;
      const h = 16;
      final bgraBytes = Uint8List(w * h * 4);
      for (var y = 0; y < 8; y++) {
        for (var x = 0; x < 8; x++) {
          final i = (y * w + x) * 4;
          bgraBytes[i] = 0;
          bgraBytes[i + 1] = 0;
          bgraBytes[i + 2] = 255;
          bgraBytes[i + 3] = 255;
        }
      }

      for (final (angle, checkX, checkY) in [
        (0, 2, 2),
        (90, h - 3, 2),
        (180, w - 3, h - 3),
        (270, 2, w - 3),
      ]) {
        final encoded = FrameJpegEncoder.encodeSync(
          RawCameraFrame(
            width: w,
            height: h,
            formatGroup: ImageFormatGroup.bgra8888,
            rotationDegrees: angle,
            planes: [RawFramePlane(bytes: bgraBytes, bytesPerRow: w * 4)],
          ),
          quality: 90,
        );
        final decoded = img.decodeJpg(encoded.bytes)!;
        final pixel = decoded.getPixel(checkX, checkY);
        expect(pixel.r, greaterThan(200), reason: 'Red quadrant after $angle°');
        expect(pixel.b, lessThan(40), reason: 'Red quadrant after $angle°');
      }

      final pool = FrameEncoderPool(workerCount: 2);
      addTearDown(pool.dispose);
      await pool.ensureStarted();

      final sampleFrame = RawCameraFrame(
        width: 160,
        height: 120,
        formatGroup: ImageFormatGroup.yuv420,
        rotationDegrees: 90,
        planes: [
          RawFramePlane(bytes: Uint8List(160 * 120), bytesPerRow: 160),
          RawFramePlane(bytes: Uint8List(80 * 60), bytesPerRow: 80),
          RawFramePlane(bytes: Uint8List(80 * 60), bytesPerRow: 80),
        ],
      );

      final results = await Future.wait([
        for (var i = 0; i < 6; i++) pool.encode(sampleFrame, quality: 72),
      ]);
      expect(results, hasLength(6));
      for (final res in results) {
        expect(res.width, 120);
        expect(res.height, 160);
      }
    });
  });

  group('IoCameraHttpStreamServer loopback HTTP streaming', () {
    test('serves browser HTML viewer, /stream MJPEG feed and /snapshot.jpg', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = IoCameraHttpStreamServer(
          ipResolver: () async => '127.0.0.1',
        );
        addTearDown(server.stop);

        var viewerCount = 0;
        await server.start(
          port: 0,
          onViewerCountChanged: (count) => viewerCount = count,
        );
        final port = server.boundPort!;
        expect(server.browserUrl, 'http://127.0.0.1:$port');
        expect(server.mjpegStreamUrl, 'http://127.0.0.1:$port/stream');

        final client = HttpClient()..findProxy = ((_) => 'DIRECT');
        addTearDown(() => client.close(force: true));

        // 1. Verify GET / serves the HTML5 browser stream viewer page.
        final htmlReq = await client.getUrl(Uri.parse(server.browserUrl!));
        final htmlResp = await htmlReq.close();
        expect(htmlResp.statusCode, HttpStatus.ok);
        final html = await utf8.decoder.bind(htmlResp).join();
        expect(html, contains('<img id="stream" src="/stream"'));

        // 2. Open GET /stream and broadcast a live JPEG frame.
        final streamReq = await client.getUrl(
          Uri.parse(server.mjpegStreamUrl!),
        );
        final streamResp = await streamReq.close();
        expect(streamResp.statusCode, HttpStatus.ok);
        expect(
          streamResp.headers.contentType.toString(),
          contains('multipart/x-mixed-replace'),
        );
        await Future<void>.delayed(const Duration(milliseconds: 25));
        expect(viewerCount, 1);

        final sampleJpeg = Uint8List.fromList([
          0xFF,
          0xD8,
          10,
          20,
          30,
          0xFF,
          0xD9,
        ]);
        final receivedBytes = <int>[];
        final gotJpeg = Completer<void>();
        final sub = streamResp.listen((chunk) {
          receivedBytes.addAll(chunk);
          if (receivedBytes.length >= sampleJpeg.length + 20 &&
              !gotJpeg.isCompleted) {
            gotJpeg.complete();
          }
        });

        final delivered = server.broadcastFrame(
          sampleJpeg,
          width: 320,
          height: 240,
        );
        expect(delivered, 1);
        await gotJpeg.future.timeout(const Duration(seconds: 5));
        await sub.cancel();

        final rawText = latin1.decode(receivedBytes);
        expect(rawText, contains('--frame'));
        expect(rawText, contains('Content-Type: image/jpeg'));

        // 3. Verify GET /snapshot.jpg returns the latest JPEG frame.
        final snapReq = await client.getUrl(
          Uri.parse('http://127.0.0.1:$port/snapshot.jpg'),
        );
        final snapResp = await snapReq.close();
        expect(snapResp.statusCode, HttpStatus.ok);
        final snapBytes = await snapResp.fold<List<int>>(
          <int>[],
          (acc, chunk) => acc..addAll(chunk),
        );
        expect(snapBytes, orderedEquals(sampleJpeg));
      }, _DirectHttpOverrides());
    });
  });

  group('AutomaticModePage widget', () {
    Widget buildHarness({
      Key? pageKey,
      required FakeCameraFeedSource camera,
      required FakeCameraHttpStreamServer server,
    }) {
      return CommunicationScope(
        service: UnconfiguredCommunicationService(),
        child: MaterialApp(
          home: Scaffold(
            body: AutomaticModePage(
              key: pageKey,
              cameraSource: camera,
              serverFactory: () => server,
              frameEncoder: (frame, {int quality = 72}) async =>
                  FrameJpegEncoder.encodeSync(frame, quality: quality),
            ),
          ),
        ),
      );
    }

    testWidgets('starts browser URL server, serves frames and stops cleanly', (
      tester,
    ) async {
      final camera = FakeCameraFeedSource();
      final server = FakeCameraHttpStreamServer(fakeIp: '192.168.1.45');

      await tester.pumpWidget(buildHarness(camera: camera, server: server));
      await tester.pumpAndSettle();

      // Invalid port (< 1024) shows validation error without starting server.
      final portField = find.byKey(const ValueKey('stream-port-field'));
      final startBtn = find.byKey(const ValueKey('start-stream-button'));
      await tester.ensureVisible(portField);
      await tester.enterText(portField, '80');
      await tester.ensureVisible(startBtn);
      await tester.pumpAndSettle();
      await tester.tap(startBtn);
      await tester.pump();
      expect(find.text('1024–65535'), findsOneWidget);
      expect(server.isRunning, isFalse);

      // Valid port starts server and displays live browser URL.
      await tester.ensureVisible(portField);
      await tester.enterText(portField, '8080');
      await tester.ensureVisible(startBtn);
      await tester.pumpAndSettle();
      await tester.tap(startBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(server.isRunning, isTrue);
      expect(find.text('http://192.168.1.45:8080'), findsOneWidget);

      // Connect a simulated browser viewer and emit a camera frame.
      server.simulateViewerCount(1);
      await tester.pump();
      expect(find.text('1 browser / AI viewer connected'), findsOneWidget);

      camera.emitBgraFrame(width: 24, height: 18);
      await tester.pump(const Duration(milliseconds: 50));
      expect(server.broadcastedFrames, isNotEmpty);

      // Stop server cleanly.
      final stopBtn = find.byKey(const ValueKey('stop-stream-button'));
      await tester.scrollUntilVisible(
        stopBtn,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(stopBtn);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(stopBtn);
      await tester.pumpAndSettle();

      expect(server.isRunning, isFalse);
      await tester.scrollUntilVisible(
        startBtn,
        -100,
        scrollable: find.byType(Scrollable).first,
      );
      expect(startBtn, findsOneWidget);
    });

    testWidgets('fits narrow 320x640 and 360x640 phone screens without overflow', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      for (final width in [360.0, 320.0]) {
        tester.view.physicalSize = Size(width, 640);
        tester.view.devicePixelRatio = 1.0;

        final camera = FakeCameraFeedSource();
        final server = FakeCameraHttpStreamServer();

        await tester.pumpWidget(
          buildHarness(
            pageKey: UniqueKey(),
            camera: camera,
            server: server,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final startBtn = find.byKey(const ValueKey('start-stream-button'));
        await tester.ensureVisible(startBtn);
        await tester.pumpAndSettle();
        await tester.tap(startBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);

        final scrollable = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text('Browser & Python AI URL guide'),
          140,
          scrollable: scrollable,
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
      }
    });
  });
}
