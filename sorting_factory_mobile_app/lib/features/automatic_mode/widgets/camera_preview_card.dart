import 'package:flutter/material.dart';

import '../encoding/grid_overlay.dart';
import '../services/camera_feed_source.dart';
import '../services/tilt_sensor_service.dart';

/// Displays the live camera viewfinder with the optional square coordinate grid
/// + red center square overlay, live tilt-angle pill, streaming status badge,
/// and quick controls for grid toggle, torch lighting, 90° mount rotation and
/// lens switching.
class CameraPreviewCard extends StatelessWidget {
  const CameraPreviewCard({
    super.key,
    required this.camera,
    required this.isStreaming,
    required this.extraRotationDegrees,
    required this.gridDivisions,
    this.sendGridToLaptop = true,
    required this.onRetry,
    required this.onRotate,
    this.onToggleGrid,
    this.tiltSensor,
    this.tiltReading,
  });

  final CameraFeedSource camera;
  final bool isStreaming;
  final int extraRotationDegrees;
  final int gridDivisions;
  final bool sendGridToLaptop;
  final VoidCallback onRetry;
  final VoidCallback onRotate;
  final VoidCallback? onToggleGrid;
  final TiltSensorService? tiltSensor;
  final TiltReading? tiltReading;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 16 / 10,
              child: ColoredBox(
                color: Colors.black,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _ViewportBody(
                      camera: camera,
                      extraRotationDegrees: extraRotationDegrees,
                      gridDivisions: gridDivisions,
                      onRetry: onRetry,
                    ),
                    Positioned(
                      top: 12,
                      left: 12,
                      right: 12,
                      child: _OverlayHeader(
                        isInitialized: camera.isInitialized,
                        isStreaming: isStreaming,
                        cameraLabel: camera.activeCameraLabel,
                        extraRotationDegrees: extraRotationDegrees,
                        gridDivisions: gridDivisions,
                        sendGridToLaptop: sendGridToLaptop,
                        tiltSensor: tiltSensor,
                        tiltReading: tiltReading,
                      ),
                    ),
                    if (camera.isInitialized)
                      Positioned(
                        bottom: 10,
                        right: 10,
                        child: _CameraToolbar(
                          camera: camera,
                          isGridEnabled: gridDivisions > 0,
                          onToggleGrid: onToggleGrid,
                          onRotate: onRotate,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ViewportBody extends StatelessWidget {
  const _ViewportBody({
    required this.camera,
    required this.extraRotationDegrees,
    required this.gridDivisions,
    required this.onRetry,
  });

  final CameraFeedSource camera;
  final int extraRotationDegrees;
  final int gridDivisions;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    if (camera.isInitializing) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: Colors.white),
            SizedBox(height: 12),
            Text(
              'Initializing camera…',
              style: TextStyle(color: Colors.white70),
            ),
          ],
        ),
      );
    }

    if (!camera.isInitialized) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.videocam_off_rounded,
                size: 42,
                color: Colors.white70,
              ),
              const SizedBox(height: 10),
              Text(
                camera.errorMessage ?? 'Camera preview is not ready.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
              const SizedBox(height: 14),
              FilledButton.tonalIcon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Retry camera'),
              ),
            ],
          ),
        ),
      );
    }

    final quarterTurns = (extraRotationDegrees ~/ 90) % 4;
    return Stack(
      fit: StackFit.expand,
      children: [
        Center(
          child: RotatedBox(
            quarterTurns: quarterTurns,
            child: camera.buildPreview(context),
          ),
        ),
        if (gridDivisions > 0)
          IgnorePointer(
            child: CustomPaint(
              key: const ValueKey('camera-grid-overlay'),
              painter: _PreviewGridPainter(divisions: gridDivisions),
            ),
          ),
      ],
    );
  }
}

class _PreviewGridPainter extends CustomPainter {
  const _PreviewGridPainter({required this.divisions});

  final int divisions;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width.round();
    final h = size.height.round();
    if (w < 8 || h < 8 || divisions <= 0) return;

    final layout = CameraGridLayout.compute(
      width: w,
      height: h,
      divisions: divisions,
    );

    final gridPaint = Paint()
      ..color = const Color(0xCCFFFFFF)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    for (final x in layout.verticalLines) {
      final dx = x.toDouble();
      canvas.drawLine(Offset(dx, 0), Offset(dx, size.height), gridPaint);
    }
    for (final y in layout.horizontalLines) {
      final dy = y.toDouble();
      canvas.drawLine(Offset(0, dy), Offset(size.width, dy), gridPaint);
    }

    final redPaint = Paint()
      ..color = const Color(0xFFFF1818)
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke;

