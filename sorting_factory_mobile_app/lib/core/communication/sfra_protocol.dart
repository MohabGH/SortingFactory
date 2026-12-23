import '../robot/sort_item.dart';
import 'connection_status.dart';
import 'robot_command.dart';

/// Kind of message received from the ESP32.
enum DeviceResponse {
  /// `Moving...` – joint move or HOME accepted, servos moving.
  moving,

  /// `SORTING...` – sorting cycle accepted.
  sorting,

  /// `DONE` – joint move / HOME finished.
  done,

  /// `SORT_DONE` – sorting cycle finished, arm back HOME.
  sortDone,

  /// `ERROR, Try again` – invalid command or not valid in the current mode.
  error,

  /// `BUSY` – rejected because the arm is still moving.
  busy,

  /// `MODE:<name>` – the firmware switched mode.
  mode,

  /// `EMERGENCY_STOPPED` – arm frozen.
  emergencyStopped,

  /// `EMERGENCY_CLEARED` – resuming the interrupted motion.
  emergencyCleared,

  /// `EMERGENCY_TIMEOUT -> Returning HOME` – 30 s elapsed, going HOME.
  emergencyTimeout,

  /// `LOCKED: Send CLEAR EMERGENCY` – command refused during emergency.
  locked,

  /// `SORT_RESUMED` (test firmware variants).
  sortResumed,

  /// Anything else.
  unknown,
}

/// What a piece of text means to the firmware.
enum SfraCommandKind {
  emergencyStop,
  clearEmergency,
  exitToStandby,
  back,
  enterAuto,
  enterManual,
  selectArmControl,
  selectManualSort,
  home,
  sort,
  autoSort,
  angles,
  invalid;

  bool get isModeChange =>
      this == exitToStandby ||
      this == back ||
      this == enterAuto ||
      this == enterManual ||
      this == selectArmControl ||
      this == selectManualSort;
}

/// Wire protocol spoken by the `SFRA_ESP` firmware
/// (`Esp32-code/FinalManualModeP2.ino`).
///
/// Transport: BLE, Nordic-UART-style service. The app **writes** ASCII text
/// to the RX characteristic; the ESP32 **notifies** `\r\n`-terminated lines
/// on the TX characteristic. Commands are case-insensitive.
///
/// The firmware enforces a menu hierarchy (see [RobotMode]):
///  * `M` / `MANUAL` (from STANDBY) → MANUAL_MENU
///  * `1` / `ARM` (from MANUAL_MENU) → ARM_CONTROL: accepts `servo:angle,…`
///    and `H` / `HOME`
///  * `2` / `SORT` (from MANUAL_MENU) → MANUAL_SORT: accepts the sort
///    letters of [SortItem] and `H` / `HOME`
///  * `BACK` goes up one level, `0` / `EXIT` returns to STANDBY.
///  * `E` / `STOP` (any time) freezes the arm; `CLEAR EMERGENCY` / `CLEAR`
///    resumes. After 30 s without CLEAR the arm returns HOME by itself.
///
/// Commands arriving while the arm moves are rejected with `BUSY`.
abstract final class SfraProtocol {
  /// Advertised Bluetooth Classic & BLE name ("Sorting Factory Robotic Arm ESP32-S").
  static const String deviceName = 'SFRA_ESP';

  /// Standard Bluetooth Classic Serial Port Profile (RFCOMM SPP) UUID (`main.ino`).
  static const String sppUuid = '00001101-0000-1000-8000-00805F9B34FB';

  static const String serviceUuid = '6E400001-B5A3-F393-E0A9-E50E24DCCA9E';

  /// App → ESP32. Supports write and write-without-response.
  static const String rxCharacteristicUuid =
      '6E400002-B5A3-F393-E0A9-E50E24DCCA9E';

  /// ESP32 → App. Notify only.
  static const String txCharacteristicUuid =
      '6E400003-B5A3-F393-E0A9-E50E24DCCA9E';

  /// Number of PCA9685 channels driven by the firmware (`NUM_SERVO`).
  static const int servoCount = 6;
  static const int minAngle = 0;
  static const int maxAngle = 180;

