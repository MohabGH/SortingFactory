import 'package:flutter/material.dart';

import '../../core/communication/robot_command.dart';
import '../../core/laptop/auto_sorting_coordinator.dart';
import '../../core/laptop/laptop_protocol.dart';
import '../../core/laptop/laptop_scope.dart';
import '../../core/navigation/app_page_id.dart';
import '../../core/navigation/navigation_scope.dart';
import '../../shared/robot_actions.dart';
import '../../shared/widgets/emergency_stop_bar.dart';
import '../../shared/widgets/page_body.dart';
import '../../shared/widgets/robot_status_banner.dart';
import '../../shared/widgets/section_header.dart';

/// Monitoring Phone screen for an active AI classification mode
/// ([AutoClassificationMode.shape], [AutoClassificationMode.color], or
/// [AutoClassificationMode.material]).
///
/// Entering this page switches the ESP32 into `MODE:AUTO` (`A`) and sends
/// `select_mode` to the Laptop. Leaving this page returns the ESP32 to
/// `STANDBY` (`0`) and sends `stop_mode` so the Laptop stops its AI model and
/// returns to Waiting Mode.
class AutoModeSessionPage extends StatelessWidget {
  const AutoModeSessionPage({super.key, required this.mode});

  final AutoClassificationMode mode;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final coordinator = AutoSortingScope.of(context);
    final laptop = LaptopScope.of(context);
    final requiredEspMode = coordinator.requiredEspMode;
    final packetHint =
        coordinator.espProfile ==
            AutoEspDispatchProfile.nativeAutoWithCoordinates
        ? 'auto-sorts (<Letter>,<X>,<Y>)'
        : 'sorts';

    return Column(
      children: [
        const EmergencyStopBar(),
        Expanded(
          child: PageBody(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                RobotStatusBanner(
                  requiredMode: requiredEspMode,
                  readyMessage:
                      'ESP32 ready to execute ${mode.shortLabel.toLowerCase()} '
                      '$packetHint from the AI laptop.',
                ),
                const SizedBox(height: 10),
                _LaptopLinkBanner(
                  mode: mode,
                  laptopConnected: laptop.isConnected,
                  endpointLabel: laptop.endpointLabel,
                  notice: coordinator.lastNotice,
                  onConfigureTap: () => NavigationScope.read(
                    context,
                  ).goTo(AppPageId.automaticMode),
                  onResendMode: coordinator.resendActiveMode,
                ),
                const SectionHeader('Active AI pipeline'),
                _PipelineStatusCard(mode: mode, coordinator: coordinator),
                const SectionHeader('Latest classification & coordinate'),
                _LatestDetectionCard(record: coordinator.latestRecord),
                if (coordinator.history.isNotEmpty) ...[
                  Row(
                    children: [
                      Expanded(
                        child: SectionHeader(
                          'Session log (${coordinator.completedSortCount} sorted)',
                        ),
                      ),
                      TextButton(
                        onPressed: coordinator.clearHistory,
                        child: const Text('Clear'),
                      ),
                    ],
                  ),
                  _HistoryCard(records: coordinator.history),
                ],
              ],
            ),
          ),
        ),
        Material(
          color: scheme.surfaceContainer,
          child: PageBody(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const ValueKey('auto-session-home-button'),
                  onPressed: () => sendRobotCommand(
                    context,
                    const HomeCommand(),
                    requiredMode: requiredEspMode,
                  ),
                  icon: const Icon(Icons.home_rounded),
                  label: const Text('Return arm HOME'),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _LaptopLinkBanner extends StatelessWidget {
  const _LaptopLinkBanner({
    required this.mode,
    required this.laptopConnected,
    required this.endpointLabel,
    required this.notice,
    required this.onConfigureTap,
    required this.onResendMode,
  });

  final AutoClassificationMode mode;
  final bool laptopConnected;
  final String endpointLabel;
  final String? notice;
  final VoidCallback onConfigureTap;
  final VoidCallback onResendMode;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!laptopConnected) {
      return BannerCard(
        color: scheme.errorContainer,
        foreground: scheme.onErrorContainer,
        icon: Icons.laptop_mac_rounded,
        message:
            'Not connected to the AI laptop over Wi-Fi. Connect on the '
            'Automatic Mode page so ${mode.title} can start.',
        actions: [
          FilledButton.tonalIcon(
            onPressed: onConfigureTap,
            icon: const Icon(Icons.wifi_rounded),
            label: const Text('Laptop Wi-Fi setup'),
          ),
        ],
      );
    }

    return BannerCard(
      color: scheme.primaryContainer,
      foreground: scheme.onPrimaryContainer,
      icon: mode.selectedIcon,
      message:
          notice ??
          'Connected to laptop ($endpointLabel) · ${mode.title} active.',
      actions: [
        TextButton.icon(
          onPressed: onResendMode,
          icon: const Icon(Icons.replay_rounded, size: 18),
          label: const Text('Re-send mode'),
        ),
      ],
    );
  }
}

class _PipelineStatusCard extends StatelessWidget {
  const _PipelineStatusCard({required this.mode, required this.coordinator});

