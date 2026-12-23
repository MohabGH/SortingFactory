import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/communication/communication_scope.dart';
import '../../core/communication/connection_status.dart';
import '../../core/communication/robot_command.dart';
import '../../core/communication/robot_communication_service.dart';
import '../../core/communication/robot_mode_synchronizer.dart';
import '../../core/communication/sfra_protocol.dart';
import '../../core/navigation/app_page_id.dart';
import '../../core/navigation/navigation_scope.dart';

/// Sends [command] after checking that the robot can accept it, and explains
/// with a snack bar when it cannot (not connected, emergency stop, firmware
/// not yet in [requiredMode], arm busy, write failure).
///
/// Returns `true` when the command was written to the robot.
Future<bool> sendRobotCommand(
  BuildContext context,
  RobotCommand command, {
  RobotMode? requiredMode,
}) async {
  final service = CommunicationScope.read(context);
  final messenger = ScaffoldMessenger.of(context);
  final navigation = NavigationScope.read(context);

  void explain(String message, {bool showSettings = false}) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: showSettings
              ? SnackBarAction(
                  label: 'Settings',
                  onPressed: () => navigation.goTo(AppPageId.settings),
                )
              : null,
        ),
      );
  }

  if (!service.isConnected) {
    explain('Not connected to the robot.', showSettings: true);
    return false;
  }
  if (service.activity == RobotActivity.emergency) {
    explain('Emergency stop active. Resume first.');
    return false;
  }
  if (requiredMode != null &&
      (service.robotMode != requiredMode || service.modeChangePending)) {
    explain('The ESP32 is still switching to ${requiredMode.label} mode.');
    return false;
  }
  if (service.activity.isBusy) {
    explain('The arm is busy. Wait for it to finish.');
    return false;
  }

  try {
    await service.send(command);
    return true;
  } on CommunicationException catch (e) {
    explain(e.message, showSettings: true);
    return false;
  }
}

/// Sends `H` (`HOME`) from the Automatic Mode hub page even when the ESP32 is
/// currently sitting in `MODE:STANDBY`.
///
/// If the firmware is in `STANDBY` or `MANUAL_MENU` (which reject `H`), this
/// steps into [workingMode] (`MODE:AUTO` or `MODE:MANUAL_SORT`), sends `H`,
/// and returns the firmware back to `STANDBY` (`0`) once the homing move
/// finishes (unless the user navigated into an active mode page).
Future<bool> sendHomeFromAutomaticHub(
  BuildContext context, {
  required RobotMode workingMode,
}) async {
  final service = CommunicationScope.read(context);
  final sync = RobotModeScope.read(context);

  final acceptsHomeDirectly =
      service.robotMode == RobotMode.auto ||
      service.robotMode == RobotMode.manualSort ||
      service.robotMode == RobotMode.armControl;

  if (!service.isConnected ||
      service.activity == RobotActivity.emergency ||
      service.activity.isBusy ||
      acceptsHomeDirectly) {
    return sendRobotCommand(context, const HomeCommand());
  }

  final messenger = ScaffoldMessenger.of(context);
  final reached = await _stepFirmwareToMode(service, workingMode);
  if (!reached) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            'Could not switch ESP32 to ${workingMode.label} to return HOME.',
          ),
        ),
      );
    return false;
  }

  try {
    await service.send(const HomeCommand());
  } on CommunicationException catch (e) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(e.message)));
    return false;
  }

  _returnToStandbyAfterHome(service, sync);
  return true;
}

Future<bool> _stepFirmwareToMode(
  RobotCommunicationService service,
  RobotMode target,
) async {
  for (var attempt = 0; attempt < 4; attempt++) {
    if (!service.isConnected || service.activity == RobotActivity.emergency) {
      return false;
    }
    if (service.robotMode == target && !service.modeChangePending) {
      return true;
    }
    final nextCode = SfraProtocol.nextModeCommand(service.robotMode, target);
    if (nextCode == null) {
      return service.robotMode == target;
    }

    Completer<void>? waiter;
    void onChanged() {
      if (!service.modeChangePending || !service.isConnected) {
        if (waiter != null && !waiter.isCompleted) {
          waiter.complete();
        }
      }
    }

    service.addListener(onChanged);
    try {
      await service.send(ModeCommand(nextCode));
      if (service.modeChangePending && service.isConnected) {
        waiter = Completer<void>();
        await waiter.future.timeout(
          const Duration(seconds: 3),
          onTimeout: () {},
        );
      }
    } on CommunicationException {
      return false;
    } finally {
      service.removeListener(onChanged);
    }
  }
  return service.robotMode == target && !service.modeChangePending;
}

void _returnToStandbyAfterHome(
  RobotCommunicationService service,
  RobotModeSynchronizer sync,
) {
  if (!service.isConnected) return;
  if (service.activity == RobotActivity.idle && !service.modeChangePending) {
    if (sync.target == null) sync.exitToStandby();
    return;
  }

  late final VoidCallback listener;
  listener = () {
    if (!service.isConnected ||
        service.activity == RobotActivity.emergency ||
        sync.target != null) {
      service.removeListener(listener);
      return;
    }
    if (service.activity == RobotActivity.idle && !service.modeChangePending) {
      service.removeListener(listener);
      sync.exitToStandby();
    }
  };
  service.addListener(listener);
}