  /// `HOME_ANGLES` indexed by servo channel.
  static const List<int> homeAngles = [90, 75, 110, 90, 90, 30];

  /// Time between two 1° steps (`SERVO_STEP_INTERVAL`).
  static const Duration servoStepInterval = Duration(milliseconds: 50);

  /// Firmware waits this long in emergency before returning HOME.
  static const Duration emergencyTimeout = Duration(seconds: 30);

  // Commands --------------------------------------------------------------
  static const String cmdEmergencyStop = 'E';
  static const String cmdClearEmergency = 'CLEAR EMERGENCY';
  static const String cmdExit = '0';
  static const String cmdBack = 'BACK';
  static const String cmdAuto = 'A';
  static const String cmdManual = 'M';
  static const String cmdArmControl = '1';
  static const String cmdManualSort = '2';
  static const String cmdHome = 'H';

  // Replies ---------------------------------------------------------------
  static const String responseMoving = 'Moving...';
  static const String responseSorting = 'SORTING...';
  static const String responseDone = 'DONE';
  static const String responseSortDone = 'SORT_DONE';
  static const String responseError = 'ERROR, Try again';
  static const String responseBusy = 'BUSY';
  static const String responseEmergencyStopped = 'EMERGENCY_STOPPED';
  static const String responseEmergencyCleared = 'EMERGENCY_CLEARED';
  static const String responseEmergencyTimeout =
      'EMERGENCY_TIMEOUT -> Returning HOME';
  static const String responseLocked = 'LOCKED: Send CLEAR EMERGENCY';
  static const String modePrefix = 'MODE:';

  static const String anglesFormat = 'servo:angle[,servo:angle…]';
  static const String example = '0:90,1:45';

  /// Formats a numeric coordinate (`int` or `double`) cleanly without trailing
  /// `.0` for integers (e.g. `1` -> `'1'`, `-2.0` -> `'-2'`, `1.5` -> `'1.5'`).
  static String formatCoordinateValue(num value) {
    final asDouble = value.toDouble();
    if (asDouble == 0.0) return '0';
    if (value is int || asDouble == asDouble.roundToDouble()) {
      return '${asDouble.round()}';
    }
    var text = asDouble.toStringAsFixed(2);
    while (text.contains('.') && (text.endsWith('0') || text.endsWith('.'))) {
      final isDot = text.endsWith('.');
      text = text.substring(0, text.length - 1);
      if (isDot) break;
    }
    return text == '-0' ? '0' : text;
  }

  /// Parses an Automatic Mode `<Letter>,<X>,<Y>` command (e.g. `Z,1,-2`).
  static ({SortItem item, num x, num y})? parseAutoSort(String raw) {
    final parts = raw.trim().split(',');
    if (parts.length != 3) return null;
    final item = SortItem.fromCode(parts[0]);
    if (item == null) return null;
    final x = num.tryParse(parts[1].trim());
    final y = num.tryParse(parts[2].trim());
    if (x == null || y == null || !x.isFinite || !y.isFinite) return null;
    return (item: item, x: x, y: y);
  }

