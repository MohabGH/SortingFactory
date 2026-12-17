import 'package:flutter/material.dart';

import '../services/camera_feed_source.dart';

/// Displays the live camera viewfinder with streaming status badge and quick
/// controls for torch lighting, 90° mount rotation and lens switching.
class CameraPreviewCard extends StatelessWidget {
  const CameraPreviewCard({
    super.key,
    required this.camera,
    required this.isStreaming,
    required this.extraRotationDegrees,
    required this.onRetry,
    required this.onRotate,
  });

  final CameraFeedSource camera;
  final bool isStreaming;
  final int extraRotationDegrees;
  final VoidCallback onRetry;
  final VoidCallback onRotate;

  @override
  Widget build(BuildContext context) {
    return Card(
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
                    ),
                  ),
                  if (camera.isInitialized)
                    Positioned(
                      bottom: 10,
                      right: 10,
                      child: _CameraToolbar(
                        camera: camera,
                        onRotate: onRotate,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ViewportBody extends StatelessWidget {
  const _ViewportBody({
    required this.camera,
    required this.extraRotationDegrees,
    required this.onRetry,
  });

  final CameraFeedSource camera;
  final int extraRotationDegrees;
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
    return Center(
      child: RotatedBox(
        quarterTurns: quarterTurns,
        child: camera.buildPreview(context),
      ),
    );
  }
}

class _OverlayHeader extends StatelessWidget {
  const _OverlayHeader({
    required this.isInitialized,
    required this.isStreaming,
    required this.cameraLabel,
    required this.extraRotationDegrees,
  });

  final bool isInitialized;
  final bool isStreaming;
  final String? cameraLabel;
  final int extraRotationDegrees;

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
        if (extraRotationDegrees != 0)
          _OverlayPill(
            background: Colors.black54,
            label: '+$extraRotationDegrees°',
          ),
      ],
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
  const _CameraToolbar({required this.camera, required this.onRotate});

  final CameraFeedSource camera;
  final VoidCallback onRotate;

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
          IconButton(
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
            tooltip: 'Rotate stream 90°',
            onPressed: onRotate,
            icon: const Icon(
              Icons.rotate_90_degrees_cw_rounded,
              color: Colors.white,
            ),
          ),
          if (camera.canSwitchCamera)
            IconButton(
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