    canvas.drawRect(
      Rect.fromLTRB(
        layout.centerLeft.toDouble(),
        layout.centerTop.toDouble(),
        layout.centerRight.toDouble(),
        layout.centerBottom.toDouble(),
      ),
      redPaint,
    );
  }

  @override
  bool shouldRepaint(_PreviewGridPainter oldDelegate) =>
      oldDelegate.divisions != divisions;
}

class _OverlayHeader extends StatelessWidget {
  const _OverlayHeader({
    required this.isInitialized,
    required this.isStreaming,
    required this.cameraLabel,
    required this.extraRotationDegrees,
    required this.gridDivisions,
    required this.sendGridToLaptop,
    this.tiltSensor,
    this.tiltReading,
  });

  final bool isInitialized;
  final bool isStreaming;
  final String? cameraLabel;
  final int extraRotationDegrees;
  final int gridDivisions;
  final bool sendGridToLaptop;
  final TiltSensorService? tiltSensor;
  final TiltReading? tiltReading;

  @override
  Widget build(BuildContext context) {
    final badgeColor = isStreaming
        ? const Color(0xFFD32F2F)
        : (isInitialized ? Colors.black54 : Colors.white24);
    final badgeText = isStreaming
        ? 'LIVE BROWSER URL'
        : (isInitialized ? 'PREVIEW READY' : 'CAMERA OFFLINE');

    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        _OverlayPill(
          background: badgeColor,
          leading: Icon(
            Icons.circle,
            size: 8,
            color: isStreaming ? Colors.white : Colors.greenAccent,
          ),
          label: badgeText,
        ),
        if (cameraLabel != null)
          _OverlayPill(background: Colors.black54, label: cameraLabel!),
        _OverlayPill(
          background: Colors.black54,
          label: gridDivisions <= 0
              ? 'Grid off'
              : (sendGridToLaptop
                    ? 'Grid $gridDivisions×$gridDivisions · (0,0) Red'
                    : 'Grid $gridDivisions×$gridDivisions · Phone only'),
        ),
        if (tiltSensor != null)
          ListenableBuilder(
            listenable: tiltSensor!,
            builder: (context, _) {
              final live = tiltSensor!.reading;
              if (live == null) return const SizedBox.shrink();
              return _TiltPill(reading: live);
            },
          )
        else if (tiltReading != null)
          _TiltPill(reading: tiltReading!),
        if (extraRotationDegrees != 0)
          _OverlayPill(
            background: Colors.black54,
            label: '+$extraRotationDegrees°',
          ),
      ],
    );
  }
}

class _TiltPill extends StatelessWidget {
  const _TiltPill({required this.reading});

  final TiltReading reading;

  @override
  Widget build(BuildContext context) {
    return _OverlayPill(
      background: switch (reading.status) {
        TiltAlignmentStatus.parallel => const Color(0xCC1B5E20),
        TiltAlignmentStatus.nearlyParallel => const Color(0xCCE65100),
        TiltAlignmentStatus.tilted => const Color(0xCCB71C1C),
      },
      label: reading.isParallel
          ? 'Tilt ${reading.formattedTilt} · LEVEL'
          : 'Tilt ${reading.formattedTilt}',
    );
  }
}

class _OverlayPill extends StatelessWidget {
  const _OverlayPill({
    required this.background,
    required this.label,
    this.leading,
  });

  final Color background;
  final String label;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: 6)],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CameraToolbar extends StatelessWidget {
  const _CameraToolbar({
    required this.camera,
    required this.isGridEnabled,
    required this.onRotate,
    this.onToggleGrid,
  });

  final CameraFeedSource camera;
  final bool isGridEnabled;
  final VoidCallback onRotate;
  final VoidCallback? onToggleGrid;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onToggleGrid != null)
            IconButton(
              key: const ValueKey('toggle-grid-button'),
              visualDensity: VisualDensity.compact,
              tooltip: isGridEnabled ? 'Disable grid' : 'Enable grid',
              onPressed: onToggleGrid,
              icon: Icon(
                isGridEnabled ? Icons.grid_on_rounded : Icons.grid_off_rounded,
                color: isGridEnabled ? Colors.white : Colors.white54,
              ),
            ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: camera.isTorchOn ? 'Turn torch off' : 'Turn torch on',
            onPressed: camera.toggleTorch,
            icon: Icon(
              camera.isTorchOn
                  ? Icons.flashlight_on_rounded
                  : Icons.flashlight_off_rounded,
              color: camera.isTorchOn ? Colors.amberAccent : Colors.white,
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Rotate stream 90°',
            onPressed: onRotate,
            icon: const Icon(
              Icons.rotate_90_degrees_cw_rounded,
              color: Colors.white,
            ),
          ),
          if (camera.canSwitchCamera)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Switch camera',
              onPressed: camera.switchCamera,
              icon: const Icon(
                Icons.cameraswitch_rounded,
                color: Colors.white,
              ),
            ),
        ],
      ),
    );
  }
}
