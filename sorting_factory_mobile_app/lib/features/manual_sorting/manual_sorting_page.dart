import 'package:flutter/material.dart';

import '../../core/communication/communication_scope.dart';
import '../../core/communication/connection_status.dart';
import '../../core/communication/robot_command.dart';
import '../../core/communication/robot_mode_synchronizer.dart';
import '../../core/robot/sort_item.dart';
import '../../shared/robot_actions.dart';
import '../../shared/widgets/emergency_stop_bar.dart';
import '../../shared/widgets/page_body.dart';
import '../../shared/widgets/robot_status_banner.dart';
import '../../shared/widgets/section_header.dart';

/// Manual Sorting (firmware sub-mode `2`): a 3×3 grid of colors, shapes and
/// materials. Each tile sends its letter, which makes the arm grab the object
/// on the pick platform and drop it into the bin of that column.
class ManualSortingPage extends StatefulWidget {
  const ManualSortingPage({super.key});

  @override
  State<ManualSortingPage> createState() => _ManualSortingPageState();
}

class _ManualSortingPageState extends State<ManualSortingPage> {
  /// Tile whose sorting cycle is running (for the progress indicator).
  SortItem? _active;

  Future<void> _sort(SortItem item) async {
    final sent = await sendRobotCommand(
      context,
      SortCommand(item),
      requiredMode: RobotMode.manualSort,
    );
    if (sent && mounted) setState(() => _active = item);
  }

  Future<void> _home() async {
    final sent = await sendRobotCommand(
      context,
      const HomeCommand(),
      requiredMode: RobotMode.manualSort,
    );
    if (sent && mounted) setState(() => _active = null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final service = CommunicationScope.of(context);
    final ready = RobotModeScope.of(context).isReady(RobotMode.manualSort);
    final active =
        (service.activity == RobotActivity.awaitingResponse ||
            service.activity == RobotActivity.sorting ||
            service.activity == RobotActivity.emergency)
        ? _active
        : null;

    return Column(
      children: [
        const EmergencyStopBar(),
        Expanded(
          child: PageBody(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                const RobotStatusBanner(
                  requiredMode: RobotMode.manualSort,
                  readyMessage:
                      'Place an object on the pick platform, then tap '
                      'what it is to sort it into its bin.',
                ),
                const SectionHeader('Sort by'),
                Row(
                  children: [
                    for (var bin = 1; bin <= 3; bin++)
                      Expanded(
                        child: Center(
                          child: Text(
                            'BIN $bin',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final category in SortCategory.values) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 8, 4, 6),
                    child: Text(
                      category.label,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      for (final (index, item) in SortItem.of(
                        category,
                      ).indexed) ...[
                        if (index > 0) const SizedBox(width: 10),
                        Expanded(
                          child: _SortTile(
                            item: item,
                            enabled: ready,
                            running: active == item,
                            onTap: () => _sort(item),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                ],
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: _home,
                  icon: const Icon(Icons.home_rounded),
                  label: const Text('Return arm HOME'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _SortTile extends StatelessWidget {
  const _SortTile({
    required this.item,
    required this.enabled,
    required this.running,
    required this.onTap,
  });

  final SortItem item;
  final bool enabled;
  final bool running;
  final VoidCallback onTap;

  static const _colorSwatches = {
    SortItem.red: Color(0xFFE53935),
    SortItem.blue: Color(0xFF1E88E5),
    SortItem.green: Color(0xFF43A047),
  };

  static const _icons = {
    SortItem.square: Icons.square_rounded,
    SortItem.triangle: Icons.change_history_rounded,
    SortItem.circle: Icons.circle,
    SortItem.paper: Icons.description_rounded,
    SortItem.plastic: Icons.local_drink_rounded,
    SortItem.glass: Icons.wine_bar_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final swatch = _colorSwatches[item];
    final accent = swatch ?? scheme.primary;

    final visual = swatch != null
        ? Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: swatch, shape: BoxShape.circle),
          )
        : Icon(_icons[item], size: 36, color: accent);

    return Semantics(
      button: true,
      enabled: enabled,
      label: 'Sort ${item.label} into bin ${item.bin}',
      child: Opacity(
        opacity: enabled || running ? 1 : 0.45,
        child: Card(
          color: running
              ? accent.withValues(alpha: 0.18)
              : scheme.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(
              color: running ? accent : Colors.transparent,
              width: 2,
            ),
          ),
          child: InkWell(
            onTap: enabled ? onTap : null,
            child: AspectRatio(
              aspectRatio: 1,
              child: Stack(
                children: [
                  Positioned(
                    top: 8,
                    right: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surface.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        item.code,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (running)
                          SizedBox.square(
                            dimension: 36,
                            child: CircularProgressIndicator(
                              strokeWidth: 3,
                              color: accent,
                            ),
                          )
                        else
                          visual,
                        const SizedBox(height: 8),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            item.label.toUpperCase(),
                            style: theme.textTheme.labelLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
