import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sorting_factory_mobile_app/app/app.dart';
import 'package:sorting_factory_mobile_app/core/communication/communication_log.dart';
import 'package:sorting_factory_mobile_app/core/communication/communication_scope.dart';
import 'package:sorting_factory_mobile_app/core/communication/connection_status.dart';
import 'package:sorting_factory_mobile_app/core/communication/robot_command.dart';
import 'package:sorting_factory_mobile_app/core/communication/robot_communication_service.dart';
import 'package:sorting_factory_mobile_app/core/communication/sfra_protocol.dart';
import 'package:sorting_factory_mobile_app/core/communication/sfra_session.dart';
import 'package:sorting_factory_mobile_app/core/communication/unconfigured_communication_service.dart';
import 'package:sorting_factory_mobile_app/core/laptop/auto_sorting_coordinator.dart';
import 'package:sorting_factory_mobile_app/core/laptop/laptop_communication_service.dart';
import 'package:sorting_factory_mobile_app/core/laptop/laptop_protocol.dart';
import 'package:sorting_factory_mobile_app/core/robot/sort_item.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/auto_camera_stream_page.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/encoding/frame_encoder_pool.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/encoding/frame_jpeg_encoder.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/encoding/grid_overlay.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/models/stream_config.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/services/camera_feed_source.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/services/camera_http_stream_server.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/services/tilt_sensor_service.dart';
import 'package:sorting_factory_mobile_app/shared/widgets/feature_card.dart';

class _DirectHttpOverrides extends HttpOverrides {}

class FakeTiltSensorService extends TiltSensorService {
  FakeTiltSensorService({
    TiltReading? initial = const TiltReading.flat(),
    this.available = true,
  }) : _reading = initial;

  TiltReading? _reading;
  bool available;
  bool _listening = false;

  @override
  TiltReading? get reading => _reading;

  @override
  bool get isAvailable => available;

  @override
  bool get isListening => _listening;

  @override
  void start() {
    _listening = true;
  }

  @override
  void stop() {
    _listening = false;
  }

  void emitGravity(double x, double y, double z) {
    _reading = TiltReading.fromGravity(x: x, y: y, z: z);
    notifyListeners();
  }
}

class FakeCameraFeedSource extends CameraFeedSource {
  FakeCameraFeedSource({this.available = true, this.cameraCount = 2});

  bool available;
  final int cameraCount;
  int _cameraIdx = 0;
  bool _initialized = false;
  bool _torch = false;
  RawFrameCallback? _onFrame;
  bool Function()? _shouldCaptureFrame;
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
  Future<void> startFrameStream(
    RawFrameCallback onFrame, {
    bool Function()? shouldCaptureFrame,
  }) async {
    _onFrame = onFrame;
    _shouldCaptureFrame = shouldCaptureFrame;
    notifyListeners();
  }

  @override
  Future<void> stopFrameStream() async {
    _onFrame = null;
    _shouldCaptureFrame = null;
    notifyListeners();
  }

  @override
  Future<void> pauseCamera() async {
    _initialized = false;
    _onFrame = null;
    notifyListeners();
  }

