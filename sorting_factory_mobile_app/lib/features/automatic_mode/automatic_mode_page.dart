import 'package:flutter/material.dart';

import '../../shared/widgets/page_body.dart';

/// Placeholder for the future AI sorting mode.
///
/// The firmware has no automatic mode yet (`A` is only mentioned as
/// "Auto later"), so this page intentionally sends nothing to the ESP32.
class AutomaticModePage extends StatelessWidget {
  const AutomaticModePage({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return PageBody(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.auto_awesome_rounded,
                      size: 48,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'AI sorting is coming soon',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'In the future a camera and an AI model will recognise '
                    'the color, shape or material of each object and sort it '
                    'into the right bin automatically.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 20),
                  const FilledButton(
                    onPressed: null,
                    child: Text('Start automatic sorting'),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'This mode does not send any command to the robot yet.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.outline,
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
