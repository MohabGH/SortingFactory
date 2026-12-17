import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sorting_factory_mobile_app/app/app.dart';
import 'package:sorting_factory_mobile_app/core/communication/bluetooth_serial_communication_service.dart';
import 'package:sorting_factory_mobile_app/core/communication/communication_log.dart';
import 'package:sorting_factory_mobile_app/core/communication/connection_status.dart';
import 'package:sorting_factory_mobile_app/core/communication/robot_command.dart';
import 'package:sorting_factory_mobile_app/core/communication/robot_communication_service.dart';
import 'package:sorting_factory_mobile_app/core/communication/sfra_protocol.dart';
import 'package:sorting_factory_mobile_app/core/communication/sfra_session.dart';
import 'package:sorting_factory_mobile_app/core/communication/switchable_communication_service.dart';
import 'package:sorting_factory_mobile_app/core/robot/sort_item.dart';
import 'package:sorting_factory_mobile_app/shared/widgets/feature_card.dart';

class FakeBluetoothSerialPlatform implements BluetoothSerialPlatform {
  final StreamController<Map<Object?, Object?>> controller =
      StreamController<Map<Object?, Object?>>.broadcast();
  final List<String> writtenPayloads = [];
  String adapterState = 'on';
  bool connected = false;
  String? connectedAddress;

  @override
  bool get isPlatformSupported => true;

  @override
  Stream<Map<Object?, Object?>> get events => controller.stream;

  @override
  Future<String> getAdapterState() async => adapterState;

  @override
  Future<void> requestEnable() async {
    adapterState = 'on';
    controller.add({'type': 'adapterState', 'state': 'on'});
  }

  @override
  Future<void> startScan({required Duration timeout}) async {
    controller.add({'type': 'scanState', 'scanning': true});
    controller.add({
      'type': 'scanDevice',
      'id': '24:6F:28:AA:BB:CC',
      'name': SfraProtocol.deviceName,
      'rssi': -45,
      'bonded': true,
    });
  }

  @override
  Future<void> stopScan() async {
    controller.add({'type': 'scanState', 'scanning': false});
  }

  @override
  Future<Map<Object?, Object?>> connect(String address) async {
    connected = true;
    connectedAddress = address;
    return {'name': SfraProtocol.deviceName, 'id': address};
  }

  @override
  Future<void> disconnect() async {
    connected = false;
    connectedAddress = null;
  }

  @override
  Future<void> write(Uint8List bytes) async {
    writtenPayloads.add(ascii.decode(bytes));
  }

  void emitEspReply(String line) {
    controller.add({
      'type': 'rxBytes',
      'bytes': Uint8List.fromList(ascii.encode('$line\r\n')),
    });
  }

  void dispose() {
    controller.close();
  }
}

class FakeScanningTransport extends ScanningCommunicationService {
  FakeScanningTransport({required this.name, required this.log}) {
    _session.addListener(notifyListeners);
  }

  final String name;
  @override
  final CommunicationLog log;
  late final SfraSession _session = SfraSession(log: log);

  ConnectionStatus _status = ConnectionStatus.disconnected;
  bool _scanning = false;
  int disconnectCalls = 0;

  @override
  String get transportName => name;

  @override
  ConnectionStatus get status => _status;

  @override
  RobotActivity get activity => _session.activity;

  @override
  RobotMode get robotMode => _session.mode;

  @override
  bool get modeChangePending => _session.modeChangePending;

  @override
  ConnectedDeviceInfo? get connectedDevice => isConnected
      ? const ConnectedDeviceInfo(name: 'SFRA_ESP', id: '11:22:33:44:55:66')
      : null;

  @override
  bool get isScanning => _scanning;

  @override
  List<DiscoveredDevice> get discoveredDevices => const [
    DiscoveredDevice(
      id: '11:22:33:44:55:66',
      name: 'SFRA_ESP',
      rssi: -50,
      isRobot: true,
      isPaired: true,
    ),
  ];

  @override
  bool get canEnableAdapter => true;

  @override
  Future<void> connect() async {
    _status = ConnectionStatus.connected;
    _session.start();
    notifyListeners();
  }

  @override
  Future<void> connectTo(DiscoveredDevice device) => connect();

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    _status = ConnectionStatus.disconnected;
    _session.stop();
    notifyListeners();
  }

  @override
  Future<void> enableAdapter() async {}

  @override
  Future<void> send(RobotCommand command) async {
    final text = SfraProtocol.encode(command);
    _session.willSend(text);
  }

  @override
  Future<void> startScan({bool onlyRobots = true}) async {
    _scanning = true;
    notifyListeners();
  }

  @override
  Future<void> stopScan() async {
    _scanning = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _session.dispose();
    super.dispose();
  }
}