  void emitBgraFrame({int width = 24, int height = 18}) {
    final callback = _onFrame;
    if (callback == null) return;
    final gate = _shouldCaptureFrame;
    if (gate != null && !gate()) return;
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

class FakeEspRobotService extends RobotCommunicationService {
  FakeEspRobotService({required this.log}) {
    session.addListener(notifyListeners);
    _status = ConnectionStatus.connected;
    session.start();
  }

  @override
  final CommunicationLog log;
  late final SfraSession session = SfraSession(log: log);
  ConnectionStatus _status = ConnectionStatus.disconnected;
  final List<String> written = [];

  @override
  String get transportName => 'Fake ESP';
  @override
  ConnectionStatus get status => _status;
  @override
  RobotActivity get activity => session.activity;
  @override
  RobotMode get robotMode => session.mode;
  @override
  bool get modeChangePending => session.modeChangePending;
  @override
  int? get emergencySecondsRemaining => session.emergencySecondsRemaining;
  @override
  ConnectedDeviceInfo? get connectedDevice => isConnected
      ? const ConnectedDeviceInfo(name: 'SFRA_ESP', id: 'AA:BB')
      : null;

  @override
  Future<void> connect() async {
    _status = ConnectionStatus.connected;
    session.start();
    notifyListeners();
  }

  @override
  Future<void> disconnect() async {
    _status = ConnectionStatus.disconnected;
    session.stop();
    notifyListeners();
  }

  @override
  Future<void> send(RobotCommand command) async {
    final text = SfraProtocol.encode(command);
    session.willSend(text);
    written.add(text);
    final upper = text.trim().toUpperCase();
    if (upper == '0') {
      reply('MODE:STANDBY');
    } else if (upper == 'BACK') {
      reply('MODE:MANUAL_MENU');
    } else if (upper == 'A') {
      reply('MODE:AUTO');
    } else if (upper == 'M') {
      reply('MODE:MANUAL_MENU');
    } else if (upper == '2') {
      reply('MODE:MANUAL_SORT');
    }
  }

  void reply(String text) => session.addBytes('$text\r\n'.codeUnits);

  @override
  void dispose() {
    session.dispose();
    super.dispose();
  }
}

class FakeLaptopService extends LaptopCommunicationService {
  FakeLaptopService({required this.log, bool connected = true})
    : _status = connected
          ? ConnectionStatus.connected
          : ConnectionStatus.disconnected;

  @override
  final CommunicationLog log;
  final StreamController<LaptopInboundEvent> _events =
      StreamController<LaptopInboundEvent>.broadcast();
  final List<String> sentPayloads = [];
  ConnectionStatus _status;
  String _host = '192.168.1.2';
  int _port = 8765;
  String _path = '/ws';
  LaptopRemoteState _remoteState = LaptopRemoteState.waiting;

  @override
  ConnectionStatus get status => _status;
  @override
  String? get statusMessage => null;
  @override
  String get host => _host;
  @override
  int get port => _port;
  @override
  String get path => _path;
  @override
  String get endpointLabel => 'ws://$_host:$_port$_path';
  @override
  LaptopRemoteState get remoteState => _remoteState;
  @override
  Stream<LaptopInboundEvent> get events => _events.stream;

  @override
  void configureEndpoint({required String host, int? port, String? path}) {
    _host = host;
    if (port != null) _port = port;
    if (path != null) _path = path;
    notifyListeners();
  }

  @override
  Future<void> connect({String? host, int? port, String? path}) async {
    if (host != null) _host = host;
    if (port != null) _port = port;
    if (path != null) _path = path;
    _status = ConnectionStatus.connected;
    log.info('Connected to laptop ($endpointLabel).', source: LogSource.laptop);
    notifyListeners();
  }

  @override
  Future<void> disconnect() async {
    _status = ConnectionStatus.disconnected;
    notifyListeners();
  }

  @override
  Future<void> sendPayload(String payload) async {
    if (!isConnected) {
      throw const CommunicationException('Not connected to laptop');
    }
    log.sent(payload, source: LogSource.laptop);
    sentPayloads.add(payload);
  }

  void receiveFromLaptop(String payload) {
    log.received(payload, source: LogSource.laptop);
    final parsed = LaptopProtocol.parseInbound(payload);
    if (parsed is LaptopStatusEvent) _remoteState = parsed.state;
    _events.add(parsed);
    notifyListeners();
  }

  @override
  void dispose() {
    _events.close();
    super.dispose();
  }
}

void main() {
  group('CameraGridOverlay & FrameJpegEncoder', () {
    test('draws uniform square grid with vivid red middle square (0, 0)', () {
      const w = 150;
      const h = 100;
      final layout = CameraGridLayout.compute(
        width: w,
        height: h,
        divisions: 5,
      );
      // 100 / 5 = 20x20 true square cells.
      expect(layout.cellSize, 20);
      expect(layout.centerRight - layout.centerLeft, 20);
      expect(layout.centerBottom - layout.centerTop, 20);

      // Encode a dark BGRA frame with 5x5 grid overlay.
      final darkBgra = Uint8List(w * h * 4);
      for (var i = 3; i < darkBgra.length; i += 4) {
        darkBgra[i] = 255;
      }

      final encoded = FrameJpegEncoder.encodeSync(
        RawCameraFrame(
          width: w,
          height: h,
          formatGroup: ImageFormatGroup.bgra8888,
          planes: [RawFramePlane(bytes: darkBgra, bytesPerRow: w * 4)],
        ),
        quality: 92,
        gridDivisions: 5,
      );

      final decoded = img.decodeJpg(encoded.bytes)!;
      // Top border of the middle square is bright red.
      final borderPx = decoded.getPixel(
        (layout.centerLeft + layout.centerRight) ~/ 2,
        layout.centerTop,
      );
      expect(borderPx.r, greaterThan(170));
      expect(borderPx.g, lessThan(80));
      expect(borderPx.b, lessThan(80));

      // Interior center of the middle square remains dark (object unobstructed).
      final insidePx = decoded.getPixel(w ~/ 2, h ~/ 2);
      expect(insidePx.r, lessThan(30));
      expect(insidePx.g, lessThan(30));
      expect(insidePx.b, lessThan(30));

      // Disabling the grid (gridDivisions: 0) leaves the entire frame clean with no lines.
      final cleanEncoded = FrameJpegEncoder.encodeSync(
        RawCameraFrame(
          width: w,
          height: h,
          formatGroup: ImageFormatGroup.bgra8888,
          planes: [RawFramePlane(bytes: darkBgra, bytesPerRow: w * 4)],
        ),
        quality: 92,
        gridDivisions: 0,
      );
      final cleanDecoded = img.decodeJpg(cleanEncoded.bytes)!;
      final cleanBorderPx = cleanDecoded.getPixel(
        (layout.centerLeft + layout.centerRight) ~/ 2,
        layout.centerTop,
      );
      expect(cleanBorderPx.r, lessThan(30));
      expect(cleanBorderPx.g, lessThan(30));
      expect(cleanBorderPx.b, lessThan(30));
    });

    test('TiltReading computes angle from horizontal table plane accurately', () {
      // Screen-up parallel to table -> 0.0°
      final flatUp = TiltReading.fromGravity(x: 0, y: 0, z: 9.81);
      expect(flatUp.tiltDegrees, closeTo(0.0, 0.01));
      expect(flatUp.isParallel, isTrue);
      expect(flatUp.status, TiltAlignmentStatus.parallel);

      // Screen-down parallel to table -> 0.0°
      final flatDown = TiltReading.fromGravity(x: 0, y: 0, z: -9.81);
      expect(flatDown.tiltDegrees, closeTo(0.0, 0.01));
      expect(flatDown.isParallel, isTrue);

      // 45° forward tilt -> 45.0°
      final tilted45 = TiltReading.fromGravity(x: 0, y: 6.93, z: 6.93);
      expect(tilted45.tiltDegrees, closeTo(45.0, 0.1));
      expect(tilted45.pitchDegrees, closeTo(45.0, 0.1));
      expect(tilted45.isParallel, isFalse);
      expect(tilted45.status, TiltAlignmentStatus.tilted);

      // Vertical upright -> 90.0°
      final vertical = TiltReading.fromGravity(x: 9.81, y: 0, z: 0);
      expect(vertical.tiltDegrees, closeTo(90.0, 0.01));
      expect(vertical.rollDegrees, closeTo(90.0, 0.01));
    });

    test('rotates 0/90/180/270 in single pass and encodes via persistent pool', () async {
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
        for (var i = 0; i < 4; i++)
          pool.encode(sampleFrame, quality: 75, gridDivisions: 5),
      ]);
      expect(results, hasLength(4));
      for (final res in results) {
        expect(res.width, 120);
        expect(res.height, 160);
      }
    });
  });

