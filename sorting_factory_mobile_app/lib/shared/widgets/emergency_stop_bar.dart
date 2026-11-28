import 'package:flutter/material.dart';

import '../../core/communication/communication_scope.dart';
import '../../core/communication/connection_status.dart';
import '../../core/communication/robot_command.dart';
import '../../core/communication/robot_communication_service.dart';
import '../../core/communication/sfra_protocol.dart';
import '../../core/navigation/app_page_id.dart';
import '../../core/navigation/navigation_scope.dart';
import 'page_body.dart';

/// Pinned Emergency Stop bar for the manual control pages.
///
/// Outside the page `ListView` so it never scrolls off-screen. Pressing it
/// sends `E` immediately (even while moving or sorting) to put
/// `FinalManualModeP2.ino` into `STATE_EMERGENCY`. When active, it switches to
/// the Emergency State panel with the 60 s auto-HOME countdown and a button to
/// send `CLEAR EMERGENCY`.
class EmergencyStopBar extends StatelessWidget {
  const EmergencyStopBar({super.key});

  Future<void> _triggerStop(BuildContext context) async {
    final service = CommunicationScope.read(context);
    if (!service.isConnected) {
      _warnDisconnected(context);
      return;
    }
    try {
      await service.send(const EmergencyStopCommand());
    } on CommunicationException catch (e) {
      if (!context.mounted) return;
      _showMessage(context, e.message);
    }
  }

  Future<void> _clearEmergency(BuildContext context) async {
    final service = CommunicationScope.read(context);
    if (!service.isConnected) {
      _warnDisconnected(context);
      return;
    }
    try {
      await service.send(const ClearEmergencyCommand());
    } on CommunicationException catch (e) {
      if (!context.mounted) return;
      _showMessage(context, e.message);
    }
  }

  void _warnDisconnected(BuildContext context) {
    final navigation = NavigationScope.read(context);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text(
            'Not connected to ${SfraProtocol.deviceName}. Connect first to use '
            'Emergency Stop.',
          ),
          action: SnackBarAction(
            label: 'Settings',
            onPressed: () => navigation.goTo(AppPageId.settings),
          ),
        ),
      );
  }

  void _showMessage(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final service = CommunicationScope.of(context);
    final inEmergency = service.activity == RobotActivity.emergency;

    if (inEmergency) {
      final total = SfraProtocol.emergencyTimeout.inSeconds;
      final remaining = (service.emergencySecondsRemaining ?? total).clamp(
        0,
        total,
      );
      return Material(
        color: scheme.errorContainer,
        child: PageBody(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.front_hand_rounded, color: scheme.error),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'EMERGENCY STOP ACTIVE',
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: scheme.onErrorContainer,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.6,
                            ),
                          ),
                          Text(
                            'Servos frozen · Auto-HOME in ${remaining}s',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onErrorContainer,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: total > 0 ? remaining / total : 0,
                    minHeight: 6,
                    color: scheme.error,
                    backgroundColor: scheme.onErrorContainer.withValues(
                      alpha: 0.16,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: scheme.error,
                    foregroundColor: scheme.onError,
                    minimumSize: const Size(0, 44),
                  ),
                  onPressed: () => _clearEmergency(context),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('Clear emergency & resume'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final connected = service.isConnected;
    return PageBody(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: connected
                  ? scheme.error
                  : scheme.errorContainer.withValues(alpha: 0.65),
              foregroundColor: connected
                  ? scheme.onError
                  : scheme.onErrorContainer,
              minimumSize: const Size(0, 46),
              textStyle: const TextStyle(
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
              ),
            ),
            onPressed: () => _triggerStop(context),
            icon: const Icon(Icons.front_hand_rounded),
            label: const Text('EMERGENCY STOP'),
          ),
        ),
      ),
    );
  }
}