void main() {
  group('BluetoothSerialCommunicationService (main.ino SPP)', () {
    test('discovers paired SFRA_ESP, connects, frames CRLF commands & parses main.ino replies', () async {
      final platform = FakeBluetoothSerialPlatform();
      addTearDown(platform.dispose);

      final service = BluetoothSerialCommunicationService(platform: platform);
      addTearDown(service.dispose);
      await Future<void>.delayed(Duration.zero);

      expect(service.status, ConnectionStatus.disconnected);

      // Connect finds the paired SFRA_ESP device automatically.
      await service.connect();
      expect(service.isConnected, isTrue);
      expect(service.connectedDevice?.id, '24:6F:28:AA:BB:CC');
      expect(service.discoveredDevices.first.isPaired, isTrue);

      // Commands end with \r\n so main.ino's readBTData() finishes immediately.
      await service.send(const ModeCommand('M'));
      expect(platform.writtenPayloads.last, 'M\r\n');
      platform.emitEspReply('MODE:MANUAL_MENU');
      await Future<void>.delayed(Duration.zero);
      expect(service.robotMode, RobotMode.manualMenu);

      await service.send(const ModeCommand('2'));
      platform.emitEspReply('MODE:MANUAL_SORT');
      await Future<void>.delayed(Duration.zero);
      expect(service.robotMode, RobotMode.manualSort);

      await service.send(const SortCommand(SortItem.red));
      expect(platform.writtenPayloads.last, 'R\r\n');
      platform.emitEspReply('SORTING...');
      await Future<void>.delayed(Duration.zero);
      expect(service.activity, RobotActivity.sorting);

      // Verify main.ino's emergency replies ("LOCKED:SEND CLEAR", "EMERGENCY_TIMEOUT").
      await service.send(const EmergencyStopCommand());
      expect(platform.writtenPayloads.last, 'E\r\n');
      platform.emitEspReply('EMERGENCY_STOPPED');
      await Future<void>.delayed(Duration.zero);
      expect(service.activity, RobotActivity.emergency);

      await service.send(const HomeCommand());
      platform.emitEspReply('LOCKED:SEND CLEAR');
      await Future<void>.delayed(Duration.zero);
      expect(service.activity, RobotActivity.emergency);

      platform.emitEspReply('EMERGENCY_TIMEOUT');
      await Future<void>.delayed(Duration.zero);
      expect(service.activity, RobotActivity.moving);

      platform.emitEspReply('DONE');
      await Future<void>.delayed(Duration.zero);
      expect(service.activity, RobotActivity.idle);
    });
  });

  group('SwitchableCommunicationService & Settings UI', () {
    testWidgets('lets user switch between Bluetooth Serial and Bluetooth BLE without overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final log = CommunicationLog();
      final serial = FakeScanningTransport(
        name: 'Bluetooth Serial (Classic SPP)',
        log: log,
      );
      final ble = FakeScanningTransport(
        name: 'Bluetooth Low Energy',
        log: log,
      );
      final switchable = SwitchableCommunicationService(
        log: log,
        initialTransport: BluetoothTransportKind.classicSerial,
        services: {
          BluetoothTransportKind.classicSerial: serial,
          BluetoothTransportKind.ble: ble,
        },
      );

      await tester.pumpWidget(RobotArmApp(communicationService: switchable));
      await tester.pumpAndSettle();

      // Open Settings page.
      final settingsCard = find.widgetWithText(FeatureCard, 'Settings');
      await tester.scrollUntilVisible(
        settingsCard,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(settingsCard);
      await tester.pumpAndSettle();
      await tester.tap(settingsCard);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('Bluetooth Serial (Classic SPP)'), findsOneWidget);
      expect(find.textContaining('main.ino'), findsOneWidget);

      // Connect on Serial, then switch to Bluetooth BLE -> Serial disconnects cleanly.
      await serial.connect();
      await tester.pumpAndSettle();
      expect(switchable.isConnected, isTrue);

      await tester.tap(find.text('Bluetooth BLE'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(serial.disconnectCalls, 1);
      expect(switchable.selectedKind, BluetoothTransportKind.ble);
      expect(find.text('Bluetooth Low Energy'), findsOneWidget);
      expect(find.textContaining('FinalManualModeP2.ino'), findsWidgets);
    });
  });
}
