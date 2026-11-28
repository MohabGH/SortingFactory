import 'package:flutter/foundation.dart';

import '../robot/sort_item.dart';

/// Protocol-agnostic commands the app can send to the microcontroller.
///
/// Features build these objects; the concrete [RobotCommunicationService]
/// encodes them into the wire format (see `SfraProtocol.encode`). Because
/// the class is `sealed`, `switch` statements over commands will report any
/// unhandled new type.
@immutable
sealed class RobotCommand {
  const RobotCommand();
}

/// Moves a single servo to [angle] degrees (Robotic Arm Control mode).
final class SetServoAngleCommand extends RobotCommand {
  const SetServoAngleCommand({required this.servoId, required this.angle});

  final int servoId;
  final int angle;

  @override
  String toString() => 'SetServoAngleCommand(servo: $servoId, angle: $angle)';
}

/// Moves several servos at once. Keys are servo ids, values are angles.
final class SetServoAnglesCommand extends RobotCommand {
  SetServoAnglesCommand(Map<int, int> angles)
    : angles = Map.unmodifiable(angles);

  final Map<int, int> angles;

  @override
  String toString() => 'SetServoAnglesCommand($angles)';
}

/// Returns the arm to its HOME posture (Arm Control or Manual Sorting).
final class HomeCommand extends RobotCommand {
  const HomeCommand();
}

/// Runs a full sorting cycle into the bin of [item] (Manual Sorting mode).
final class SortCommand extends RobotCommand {
  const SortCommand(this.item);

  final SortItem item;

  @override
  String toString() => 'SortCommand(${item.name})';
}

/// Freezes the arm immediately, in any mode.
final class EmergencyStopCommand extends RobotCommand {
  const EmergencyStopCommand();
}

/// Leaves the emergency stop and resumes the interrupted motion.
final class ClearEmergencyCommand extends RobotCommand {
  const ClearEmergencyCommand();
}

/// Navigates the firmware's mode menu (`M`, `1`, `2`, `BACK`, `0`).
final class ModeCommand extends RobotCommand {
  const ModeCommand(this.code);

  final String code;

  @override
  String toString() => 'ModeCommand($code)';
}

/// Free text typed by the user in the command window, sent verbatim.
final class RawTextCommand extends RobotCommand {
  const RawTextCommand(this.text);

  final String text;

  @override
  String toString() => 'RawTextCommand($text)';
}
