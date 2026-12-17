import 'package:flutter/material.dart';

import '../models/stream_config.dart';

/// Displays live HTTP stream server telemetry (connected viewers, FPS,
/// throughput, frame count and resolution).
class StreamTelemetryCard extends StatelessWidget {
  const StreamTelemetryCard({
    super.key,
    required this.stats,
    required this.isRunning,
  });

  final StreamStats stats;
  final bool isRunning;

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: _MetricTile(
                    icon: Icons.devices_rounded,
                    label: 'Viewers',
                    value: '${stats.activeViewers}',
                    subtitle: isRunning ? 'Browser / AI clients' : 'Offline',
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _MetricTile(
                    icon: Icons.speed_rounded,
                    label: 'Live FPS',
                    value: isRunning
                        ? stats.currentFps.toStringAsFixed(1)
                        : '0.0',
                    subtitle: isRunning
                        ? '${stats.kilobytesPerSecond.toStringAsFixed(1)} KB/s'
                        : '0.0 KB/s',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _MetricTile(
                    icon: Icons.burst_mode_rounded,
                    label: 'Frames served',
                    value: '${stats.framesSent}',
                    subtitle: stats.framesDropped > 0
                        ? '${stats.framesDropped} skipped'
                        : 'Total ${_formatBytes(stats.bytesSent)}',
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _MetricTile(
                    icon: Icons.aspect_ratio_rounded,
                    label: 'Frame size',
                    value: stats.resolutionLabel,
                    subtitle: stats.lastFrameBytes > 0
                        ? '${_formatBytes(stats.lastFrameBytes)} / frame'
                        : 'MJPEG stream',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.icon,
    required this.label,
    required this.value,
    this.subtitle,
  });

  final IconData icon;
  final String label;
  final String value;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(icon, size: 22, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Expandable guide showing how to open the camera stream URL in a browser or
/// consume it directly in Python / OpenCV for AI object classification.
class BrowserStreamGuideCard extends StatelessWidget {
  const BrowserStreamGuideCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace');

    Widget row(String title, String detail) => ListTile(
      dense: true,
      title: Text(title),
      subtitle: SelectableText(detail, style: mono),
    );

    return Card(
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        leading: const Icon(Icons.integration_instructions_outlined),
        title: const Text('Browser & Python AI URL guide'),
        subtitle: const Text('View in any browser or read in OpenCV'),
        children: [
          row(
            '1. View in any browser',
            'Connect your phone and PC/laptop to the same Wi-Fi network, tap '
                '"Start browser stream URL", and open http://<phone-ip>:8080 '
                'in Chrome, Edge, Firefox or Safari.',
          ),
          row(
            '2. Read in Python / OpenCV AI',
            'cap = cv2.VideoCapture("http://<phone-ip>:8080/stream")\n'
                'ok, frame = cap.read()',
          ),
          row(
            '3. Single JPEG snapshot',
            'GET http://<phone-ip>:8080/snapshot.jpg',
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
