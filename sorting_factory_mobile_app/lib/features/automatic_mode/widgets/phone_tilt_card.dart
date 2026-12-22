import 'package:flutter/material.dart';

import '../services/tilt_sensor_service.dart';

/// Live spirit-level & tilt-angle card in Camera Mode used to verify that the
/// phone is mounted parallel (`0.0°`) to the sorting table.
class PhoneTiltCard extends StatelessWidget {
  const PhoneTiltCard({
    super.key,
    required this.reading,
    required this.isAvailable,
  });

  final TiltReading? reading;
  final bool isAvailable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (!isAvailable) {
      return Card(
        key: const ValueKey('phone-tilt-card'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(Icons.sensors_off_rounded, color: scheme.outline),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Tilt sensor unavailable on this device.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final current = reading;
    if (current == null) {
      return Card(
        key: const ValueKey('phone-tilt-card'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(Icons.screen_rotation_alt_rounded, color: scheme.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Reading phone tilt sensor…',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final accent = _accentFor(current.status, scheme);

    return Card(
      key: const ValueKey('phone-tilt-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                SizedBox.square(
                  dimension: 62,
                  child: CustomPaint(
                    key: const ValueKey('tilt-bubble-gauge'),
                    painter: _SpiritBubblePainter(
                      reading: current,
                      accent: accent,
                      ringColor: scheme.outlineVariant,
                      surfaceColor: scheme.surfaceContainerHighest,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            current.formattedTilt,
                            key: const ValueKey('phone-tilt-angle-text'),
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w800,
                              color: accent,
                            ),
                          ),
                          _AlignmentBadge(
                            label: current.status.label,
                            color: accent,
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Tilt from table plane (target 0.0°–${TiltReading.parallelThresholdDeg.toStringAsFixed(0)}.0°)',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _AxisTiltPill(
                    label: 'Roll (left / right)',
                    value: current.formattedRoll,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _AxisTiltPill(
                    label: 'Pitch (front / back)',
                    value: current.formattedPitch,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static Color _accentFor(TiltAlignmentStatus status, ColorScheme scheme) {
    return switch (status) {
      TiltAlignmentStatus.parallel => const Color(0xFF2E7D32),
      TiltAlignmentStatus.nearlyParallel => const Color(0xFFEF6C00),
      TiltAlignmentStatus.tilted => scheme.error,
    };
  }
}

class _AlignmentBadge extends StatelessWidget {
  const _AlignmentBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _AxisTiltPill extends StatelessWidget {
  const _AxisTiltPill({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontSize: 10,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontFamily: 'monospace',
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _SpiritBubblePainter extends CustomPainter {
  const _SpiritBubblePainter({
    required this.reading,
    required this.accent,
    required this.ringColor,
    required this.surfaceColor,
  });

  final TiltReading reading;
  final Color accent;
  final Color ringColor;
  final Color surfaceColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outerRadius = (size.shortestSide / 2) - 2;
    if (outerRadius <= 6) return;

    final fillPaint = Paint()
      ..color = surfaceColor
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, outerRadius, fillPaint);

    final guidePaint = Paint()
      ..color = ringColor
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    // Crosshairs
    canvas.drawLine(
      Offset(center.dx - outerRadius, center.dy),
      Offset(center.dx + outerRadius, center.dy),
      guidePaint,
    );
    canvas.drawLine(
      Offset(center.dx, center.dy - outerRadius),
      Offset(center.dx, center.dy + outerRadius),
      guidePaint,
    );

    // Outer boundary & 5° middle ring
    canvas.drawCircle(center, outerRadius, guidePaint);
    final midFrac =
        TiltReading.nearlyParallelThresholdDeg / TiltReading.bubbleFullScaleDeg;
    canvas.drawCircle(center, outerRadius * midFrac, guidePaint);

    // Inner 2° parallel target bullseye ring
    final innerFrac =
        TiltReading.parallelThresholdDeg / TiltReading.bubbleFullScaleDeg;
    final targetRingPaint = Paint()
      ..color = accent.withValues(alpha: 0.75)
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    canvas.drawCircle(
      center,
      (outerRadius * innerFrac).clamp(5.0, outerRadius),
      targetRingPaint,
    );

    // Spirit bubble dot
    final maxBubbleTravel = outerRadius - 6.0;
    final bubbleOffset = Offset(
      center.dx + reading.bubbleX * maxBubbleTravel,
      center.dy - reading.bubbleY * maxBubbleTravel,
    );
    final bubblePaint = Paint()
      ..color = accent
      ..style = PaintingStyle.fill;
    canvas.drawCircle(bubbleOffset, 5.5, bubblePaint);
  }

  @override
  bool shouldRepaint(_SpiritBubblePainter oldDelegate) =>
      oldDelegate.reading.bubbleX != reading.bubbleX ||
      oldDelegate.reading.bubbleY != reading.bubbleY ||
      oldDelegate.accent != accent;
}
