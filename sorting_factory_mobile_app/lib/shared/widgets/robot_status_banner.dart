import 'package:flutter/material.dart';

import '../../core/communication/communication_scope.dart';
import '../../core/communication/connection_status.dart';
import '../../core/communication/robot_communication_service.dart';
import '../../core/communication/robot_mode_synchronizer.dart';
import '../../core/communication/sfra_protocol.dart';
import '../../core/navigation/app_page_id.dart';
import '../../core/navigation/navigation_scope.dart';
import 'connection_status_chip.dart';

/// Card at the top of the control pages explaining whether commands can be
/// sent right now: connection, firmware mode switching or busy arm. Shows
/// [readyMessage] when everything is in order. Emergency stop and resume live
/// in the pinned `EmergencyStopBar` right above it.
class RobotStatusBanner extends StatelessWidget {
  const RobotStatusBanner({
    super.key,
    required this.requiredMode,
    required this.readyMessage,
  });

  /// Firmware mode the page needs.
  final RobotMode requiredMode;
  final String readyMessage;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final service = CommunicationScope.of(context);
    final sync = RobotModeScope.of(context);
    final status = service.status;

    if (status != ConnectionStatus.connected) {
      return _ConnectionBanner(service: service);
    }

    if (service.activity == RobotActivity.emergency) {
      // EmergencyStopBar already displays the live countdown and Resume button.
      return const SizedBox.shrink();
    }

    final inMode =
        service.robotMode == requiredMode && !service.modeChangePending;
    if (!inMode) {
      if (sync.gaveUp) {
        return BannerCard(
          color: scheme.errorContainer,
          foreground: scheme.onErrorContainer,
          icon: Icons.sync_problem_rounded,
          message:
              'Could not switch the ESP32 to ${requiredMode.label} mode. '
              'Check the command window for its replies.',
          actions: [
            FilledButton.tonalIcon(
              onPressed: sync.resync,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Retry'),
            ),
          ],
        );
      }
      return BannerCard(
        color: scheme.tertiaryContainer,
        foreground: scheme.onTertiaryContainer,
        icon: Icons.sync_rounded,
        busy: true,
        message: service.activity.isMotion
            ? 'Waiting for the arm to finish before switching to '
                  '${requiredMode.label} mode…'
            : 'Switching the ESP32 to ${requiredMode.label} mode…',
      );
    }

    if (service.activity.isBusy) {
      return BannerCard(
        color: scheme.tertiaryContainer,
        foreground: scheme.onTertiaryContainer,
        icon: Icons.hourglass_top_rounded,
        busy: true,
        message:
            '${service.activity.label} New commands are rejected '
            '(BUSY) until the arm finishes.',
      );
    }

    final name = service.connectedDevice?.name ?? SfraProtocol.deviceName;
    return BannerCard(
      color: scheme.secondaryContainer,
      foreground: scheme.onSecondaryContainer,
      icon: Icons.check_circle_outline_rounded,
      message: '$name · ${requiredMode.label} mode. $readyMessage',
    );
  }
}

class _ConnectionBanner extends StatelessWidget {
  const _ConnectionBanner({required this.service});

  final RobotCommunicationService service;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = service.status;
    final (color, icon) = ConnectionStatusChip.statusVisuals(status, scheme);
    final scanning = service is ScanningCommunicationService
        ? service as ScanningCommunicationService
        : null;
    final navigation = NavigationScope.read(context);

    final message = switch (status) {
      ConnectionStatus.notConfigured =>
        'No communication transport is configured.',
      ConnectionStatus.unavailable =>
        service.statusMessage ?? 'Bluetooth is unavailable.',
      ConnectionStatus.scanning => 'Searching for ${SfraProtocol.deviceName}…',
      ConnectionStatus.connecting => 'Connecting to the robot…',
      _ =>
        'Not connected to ${SfraProtocol.deviceName}. Commands cannot be '
            'sent until the robot is connected.',
    };

    return BannerCard(
      color: color.withValues(alpha: 0.12),
      foreground: scheme.onSurface,
      iconColor: color,
      icon: icon,
      busy: status.isBusy,
      message: message,
      actions: [
        if (status == ConnectionStatus.disconnected)
          FilledButton.tonalIcon(
            onPressed: service.connect,
            icon: const Icon(Icons.bluetooth_searching_rounded),
            label: const Text('Connect'),
          ),
        if (status == ConnectionStatus.unavailable &&
            (scanning?.canEnableAdapter ?? false))
          FilledButton.tonalIcon(
            onPressed: scanning!.enableAdapter,
            icon: const Icon(Icons.bluetooth_rounded),
            label: const Text('Turn on'),
          ),
        if (!status.isBusy)
          TextButton(
            onPressed: () => navigation.goTo(AppPageId.settings),
            child: const Text('Settings'),
          ),
      ],
    );
  }
}

/// Rounded card with an icon (or spinner), a message and optional actions.
class BannerCard extends StatelessWidget {
  const BannerCard({
    super.key,
    required this.color,
    required this.foreground,
    required this.icon,
    required this.message,
    this.iconColor,
    this.busy = false,
    this.footer,
    this.actions = const [],
  });

  final Color color;
  final Color foreground;
  final Color? iconColor;
  final IconData icon;
  final String message;
  final bool busy;
  final Widget? footer;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      color: color,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (busy)
                  RepaintBoundary(
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: iconColor ?? foreground,
                        ),
                      ),
                    ),
                  )
                else
                  Icon(icon, color: iconColor ?? foreground),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    message,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: foreground,
                    ),
                  ),
                ),
              ],
            ),
            if (footer != null) ...[const SizedBox(height: 12), footer!],
            if (actions.isNotEmpty) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(spacing: 8, runSpacing: 8, children: actions),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
