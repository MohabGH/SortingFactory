import 'dart:async';

import 'package:flutter/material.dart';

import '../../shared/widgets/page_body.dart';
import '../../shared/widgets/robot_status_banner.dart';
import '../../shared/widgets/section_header.dart';
import 'automatic_mode_controller.dart';
import 'models/stream_config.dart';
import 'services/camera_feed_source.dart';
import 'services/camera_http_stream_server.dart';
import 'services/tilt_sensor_service.dart';
import 'widgets/browser_stream_card.dart';
import 'widgets/camera_preview_card.dart';
import 'widgets/phone_tilt_card.dart';
import 'widgets/stream_telemetry_card.dart';

/// Phone 1 (Camera Streamer): captures live video (with an optional uniform
/// square grid + red middle reference square `(0, 0)`), displays the phone's
/// tilt angle relative to the table, and serves the video over an HTTP
/// browser / MJPEG URL for the AI Laptop.
class AutoCameraStreamPage extends StatefulWidget {
  const AutoCameraStreamPage({
    super.key,
    this.cameraSource,
    this.tiltSensor,
    this.serverFactory,
    this.frameEncoder,
  });

  final CameraFeedSource? cameraSource;
  final TiltSensorService? tiltSensor;
  final CameraHttpStreamServerFactory? serverFactory;
  final FrameEncoderCallback? frameEncoder;

  @override
  State<AutoCameraStreamPage> createState() => _AutoCameraStreamPageState();
}

class _AutoCameraStreamPageState extends State<AutoCameraStreamPage>
    with WidgetsBindingObserver {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _portController = TextEditingController(
    text: '${StreamServerConfig.defaultPort}',
  );

  late final AutomaticModeController _controller = AutomaticModeController(
    cameraSource: widget.cameraSource,
    tiltSensor: widget.tiltSensor,
    serverFactory: widget.serverFactory,
    frameEncoder: widget.frameEncoder,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_controller.initializeCamera());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      unawaited(_controller.handleAppPaused());
    } else if (state == AppLifecycleState.resumed) {
      unawaited(_controller.handleAppResumed());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    _portController.dispose();
    super.dispose();
  }

  void _startServer() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    FocusScope.of(context).unfocus();

    final serverConfig = StreamServerConfig(
      port:
          int.tryParse(_portController.text.trim()) ??
          StreamServerConfig.defaultPort,
      quality: _controller.config.quality,
      maxFps: _controller.config.maxFps,
      gridDivisions: _controller.config.gridDivisions,
      sendGridToLaptop: _controller.config.sendGridToLaptop,
    );
    unawaited(_controller.startServer(serverConfig));
  }

  void _stopServer() {
    unawaited(
      _controller.stopServer(reason: 'Stopped Wi-Fi browser stream server.'),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final config = _controller.config;
        return PageBody(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              _ServerStatusBanner(controller: _controller),
              const SectionHeader('Browser stream URL'),
              BrowserStreamCard(
                formKey: _formKey,
                portController: _portController,
                quality: config.quality,
                maxFps: config.maxFps,
                gridDivisions: config.gridDivisions,
                sendGridToLaptop: config.sendGridToLaptop,
                serverState: _controller.serverState,
                browserUrl: _controller.browserUrl,
                mjpegStreamUrl: _controller.mjpegStreamUrl,
                activeViewers: _controller.stats.activeViewers,
                onQualityChanged: (q) => unawaited(_controller.updateQuality(q)),
                onMaxFpsChanged: _controller.updateMaxFps,
                onGridDivisionsChanged: _controller.updateGridDivisions,
                onSendGridToLaptopChanged: _controller.updateSendGridToLaptop,
                onStartPressed: _startServer,
                onStopPressed: _stopServer,
              ),
              const SectionHeader('Calibrated camera preview'),
              CameraPreviewCard(
                camera: _controller.camera,
                isStreaming: _controller.isRunning,
                extraRotationDegrees: _controller.extraRotationDegrees,
                gridDivisions: config.gridDivisions,
                sendGridToLaptop: config.sendGridToLaptop,
                tiltSensor: _controller.tilt,
                onRetry: () => unawaited(_controller.initializeCamera()),
                onRotate: _controller.rotateQuarterTurn,
                onToggleGrid: _controller.toggleGrid,
              ),
              const SectionHeader('Table alignment (phone tilt angle)'),
              RepaintBoundary(
                child: ListenableBuilder(
                  listenable: _controller.tilt,
                  builder: (context, _) => PhoneTiltCard(
                    reading: _controller.tilt.reading,
                    isAvailable: _controller.tilt.isAvailable,
                  ),
                ),
              ),
              const SectionHeader('Stream telemetry'),
              RepaintBoundary(
                child: StreamTelemetryCard(
                  stats: _controller.stats,
                  isRunning: _controller.isRunning,
                ),
              ),
              const SectionHeader('How to connect'),
              const BrowserStreamGuideCard(),
            ],
          ),
        );
      },
    );
  }
}

class _ServerStatusBanner extends StatelessWidget {
  const _ServerStatusBanner({required this.controller});

  final AutomaticModeController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return switch (controller.serverState) {
      StreamServerState.running => BannerCard(
        color: scheme.primaryContainer,
        foreground: scheme.onPrimaryContainer,
        icon: Icons.sensors_rounded,
        message:
            controller.statusMessage ??
            'Grid-calibrated camera stream ready at ${controller.browserUrl ?? ''}.',
      ),
      StreamServerState.starting => BannerCard(
        color: scheme.tertiaryContainer,
        foreground: scheme.onTertiaryContainer,
        icon: Icons.wifi_find_rounded,
        busy: true,
        message: controller.statusMessage ?? 'Starting Wi-Fi stream server…',
      ),
      StreamServerState.error => BannerCard(
        color: scheme.errorContainer,
        foreground: scheme.onErrorContainer,
        icon: Icons.wifi_off_rounded,
        message:
            controller.statusMessage ??
            'Could not start the Wi-Fi browser stream server.',
      ),
      StreamServerState.stopped => BannerCard(
        color: scheme.secondaryContainer,
        foreground: scheme.onSecondaryContainer,
        icon: Icons.videocam_rounded,
        message:
            controller.statusMessage ??
            (controller.config.isGridEnabled
                ? 'Level the phone parallel to the table, align the red middle '
                      'square over the pick platform, and start the stream URL.'
                : 'Level the phone parallel to the table (grid disabled) and '
                      'start the browser stream URL for the AI laptop.'),
      ),
    };
  }
}