  /// Encodes [command] into the text expected by the firmware.
  static String encode(RobotCommand command) => switch (command) {
    SetServoAngleCommand(:final servoId, :final angle) => '$servoId:$angle',
    SetServoAnglesCommand(:final angles) =>
      (angles.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))
          .map((e) => '${e.key}:${e.value}')
          .join(','),
    HomeCommand() => cmdHome,
    SortCommand(:final item) => item.code,
    AutoSortCommand(:final item, :final x, :final y) =>
      '${item.code},${formatCoordinateValue(x)},${formatCoordinateValue(y)}',
    EmergencyStopCommand() => cmdEmergencyStop,
    ClearEmergencyCommand() => cmdClearEmergency,
    ModeCommand(:final code) => code,
    RawTextCommand(:final text) => text.trim(),
  };

  /// Classifies [raw] the way the firmware's `onWrite()` and
  /// `processIncomingCommand()` would.
  static SfraCommandKind classify(String raw) {
    final cmd = raw.trim().toUpperCase();
    switch (cmd) {
      case 'E' || 'STOP':
        return SfraCommandKind.emergencyStop;
      case 'CLEAR EMERGENCY' || 'CLEAR':
        return SfraCommandKind.clearEmergency;
      case '0' || 'EXIT':
        return SfraCommandKind.exitToStandby;
      case 'BACK':
        return SfraCommandKind.back;
      case 'A' || 'AUTO':
        return SfraCommandKind.enterAuto;
      case 'M' || 'MANUAL':
        return SfraCommandKind.enterManual;
      case '1' || 'ARM':
        return SfraCommandKind.selectArmControl;
      case '2' || 'SORT':
        return SfraCommandKind.selectManualSort;
      case 'H' || 'HOME':
        return SfraCommandKind.home;
    }
    if (SortItem.fromCode(cmd) != null) return SfraCommandKind.sort;
    if (parseAutoSort(cmd) != null) return SfraCommandKind.autoSort;
    if (validateAngles(cmd) == null) return SfraCommandKind.angles;
    return SfraCommandKind.invalid;
  }

  /// Human readable explanation of [raw] for the command window, and whether
  /// the firmware recognises it at all.
  static ({bool valid, String text}) describe(String raw) {
    final kind = classify(raw);
    final text = switch (kind) {
      SfraCommandKind.emergencyStop => 'Emergency stop (any mode)',
      SfraCommandKind.clearEmergency => 'Clear emergency and resume',
      SfraCommandKind.exitToStandby => 'Exit to STANDBY (any mode)',
      SfraCommandKind.back => 'Go back one menu level',
      SfraCommandKind.enterAuto => 'Enter automatic mode (from STANDBY)',
      SfraCommandKind.enterManual => 'Enter manual mode (from STANDBY)',
      SfraCommandKind.selectArmControl =>
        'Robotic arm control (from manual mode)',
      SfraCommandKind.selectManualSort => 'Manual sorting (from manual mode)',
      SfraCommandKind.home => 'Return HOME (arm control / sorting)',
      SfraCommandKind.sort => () {
        final item = SortItem.fromCode(raw)!;
        return 'Sort ${item.label} into bin ${item.bin} (manual sorting)';
      }(),
      SfraCommandKind.autoSort => () {
        final parsed = parseAutoSort(raw)!;
        final xStr = formatCoordinateValue(parsed.x);
        final yStr = formatCoordinateValue(parsed.y);
        return 'Auto-sort ${parsed.item.label} (bin ${parsed.item.bin}) at ($xStr, $yStr) (automatic mode)';
      }(),
      SfraCommandKind.angles => 'Move servos (robotic arm control)',
      SfraCommandKind.invalid =>
        'Not recognised: ${validateAngles(raw) ?? 'unknown command'}',
    };
    return (valid: kind != SfraCommandKind.invalid, text: text);
  }

  /// Mode the firmware must be in to accept a command of [kind], or `null`
  /// when it is accepted in several modes / any mode.
  static RobotMode? requiredMode(SfraCommandKind kind) => switch (kind) {
    SfraCommandKind.enterAuto ||
    SfraCommandKind.enterManual => RobotMode.standby,
    SfraCommandKind.selectArmControl ||
    SfraCommandKind.selectManualSort => RobotMode.manualMenu,
    SfraCommandKind.angles => RobotMode.armControl,
    SfraCommandKind.sort => RobotMode.manualSort,
    SfraCommandKind.autoSort => RobotMode.auto,
    _ => null,
  };

  /// Next command to send to move the firmware from [current] towards
  /// [target], or `null` if already there.
  static String? nextModeCommand(RobotMode current, RobotMode target) {
    if (current == target || target == RobotMode.unknown) return null;
    return switch (target) {
      RobotMode.standby => cmdExit,
      RobotMode.auto => switch (current) {
        RobotMode.standby => cmdAuto,
        _ => cmdExit,
      },
      RobotMode.manualMenu => switch (current) {
        RobotMode.standby => cmdManual,
        RobotMode.armControl || RobotMode.manualSort => cmdBack,
        _ => cmdExit,
      },
      RobotMode.armControl => switch (current) {
        RobotMode.manualMenu => cmdArmControl,
        RobotMode.standby => cmdManual,
        RobotMode.manualSort => cmdBack,
        _ => cmdExit,
      },
      RobotMode.manualSort => switch (current) {
        RobotMode.manualMenu => cmdManualSort,
        RobotMode.standby => cmdManual,
        RobotMode.armControl => cmdBack,
        _ => cmdExit,
      },
      RobotMode.unknown => null,
    };
  }

  /// Mirrors the firmware's `parseCommand()` for `servo:angle` lists.
  ///
  /// Returns `null` when the ESP32 would accept [raw] in ARM_CONTROL mode,
  /// otherwise a short explanation of why it would answer `ERROR, Try again`.
  static String? validateAngles(String raw) {
    final cmd = raw.trim();
    if (cmd.isEmpty) return 'Empty command';

    final first = cmd.codeUnitAt(0);
    if (first < 32 || first > 126) {
      return 'Must start with a printable character';
    }

    final pairs = cmd.split(',');
    // The firmware stops when the cursor reaches the end of the text, so one
    // trailing comma is harmless ("0:90," is accepted).
    if (pairs.length > 1 && pairs.last.isEmpty) pairs.removeLast();

    for (final rawPair in pairs) {
      final pair = rawPair.trim();
      final colon = pair.indexOf(':');
      if (colon == -1) {
        return pair.isEmpty
            ? 'Empty pair between commas'
            : 'Missing ":" in "$pair"';
      }
      final servoStr = pair.substring(0, colon).trim();
      final angleStr = pair.substring(colon + 1).trim();
      if (servoStr.isEmpty || angleStr.isEmpty) {
        return 'Incomplete pair "$pair"';
      }
      if (!_isDigits(servoStr)) return 'Servo must be a number: "$servoStr"';
      if (!_isDigits(angleStr)) return 'Angle must be a number: "$angleStr"';

      final servo = int.tryParse(servoStr);
      final angle = int.tryParse(angleStr);
      if (servo == null || servo < 0 || servo >= servoCount) {
        return 'Servo must be 0–${servoCount - 1}';
      }
      if (angle == null || angle < minAngle || angle > maxAngle) {
        return 'Angle must be $minAngle–$maxAngle';
      }
    }
    return null;
  }

  /// Classifies one line received from the ESP32 (line endings stripped).
  static DeviceResponse parseResponse(String line) {
    final text = line.trim();
    final upper = text.toUpperCase();
    if (upper == responseDone) return DeviceResponse.done;
    if (upper == responseSortDone) return DeviceResponse.sortDone;
    if (upper == responseBusy) return DeviceResponse.busy;
    if (upper.startsWith('SORTING')) return DeviceResponse.sorting;
    if (upper.startsWith('MOVING')) return DeviceResponse.moving;
    if (upper.startsWith('ERROR')) return DeviceResponse.error;
    if (upper.startsWith(modePrefix)) return DeviceResponse.mode;
    if (upper.startsWith(responseEmergencyStopped)) {
      return DeviceResponse.emergencyStopped;
    }
    if (upper.startsWith(responseEmergencyCleared)) {
      return DeviceResponse.emergencyCleared;
    }
    if (upper.startsWith('EMERGENCY_TIMEOUT')) {
      return DeviceResponse.emergencyTimeout;
    }
    if (upper.startsWith('LOCKED')) return DeviceResponse.locked;
    if (upper.startsWith('SORT_RESUMED')) return DeviceResponse.sortResumed;
    return DeviceResponse.unknown;
  }

  /// Parses a `MODE:<name>` reply.
  static RobotMode? parseMode(String line) {
    final text = line.trim().toUpperCase();
    if (!text.startsWith(modePrefix)) return null;
    return switch (text.substring(modePrefix.length).trim()) {
      'STANDBY' => RobotMode.standby,
      'AUTO' || 'AUTOMATIC' || 'AUTO_SORT' => RobotMode.auto,
      'MANUAL_MENU' => RobotMode.manualMenu,
      'ARM_CONTROL' => RobotMode.armControl,
      'MANUAL_SORT' => RobotMode.manualSort,
      _ => RobotMode.unknown,
    };
  }

  static bool _isDigits(String s) {
    for (final unit in s.codeUnits) {
      if (unit < 0x30 || unit > 0x39) return false;
    }
    return true;
  }
}