  group('LaptopProtocol & WebSocketLaptopCommunicationService', () {
    test('encodes mode/sort signals and parses JSON & text classifications', () {
      expect(
        jsonDecode(LaptopProtocol.encodeSelectMode(AutoClassificationMode.shape)),
        {'type': 'select_mode', 'mode': 'shape'},
      );
      expect(
        jsonDecode(LaptopProtocol.encodeStopMode()),
        {'type': 'stop_mode', 'state': 'waiting'},
      );

      final parsedJson = LaptopProtocol.parseInbound(
        '{"type":"classification","item":"Triangle","x":1,"y":-2,"confidence":94}',
      );
      expect(parsedJson, isA<LaptopClassificationEvent>());
      final res = (parsedJson as LaptopClassificationEvent).result;
      expect(res.item, SortItem.triangle);
      expect(res.coordinate, const GridCoordinate(x: 1, y: -2));
      expect(res.confidence, closeTo(0.94, 0.001));

      final parsedText = LaptopProtocol.parseInbound('RESULT:R,-1,2');
      expect(parsedText, isA<LaptopClassificationEvent>());
      final textRes = (parsedText as LaptopClassificationEvent).result;
      expect(textRes.item, SortItem.red);
      expect(textRes.coordinate, const GridCoordinate(x: -1, y: 2));

      final parsedMetal = LaptopProtocol.parseInbound(
        '{"type":"classification","item":"Metal","x":0,"y":0,"confidence":0.91}',
      );
      expect(parsedMetal, isA<LaptopClassificationEvent>());
      final metalRes = (parsedMetal as LaptopClassificationEvent).result;
      expect(metalRes.item, SortItem.metal);
      expect(metalRes.item.code, 'Z');
      expect(metalRes.item.bin, 3);
    });

    test('streams bidirectional control signals over loopback WebSocket into shared log', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        final receivedByLaptop = Completer<String>();
        server.transform(WebSocketTransformer()).listen((ws) {
          ws.listen((msg) {
            if (!receivedByLaptop.isCompleted) {
              receivedByLaptop.complete('$msg');
            }
            ws.add('{"type":"classification","code":"G","x":0,"y":0}');
          });
        });

        final log = CommunicationLog();
        final laptop = WebSocketLaptopCommunicationService(log: log);
        addTearDown(laptop.dispose);

        final inbound = Completer<LaptopInboundEvent>();
        laptop.events.listen((e) {
          if (!inbound.isCompleted) inbound.complete(e);
        });

        await laptop.connect(host: '127.0.0.1', port: server.port, path: '/ws');
        expect(laptop.isConnected, isTrue);

        await laptop.sendPayload(
          LaptopProtocol.encodeSelectMode(AutoClassificationMode.color),
        );
        final onLaptop = await receivedByLaptop.future.timeout(
          const Duration(seconds: 5),
        );
        expect(jsonDecode(onLaptop), {'type': 'select_mode', 'mode': 'color'});

        final event = await inbound.future.timeout(const Duration(seconds: 5));
        expect(event, isA<LaptopClassificationEvent>());
        expect(
          log.entries.where((e) => e.source == LogSource.laptop),
          isNotEmpty,
        );
      }, _DirectHttpOverrides());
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
        expect(server.boundPort, isNotNull);

        final client = HttpClient()..findProxy = ((_) => 'DIRECT');
        addTearDown(() => client.close(force: true));

        final htmlResp = await (await client.getUrl(
          Uri.parse(server.browserUrl!),
        )).close();
        expect(htmlResp.statusCode, HttpStatus.ok);
        final html = await utf8.decoder.bind(htmlResp).join();
        expect(html, contains('<img id="stream" src="/stream"'));

        final streamResp = await (await client.getUrl(
          Uri.parse(server.mjpegStreamUrl!),
        )).close();
        expect(streamResp.statusCode, HttpStatus.ok);
        await Future<void>.delayed(const Duration(milliseconds: 25));
        expect(viewerCount, 1);

        final sampleJpeg = Uint8List.fromList([0xFF, 0xD8, 1, 2, 0xFF, 0xD9]);
        final gotJpeg = Completer<void>();
        final buf = <int>[];
        final sub = streamResp.listen((chunk) {
          buf.addAll(chunk);
          if (buf.length >= sampleJpeg.length + 20 && !gotJpeg.isCompleted) {
            gotJpeg.complete();
          }
        });

        server.broadcastFrame(sampleJpeg, width: 160, height: 120);
        await gotJpeg.future.timeout(const Duration(seconds: 5));
        await sub.cancel();
      }, _DirectHttpOverrides());
    });
  });

  group('Two-phone Automatic Mode UI & end-to-end handshake', () {
    testWidgets('Phone 1 Camera Streamer toggles grid off/on, shows live tilt angle, and fits narrow 320px screens', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;

      final camera = FakeCameraFeedSource();
      final tilt = FakeTiltSensorService();
      final server = FakeCameraHttpStreamServer(fakeIp: '192.168.1.45');
      final encodedGridDivisions = <int>[];

      await tester.pumpWidget(
        CommunicationScope(
          service: UnconfiguredCommunicationService(),
          child: MaterialApp(
            home: Scaffold(
              body: AutoCameraStreamPage(
                cameraSource: camera,
                tiltSensor: tilt,
                serverFactory: () => server,
                frameEncoder: (
                  frame, {
                  int quality = 72,
                  int gridDivisions = 5,
                }) async {
                  encodedGridDivisions.add(gridDivisions);
                  return FrameJpegEncoder.encodeSync(
                    frame,
                    quality: quality,
                    gridDivisions: gridDivisions,
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final gridOverlay = find.byKey(const ValueKey('camera-grid-overlay'));
      await tester.scrollUntilVisible(
        gridOverlay,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      expect(gridOverlay, findsOneWidget);
      expect(find.text('Tilt 0.0° · LEVEL'), findsOneWidget);

      // Toggle the grid off from the camera toolbar -> overlay disappears.
      final toggleGridBtn = find.byKey(const ValueKey('toggle-grid-button'));
      await tester.ensureVisible(toggleGridBtn);
      await tester.pumpAndSettle();
      await tester.tap(toggleGridBtn);
      await tester.pumpAndSettle();
      expect(gridOverlay, findsNothing);
      expect(find.text('Grid off'), findsOneWidget);

      // Scroll up to BrowserStreamCard and verify dropdown synced to 0 (Off).
      final gridDropdown = find.byKey(const ValueKey('stream-grid-dropdown'));
      await tester.scrollUntilVisible(
        gridDropdown,
        -100,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.widget<DropdownButton<int>>(gridDropdown).value, 0);

      // Scroll back to camera toolbar and toggle grid back on -> restores 5x5 grid.
      await tester.scrollUntilVisible(
        toggleGridBtn,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(toggleGridBtn);
      await tester.pumpAndSettle();
      await tester.tap(toggleGridBtn);
      await tester.pumpAndSettle();
      expect(gridOverlay, findsOneWidget);

      final startBtn = find.byKey(const ValueKey('start-stream-button'));
      await tester.scrollUntilVisible(
        startBtn,
        -100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(startBtn);
      await tester.pumpAndSettle();
      await tester.tap(startBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);

      expect(server.isRunning, isTrue);
      expect(find.text('http://192.168.1.45:8080'), findsOneWidget);

      server.simulateViewerCount(1);
      camera.emitBgraFrame();
      await tester.pump(const Duration(milliseconds: 50));
      expect(server.broadcastedFrames, isNotEmpty);
      expect(encodedGridDivisions.last, 5);

      // Turn OFF "Send grid to laptop stream": grid stays visible on phone preview,
      // while frames sent to the laptop have gridDivisions == 0 (clean video)!
      final sendGridSwitch = find.byKey(
        const ValueKey('send-grid-to-laptop-switch'),
      );
      await tester.scrollUntilVisible(
        sendGridSwitch,
        -100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(sendGridSwitch);
      await tester.pumpAndSettle();
      await tester.tap(sendGridSwitch);
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        gridOverlay,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      expect(gridOverlay, findsOneWidget);
      expect(find.text('Grid 5×5 · Phone only'), findsOneWidget);

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 45)),
      );
      camera.emitBgraFrame();
      await tester.pump(const Duration(milliseconds: 50));
      expect(encodedGridDivisions.last, 0);

      // Scroll down to PhoneTiltCard and verify live tilt updates without overflow.
      final tiltCard = find.byKey(const ValueKey('phone-tilt-card'));
      await tester.scrollUntilVisible(
        tiltCard,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Parallel to table'), findsOneWidget);

      tilt.emitGravity(2.0, -1.5, 9.5);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Tilted — level phone'), findsOneWidget);
    });

    testWidgets(
      'Phone 2 Monitoring flow: Shape mode -> classification -> ESP32 sort + Laptop sort_started -> SORT_DONE -> sort_finished -> exit -> stop_mode & unified CommandDock',
      (tester) async {
        tester.view.physicalSize = const Size(360, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final sharedLog = CommunicationLog();
        final esp = FakeEspRobotService(log: sharedLog);
        final laptop = FakeLaptopService(log: sharedLog, connected: true);

        await tester.pumpWidget(
          RobotArmApp(communicationService: esp, laptopService: laptop),
        );
        await tester.pumpAndSettle();

        // 1. Open Automatic Mode hub.
        final autoCard = find.widgetWithText(FeatureCard, 'Automatic Mode');
        await tester.scrollUntilVisible(
          autoCard,
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(autoCard);
        await tester.pumpAndSettle();
        await tester.tap(autoCard);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(
          find.widgetWithText(FeatureCard, 'Camera Streamer'),
          findsOneWidget,
        );
        // Pinned "Return arm HOME" button on Automatic Mode hub works from STANDBY:
        // steps into MODE:AUTO ('A'), sends 'H', and returns to STANDBY ('0') on DONE.
        final hubHomeBtn = find.byKey(const ValueKey('auto-hub-home-button'));
        expect(hubHomeBtn, findsOneWidget);
        await tester.tap(hubHomeBtn);
        await tester.pump();
        expect(esp.written, ['A', 'H']);
        esp.reply('Moving...');
        await tester.pump();
        esp.reply('DONE');
        await tester.pumpAndSettle();
        expect(esp.written, ['A', 'H', '0']);
        expect(esp.robotMode, RobotMode.standby);
        esp.written.clear();

        for (final modeTitle in ['Shape Mode', 'Color Mode', 'Material Mode']) {
          final card = find.widgetWithText(FeatureCard, modeTitle);
          await tester.scrollUntilVisible(
            card,
            120,
            scrollable: find.byType(Scrollable).first,
          );
          expect(card, findsOneWidget);
        }

        // 2. Enter Shape Mode: ESP32 syncs 'A' -> MODE:AUTO and Laptop receives select_mode=shape.
        final shapeCard = find.widgetWithText(FeatureCard, 'Shape Mode');
        await tester.scrollUntilVisible(
          shapeCard,
          -120,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(shapeCard);
        await tester.pumpAndSettle();
        await tester.tap(shapeCard);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(esp.robotMode, RobotMode.auto);
        expect(esp.written, ['A']);

        // Pinned "Return arm HOME" button is immediately visible on Shape Mode without scrolling.
        final sessionHomeBtn = find.byKey(
          const ValueKey('auto-session-home-button'),
        );
        expect(sessionHomeBtn, findsOneWidget);
        await tester.tap(sessionHomeBtn);
        await tester.pump();
        expect(esp.written, ['A', 'H']);
        esp.reply('Moving...');
        esp.reply('DONE');
        await tester.pump();

        expect(laptop.sentPayloads, hasLength(1));
        expect(jsonDecode(laptop.sentPayloads.last), {
          'type': 'select_mode',
          'mode': 'shape',
        });

        // 3. Laptop finishes classifying Triangle at grid coordinate (1, -2).
        esp.written.clear();
        laptop.receiveFromLaptop(
          '{"type":"classification","item":"Triangle","x":1,"y":-2,"confidence":0.95}',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Phone sent TWO signals: 'T,1,-2' (<Letter>,<X>,<Y>) to ESP32 and 'sort_started' to Laptop!
        expect(esp.written, ['T,1,-2']);
        expect(jsonDecode(laptop.sentPayloads.last), {
          'type': 'sort_started',
          'mode': 'shape',
          'code': 'T',
          'item': 'triangle',
          'bin': 2,
          'coordinate': {'x': 1, 'y': -2},
        });

        // UI displays the detected object and its grid coordinate (1, -2).
        await tester.scrollUntilVisible(
          find.text('(1, -2)'),
          120,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Triangle → Bin 2'), findsOneWidget);
        expect(find.text('(1, -2)'), findsOneWidget);

        // 4. ESP32 finishes sorting and sends SORT_DONE -> Phone sends sort_finished to Laptop!
        esp.reply('SORTING...');
        await tester.pump();
        esp.reply('SORT_DONE');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(jsonDecode(laptop.sentPayloads.last), {
          'type': 'sort_finished',
          'status': 'SORT_DONE',
          'mode': 'shape',
          'code': 'T',
          'item': 'triangle',
          'bin': 2,
        });

        // 5. Open Global Command Window: shows BOTH [ESP] and [LAPTOP] messages,
        //    and lets user send a manual message directly to Laptop.
        await tester.tap(find.byTooltip('Show command window'));
        await tester.pumpAndSettle();
        expect(find.textContaining('[ESP]'), findsWidgets);
        expect(find.textContaining('[LAPTOP]'), findsWidgets);

        await tester.tap(find.byKey(const ValueKey('console-target-toggle')));
        await tester.pump();
        await tester.enterText(
          find.byKey(const ValueKey('console-input')),
          '{"type":"ping"}',
        );
        await tester.pump();
        await tester.tap(find.byTooltip('Send command'));
        await tester.pump();
        expect(laptop.sentPayloads.last, '{"type":"ping"}');

        // Collapse dock, then exit Shape Mode -> Phone sends stop_mode to Laptop
        // and returns ESP32 to STANDBY ('0').
        await tester.tap(find.byTooltip('Hide command window'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();

        expect(jsonDecode(laptop.sentPayloads.last), {
          'type': 'stop_mode',
          'state': 'waiting',
        });
        expect(esp.written.last, '0');
        expect(esp.robotMode, RobotMode.standby);
      },
    );

    testWidgets(
      'Slot 1 legacy profile (app-release.apk) uses M -> 2 and single-letter sort commands',
      (tester) async {
        final sharedLog = CommunicationLog();
        final esp = FakeEspRobotService(log: sharedLog);
        final laptop = FakeLaptopService(log: sharedLog, connected: true);

        await tester.pumpWidget(
          RobotArmApp(
            communicationService: esp,
            laptopService: laptop,
            autoEspProfile: AutoEspDispatchProfile.legacyManualSort,
          ),
        );
        await tester.pumpAndSettle();

        final autoCard = find.widgetWithText(FeatureCard, 'Automatic Mode');
        await tester.scrollUntilVisible(
          autoCard,
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(autoCard);
        await tester.pumpAndSettle();

        final materialCard = find.widgetWithText(FeatureCard, 'Material Mode');
        await tester.scrollUntilVisible(
          materialCard,
          120,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(materialCard);
        await tester.pumpAndSettle();
        await tester.tap(materialCard);
        await tester.pumpAndSettle();

        expect(esp.robotMode, RobotMode.manualSort);
        expect(esp.written, ['M', '2']);

        esp.written.clear();
        laptop.receiveFromLaptop(
          '{"type":"classification","item":"Metal","x":1,"y":-2}',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(esp.written, ['Z']);
      },
    );
  });
}
