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

/// Automatic Mode: captures live video from the device camera and hosts an HTTP
/// live stream URL over Wi-Fi so any browser (and the laptop AI classifier) can
/// view and process the stream directly by URL.
///
/// Intentionally sends no commands to the ESP32 firmware.
class AutomaticModePage extends StatefulWidget {
  const AutomaticModePage({
    super.key,
    this.cameraSource,
    this.serverFactory,
    this.frameEncoder,
  });

  final CameraFeedSource? cameraSource;
  final CameraHttpStreamServerFactory? serverFactory;
  final FrameEncoderCallback? frameEncoder;

  @override
  State<AutomaticModePage> createState() => _AutomaticModePageState();
}

class _AutomaticModePageState extends State<AutomaticModePage>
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
                serverState: _controller.serverState,
                browserUrl: _controller.browserUrl,
                mjpegStreamUrl: _controller.mjpegStreamUrl,
                activeViewers: _controller.stats.activeViewers,
                onQualityChanged: (q) => unawaited(_controller.updateQuality(q)),
                onMaxFpsChanged: _controller.updateMaxFps,
                onStartPressed: _startServer,
                onStopPressed: _stopServer,
              ),
              const SectionHeader('Camera preview'),
              CameraPreviewCard(
                camera: _controller.camera,
                isStreaming: _controller.isRunning,
                extraRotationDegrees: _controller.extraRotationDegrees,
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
            'Live browser stream ready at ${controller.browserUrl ?? ''}.',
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
        icon: Icons.language_rounded,
        message:
            controller.statusMessage ??
            'Start the Wi-Fi stream server to get a URL you can open in any '
                'browser on your laptop (and feed directly into your AI model).',
      ),
    };
  }
}
