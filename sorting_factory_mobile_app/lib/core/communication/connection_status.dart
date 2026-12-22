/// Connection state between the app and the microcontroller.
enum ConnectionStatus {
  /// No communication protocol/transport is available in this build.
  notConfigured('Not configured'),

  /// The transport exists but cannot be used right now (e.g. Bluetooth is
  /// turned off, permission was denied or the phone has no BLE radio).
  unavailable('Unavailable'),

  disconnected('Disconnected'),

  /// Searching for the robot (BLE scan in progress).
  scanning('Scanning…'),

  /// Link being established / services being discovered.
  connecting('Connecting…'),

  /// Link up and ready to exchange commands.
  connected('Connected');

  const ConnectionStatus(this.label);

  final String label;

  /// Whether a connection attempt or a scan is in progress.
  bool get isBusy => this == scanning || this == connecting;
}

/// What the robot is doing, as inferred from the messages it sends back.
///
/// The `FinalManualModeP2` firmware acknowledges motions with `Moving...` or
/// `SORTING...`, finishes them with `DONE` / `SORT_DONE`, rejects commands
/// with `ERROR, Try again` (invalid / wrong mode) or `BUSY` (still moving)
/// and freezes on `E`/`STOP` (`EMERGENCY_STOPPED`).
enum RobotActivity {
  /// Not connected, nothing can be said about the robot.
  offline('Offline'),

  /// Connected and waiting for a command.
  idle('Ready'),

  /// A command was sent; no acknowledgement received yet.
  awaitingResponse('Waiting…'),

  /// A joint move or a return to HOME is in progress.
  moving('Moving…'),

  /// A 5-step sorting cycle (grab, lift, bin, release, home) is running.
  sorting('Sorting…'),

  /// Emergency stop: the arm is frozen until `CLEAR EMERGENCY` is sent or
  /// the firmware's 60 s timeout sends it back HOME.
  emergency('Emergency stop');

  const RobotActivity(this.label);

  final String label;

  /// The robot will not accept a new command right now.
  bool get isBusy =>
      this == awaitingResponse || this == moving || this == sorting;

  /// The servos are moving.
  bool get isMotion => this == moving || this == sorting;
}

/// Operating mode of the firmware's menu state machine (`SystemMode`).
///
/// ```text
///            ┌──A──▶ AUTO
/// STANDBY ───┼──M──▶ MANUAL_MENU ──1──▶ ARM_CONTROL
///    ▲       │          │  ▲     └──2──▶ MANUAL_SORT
///    └─0/EXIT┴──────────┘  └────BACK─────┘
/// ```
enum RobotMode {
  /// Not known (not connected, or a mode command failed).
  unknown('Unknown'),
  standby('Standby'),
  auto('Automatic mode'),
  manualMenu('Manual mode'),
  armControl('Robotic arm control'),
  manualSort('Manual sorting');

  const RobotMode(this.label);

  final String label;
}

/// Information about the device the app is currently linked to.
class ConnectedDeviceInfo {
  const ConnectedDeviceInfo({required this.name, required this.id, this.mtu});

  final String name;

  /// Platform identifier (MAC address on Android, UUID on iOS).
  final String id;

  /// Negotiated ATT MTU, when known.
  final int? mtu;
}
