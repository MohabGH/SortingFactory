import 'package:flutter/material.dart';

import '../../core/communication/communication_scope.dart';
import '../../core/communication/connection_status.dart';
import '../../core/communication/robot_command.dart';
import '../../core/communication/robot_communication_service.dart';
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
