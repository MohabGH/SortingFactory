import 'servo_config.dart';

/// Hardware description of the robotic arm.
///
/// `id` is the PCA9685 channel (`0`–`5`) used in `id:angle` commands:
/// `[0]Base [1]Shoulder [2]Elbow [3]Wrist pitch [4]Wrist roll [5]Gripper`.
/// Initial angles match the firmware's `HOME_ANGLES = {90, 75, 110, 90, 90, 30}`.
abstract final class RobotArmConfig {
  static const List<ServoConfig> servos = [
    ServoConfig(id: 0, name: 'Base', initialAngle: 90),
    ServoConfig(id: 1, name: 'Shoulder', initialAngle: 75),
    ServoConfig(id: 2, name: 'Elbow', initialAngle: 110),
    ServoConfig(id: 3, name: 'Wrist pitch', initialAngle: 90),
    ServoConfig(id: 4, name: 'Wrist roll', initialAngle: 90),
    ServoConfig(id: 5, name: 'Gripper', initialAngle: 30),
  ];
}
