import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:sorting_factory_mobile_app/app/app.dart';
import 'package:sorting_factory_mobile_app/core/communication/ble_communication_service.dart';
import 'package:sorting_factory_mobile_app/core/communication/bluetooth_serial_communication_service.dart';
import 'package:sorting_factory_mobile_app/core/communication/communication_log.dart';
import 'package:sorting_factory_mobile_app/core/communication/switchable_communication_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final log = CommunicationLog();
  final defaultTransport = (!kIsWeb && Platform.isIOS)
      ? BluetoothTransportKind.ble
      : BluetoothTransportKind.classicSerial;

  runApp(
    RobotArmApp(
      communicationService: SwitchableCommunicationService(
        log: log,
        initialTransport: defaultTransport,
        services: {
          BluetoothTransportKind.classicSerial:
              BluetoothSerialCommunicationService(
                log: log,
                lazyInit:
                    defaultTransport != BluetoothTransportKind.classicSerial,
              ),
          BluetoothTransportKind.ble: BleCommunicationService(
            log: log,
            lazyInit: defaultTransport != BluetoothTransportKind.ble,
          ),
        },
      ),
    ),
  );
}
