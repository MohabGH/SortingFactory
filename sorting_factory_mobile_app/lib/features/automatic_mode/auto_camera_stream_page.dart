import 'dart:async';

import 'package:flutter/material.dart';

import '../../shared/widgets/page_body.dart';
import '../../shared/widgets/robot_status_banner.dart';
import '../../shared/widgets/section_header.dart';
import 'automatic_mode_controller.dart';
import 'models/stream_config.dart';
import 'services/camera_feed_source.dart';
import 'services/camera_http_stream_server.dart';
import 'widgets/browser_stream_card.dart';
import 'widgets/camera_preview_card.dart';
import 'widgets/stream_telemetry_card.dart';

/// Phone 1 (Camera Streamer): captures live video divided into uniform squares
/// with a red middle reference square `(0, 0)` and serves it over an HTTP
/// browser / MJPEG URL so the Laptop AI can classify objects and compute their
/// coordinates.
class AutoCameraStreamPage extends StatefulWidget {
  const AutoCameraStreamPage({
    super.key,
    this.cameraSource,
    this.serverFactory,
    this.frameEncoder,
  });

  final CameraFeedSource? cameraSource;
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
                serverState: _controller.serverState,
                browserUrl: _controller.browserUrl,
                mjpegStreamUrl: _controller.mjpegStreamUrl,
                activeViewers: _controller.stats.activeViewers,
                onQualityChanged: (q) => unawaited(_controller.updateQuality(q)),
                onMaxFpsChanged: _controller.updateMaxFps,
                onGridDivisionsChanged: _controller.updateGridDivisions,
                onStartPressed: _startServer,
                onStopPressed: _stopServer,
              ),
              const SectionHeader('Calibrated camera preview'),
              CameraPreviewCard(
                camera: _controller.camera,
                isStreaming: _controller.isRunning,
                extraRotationDegrees: _controller.extraRotationDegrees,
                gridDivisions: config.gridDivisions,
                onRetry: () => unawaited(_controller.initializeCamera()),
                onRotate: _controller.rotateQuarterTurn,
              ),
              const SectionHeader('Stream telemetry'),
              StreamTelemetryCard(
                stats: _controller.stats,
                isRunning: _controller.isRunning,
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
            'Align the red middle square over the pick platform and start the '
                'browser stream URL for the AI laptop.',
      ),
    };
  }
}
