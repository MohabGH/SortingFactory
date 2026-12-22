import 'dart:async';

import 'communication_log.dart';
import 'connection_status.dart';
import 'robot_command.dart';
import 'robot_communication_service.dart';

/// Bluetooth radio/protocol selectable by the user when connecting to the ESP32.
enum BluetoothTransportKind {
  /// Bluetooth Classic Serial Port Profile (RFCOMM SPP) — matches `main.ino`.
  classicSerial(
    label: 'Bluetooth Serial',
    subtitle: 'Classic SPP · for main.ino (BluetoothSerial)',
  ),

  /// Bluetooth Low Energy (Nordic UART GATT) — matches `FinalManualModeP2.ino`.
  ble(
    label: 'Bluetooth BLE',
    subtitle: 'BLE UART · for FinalManualModeP2.ino (BLEDevice)',
  );

  const BluetoothTransportKind({required this.label, required this.subtitle});

  final String label;
  final String subtitle;
}

/// Facade [ScanningCommunicationService] that lets the user switch seamlessly
/// at runtime between **Bluetooth Serial (Classic SPP)** and **Bluetooth BLE**
/// while keeping a single shared [CommunicationLog] and `CommunicationScope`.
class SwitchableCommunicationService extends ScanningCommunicationService {
  SwitchableCommunicationService({
    required Map<BluetoothTransportKind, ScanningCommunicationService> services,
    required this.log,
    BluetoothTransportKind initialTransport =
        BluetoothTransportKind.classicSerial,
  }) : assert(services.containsKey(initialTransport)),
       _services = Map.unmodifiable(services),
       _selectedKind = initialTransport {
    _active.ensureInitialized();
    _active.addListener(_onActiveChanged);
  }

  final Map<BluetoothTransportKind, ScanningCommunicationService> _services;

  @override
  final CommunicationLog log;

  BluetoothTransportKind _selectedKind;
  bool _switching = false;
  bool _disposed = false;

  BluetoothTransportKind get selectedKind => _selectedKind;

  List<BluetoothTransportKind> get availableTransports =>
      _services.keys.toList(growable: false);

  bool get isSwitching => _switching;

  ScanningCommunicationService get _active => _services[_selectedKind]!;

  void _onActiveChanged() {
    if (!_disposed) notifyListeners();
  }

  /// Disconnects/stops scanning on the current transport and activates [kind].
  Future<void> selectTransport(BluetoothTransportKind kind) async {
    if (_disposed || _switching || kind == _selectedKind) return;
    final next = _services[kind];
    if (next == null) return;

    _switching = true;
    notifyListeners();

    final previous = _active;
    previous.removeListener(_onActiveChanged);
    try {
      if (previous.isScanning) {
        await previous.stopScan();
      }
      if (previous.isConnected ||
          previous.status == ConnectionStatus.connecting) {
        await previous.disconnect();
      }
    } catch (_) {}

    _selectedKind = kind;
    next.ensureInitialized();
    next.addListener(_onActiveChanged);
    _switching = false;
    log.info('Selected ${kind.label} (${kind.subtitle}).');
    if (!_disposed) notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Delegated RobotCommunicationService & ScanningCommunicationService members
  // ---------------------------------------------------------------------------

  @override
  String get transportName => _active.transportName;

  @override
  ConnectionStatus get status => _active.status;

  @override
  String? get statusMessage => _active.statusMessage;

  @override
  RobotActivity get activity => _active.activity;

  @override
  RobotMode get robotMode => _active.robotMode;

  @override
  bool get modeChangePending => _active.modeChangePending;

  @override
  int? get emergencySecondsRemaining => _active.emergencySecondsRemaining;

  @override
  ConnectedDeviceInfo? get connectedDevice => _active.connectedDevice;

  @override
  bool get isScanning => _active.isScanning;

  @override
  List<DiscoveredDevice> get discoveredDevices => _active.discoveredDevices;

  @override
  bool get canEnableAdapter => _active.canEnableAdapter;

  @override
  Future<void> connect() => _active.connect();

  @override
  Future<void> disconnect() => _active.disconnect();

  @override
  Future<void> send(RobotCommand command) => _active.send(command);

  @override
  Future<void> startScan({bool onlyRobots = true}) =>
      _active.startScan(onlyRobots: onlyRobots);

  @override
  Future<void> stopScan() => _active.stopScan();

  @override
  Future<void> connectTo(DiscoveredDevice device) => _active.connectTo(device);

  @override
  Future<void> enableAdapter() => _active.enableAdapter();

  @override
  void dispose() {
    _disposed = true;
    _active.removeListener(_onActiveChanged);
    for (final service in _services.values) {
      service.dispose();
    }
    log.dispose();
    super.dispose();
  }
}