  final AutoClassificationMode mode;
  final AutoSortingCoordinator coordinator;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final phase = coordinator.phase;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    mode.selectedIcon,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        mode.title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        phase.label,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final item in mode.allowedItems)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      'Bin ${item.bin}: ${item.label} (${item.code})',
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
            const Divider(height: 24),
            _StepRow(
              index: 1,
              title: 'Send "${mode.wireKey}" mode to Laptop',
              active: phase == AutoCyclePhase.awaitingReady,
              done:
                  phase == AutoCyclePhase.waitingForClassification ||
                  phase == AutoCyclePhase.sortingOnEsp,
            ),
            _StepRow(
              index: 2,
              title: 'Laptop classifies object & grid coordinate from stream',
              active: phase == AutoCyclePhase.waitingForClassification,
              done: phase == AutoCyclePhase.sortingOnEsp,
            ),
            _StepRow(
              index: 3,
              title: 'Phone commands ESP32 & notifies Laptop sorting started',
              active: phase == AutoCyclePhase.sortingOnEsp,
              spinning: phase == AutoCyclePhase.sortingOnEsp,
              done: false,
            ),
            _StepRow(
              index: 4,
              title: 'ESP32 sends SORT_DONE → Phone notifies Laptop finished',
              active: false,
              done: coordinator.completedSortCount > 0 &&
                  phase == AutoCyclePhase.waitingForClassification,
            ),
          ],
        ),
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.index,
    required this.title,
    required this.active,
    required this.done,
    this.spinning = false,
  });

  final int index;
  final String title;
  final bool active;
  final bool done;
  final bool spinning;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = active
        ? scheme.primary
        : (done ? scheme.tertiary : scheme.outline);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          if (spinning)
            SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: color),
            )
          else
            Icon(
              done
                  ? Icons.check_circle_rounded
                  : (active
                        ? Icons.play_circle_filled_rounded
                        : Icons.radio_button_unchecked),
              size: 18,
              color: color,
            ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '$index. $title',
              style: theme.textTheme.bodySmall?.copyWith(
                color: active || done ? scheme.onSurface : scheme.onSurfaceVariant,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LatestDetectionCard extends StatelessWidget {
  const _LatestDetectionCard({required this.record});

  final AutoClassifiedRecord? record;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final current = record;

    if (current == null) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            'No classification received in this session yet. Place an object '
            'inside the camera grid view on Phone 1.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    final coordText = current.coordinate?.display ?? 'Not reported';
    final confText = current.confidence != null
        ? '${(current.confidence! * 100).toStringAsFixed(0)}%'
        : '—';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: scheme.primaryContainer,
                  foregroundColor: scheme.onPrimaryContainer,
                  child: Text(
                    current.item.code,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${current.item.label} → Bin ${current.item.bin}',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        current.note ?? current.outcome.label,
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
                  child: _DetailPill(
                    icon: Icons.grid_4x4_rounded,
                    label: 'Grid coord (from red center)',
                    value: coordText,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _DetailPill(
                    icon: Icons.analytics_outlined,
                    label: 'Confidence',
                    value: confText,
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

class _DetailPill extends StatelessWidget {
  const _DetailPill({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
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
                    fontSize: 10,
                  ),
                ),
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
          ),
        ],
      ),
    );
  }
}

class _HistoryCard extends StatelessWidget {
  const _HistoryCard({required this.records});

  final List<AutoClassifiedRecord> records;

  static String _time(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card(
      child: Column(
        children: [
          for (final (idx, rec) in records.take(10).indexed) ...[
            if (idx > 0) const Divider(height: 1, indent: 16, endIndent: 16),
            ListTile(
              dense: true,
              leading: Text(
                rec.item.code,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w800,
                  color: scheme.primary,
                ),
              ),
              title: Text(
                '${rec.item.label} · Bin ${rec.item.bin}'
                '${rec.coordinate != null ? ' · ${rec.coordinate!.display}' : ''}',
              ),
              subtitle: Text(
                '${_time(rec.timestamp)} · ${rec.note ?? rec.outcome.label}',
              ),
              trailing: Icon(
                switch (rec.outcome) {
                  AutoDispatchOutcome.completed => Icons.check_circle_rounded,
                  AutoDispatchOutcome.sorting => Icons.sync_rounded,
                  AutoDispatchOutcome.skipped => Icons.info_outline_rounded,
                },
                size: 18,
                color: switch (rec.outcome) {
                  AutoDispatchOutcome.completed => scheme.primary,
                  AutoDispatchOutcome.sorting => scheme.tertiary,
                  AutoDispatchOutcome.skipped => scheme.outline,
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}
