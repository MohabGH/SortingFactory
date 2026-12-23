import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sorting_factory_mobile_app/app/app.dart';
import 'package:sorting_factory_mobile_app/app/widgets/command_dock.dart';
import 'package:sorting_factory_mobile_app/core/communication/communication_log.dart';
import 'package:sorting_factory_mobile_app/core/communication/connection_status.dart';
import 'package:sorting_factory_mobile_app/core/communication/robot_command.dart';
import 'package:sorting_factory_mobile_app/core/communication/robot_communication_service.dart';
import 'package:sorting_factory_mobile_app/core/communication/sfra_protocol.dart';
import 'package:sorting_factory_mobile_app/core/communication/sfra_session.dart';
import 'package:sorting_factory_mobile_app/core/robot/sort_item.dart';
import 'package:sorting_factory_mobile_app/shared/widgets/feature_card.dart';

/// In-memory transport that behaves like the `FinalManualModeP2.ino` firmware.
class FakeRobotService extends RobotCommunicationService {
  FakeRobotService({bool connected = true, this.autoAckMode = true}) {
    session.addListener(notifyListeners);
    if (connected) {
      _status = ConnectionStatus.connected;
      session.start();
    }
  }

  final bool autoAckMode;

  @override
  final CommunicationLog log = CommunicationLog();
  late final SfraSession session = SfraSession(log: log);
  ConnectionStatus _status = ConnectionStatus.disconnected;
  final List<String> written = [];

  @override
  String get transportName => 'Fake';
  @override
  ConnectionStatus get status => _status;
  @override
  RobotActivity get activity => session.activity;
  @override
  RobotMode get robotMode => session.mode;
  @override
  bool get modeChangePending => session.modeChangePending;
  @override
  int? get emergencySecondsRemaining => session.emergencySecondsRemaining;
  @override
  ConnectedDeviceInfo? get connectedDevice => isConnected
      ? const ConnectedDeviceInfo(name: 'SFRA_ESP', id: 'AA:BB', mtu: 517)
      : null;

  @override
  Future<void> connect() async {
    _status = ConnectionStatus.connected;
    session.start();
    notifyListeners();
  }

  @override
  Future<void> disconnect() async {
    _status = ConnectionStatus.disconnected;
    session.stop();
    notifyListeners();
  }

  @override
  Future<void> send(RobotCommand command) async {
    final text = SfraProtocol.encode(command);
    if (!isConnected) throw const CommunicationException('Not connected');
    session.willSend(text);
    written.add(text);
    if (autoAckMode) {
      _autoReplyMode(text);
    }
  }

  void _autoReplyMode(String text) {
    final upper = text.trim().toUpperCase();
    if (upper == '0' || upper == 'EXIT') {
      reply('MODE:STANDBY');
    } else if (upper == 'BACK') {
      final next =
          (robotMode == RobotMode.armControl ||
              robotMode == RobotMode.manualSort)
          ? 'MODE:MANUAL_MENU'
          : 'MODE:STANDBY';
      reply(next);
    } else if (upper == 'A' || upper == 'AUTO') {
      reply('MODE:AUTO');
    } else if (upper == 'M' || upper == 'MANUAL') {
      reply('MODE:MANUAL_MENU');
    } else if (upper == '1' || upper == 'ARM') {
      reply('MODE:ARM_CONTROL');
    } else if (upper == '2' || upper == 'SORT') {
      reply('MODE:MANUAL_SORT');
    }
  }

  /// Simulates a notification from the ESP32.
  void reply(String text) => session.addBytes('$text\r\n'.codeUnits);

  @override
  void dispose() {
    session.dispose();
    log.dispose();
    super.dispose();
  }
}

void main() {
  group('SfraProtocol', () {
    test('encodes commands like FinalManualModeP2 expects', () {
      expect(
        SfraProtocol.encode(const SetServoAngleCommand(servoId: 2, angle: 45)),
        '2:45',
      );
      expect(
        SfraProtocol.encode(SetServoAnglesCommand({3: 10, 0: 90, 1: 180})),
        '0:90,1:180,3:10',
      );
      expect(SfraProtocol.encode(const HomeCommand()), 'H');
      expect(SfraProtocol.encode(const SortCommand(SortItem.red)), 'R');
      expect(SfraProtocol.encode(const SortCommand(SortItem.plastic)), 'L');
      expect(SfraProtocol.encode(const SortCommand(SortItem.metal)), 'Z');
      expect(
        SfraProtocol.encode(
          const AutoSortCommand(item: SortItem.metal, x: 1, y: -2),
        ),
        'Z,1,-2',
      );
      expect(
        SfraProtocol.encode(
          const AutoSortCommand(item: SortItem.red, x: 1.5, y: -0.25),
        ),
        'R,1.5,-0.25',
      );
      expect(SfraProtocol.encode(const EmergencyStopCommand()), 'E');
      expect(
        SfraProtocol.encode(const ClearEmergencyCommand()),
        'CLEAR EMERGENCY',
      );
      expect(SfraProtocol.encode(const ModeCommand('M')), 'M');
      expect(SfraProtocol.encode(const RawTextCommand('  0:1 ')), '0:1');
    });

    test('validateAngles mirrors parseCommand()', () {
      for (final ok in ['0:90', '0:90,5:0', ' 1 : 2 , 3:4 ', '0:90,']) {
        expect(SfraProtocol.validateAngles(ok), isNull, reason: ok);
      }
      for (final bad in [
        '',
        'hello',
        '6:90',
        '0:181',
        '0:-1',
        ':90',
        '0:',
        '0:9a',
        '0:90,,1:2',
        '0:90,1',
      ]) {
        expect(SfraProtocol.validateAngles(bad), isNotNull, reason: bad);
      }
    });

    test('classifies commands and replies', () {
      expect(SfraProtocol.classify('a'), SfraCommandKind.enterAuto);
      expect(SfraProtocol.classify('m'), SfraCommandKind.enterManual);
      expect(SfraProtocol.classify('1'), SfraCommandKind.selectArmControl);
      expect(SfraProtocol.classify('2'), SfraCommandKind.selectManualSort);
      expect(SfraProtocol.classify('z'), SfraCommandKind.sort);
      expect(SfraProtocol.classify('Z,1,-2'), SfraCommandKind.autoSort);
      expect(SfraProtocol.classify('stop'), SfraCommandKind.emergencyStop);
      expect(SfraProtocol.classify('0:90,4:120'), SfraCommandKind.angles);
      expect(SfraProtocol.parseMode('MODE:AUTO'), RobotMode.auto);
      expect(
        SfraProtocol.nextModeCommand(RobotMode.standby, RobotMode.auto),
        'A',
      );
      expect(
        SfraProtocol.nextModeCommand(RobotMode.auto, RobotMode.standby),
        '0',
      );

      expect(SfraProtocol.parseResponse('Moving...'), DeviceResponse.moving);
      expect(SfraProtocol.parseResponse('SORTING...'), DeviceResponse.sorting);
      expect(SfraProtocol.parseResponse('DONE'), DeviceResponse.done);
      expect(SfraProtocol.parseResponse('SORT_DONE'), DeviceResponse.sortDone);
      expect(SfraProtocol.parseResponse('BUSY'), DeviceResponse.busy);
      expect(
        SfraProtocol.parseResponse('MODE:ARM_CONTROL'),
        DeviceResponse.mode,
      );
      expect(
        SfraProtocol.parseResponse('EMERGENCY_STOPPED'),
        DeviceResponse.emergencyStopped,
      );
      expect(
        SfraProtocol.parseResponse('ERROR, Try again'),
        DeviceResponse.error,
      );
      expect(SfraProtocol.parseResponse('hi'), DeviceResponse.unknown);
    });
  });

  group('SfraSession', () {
    test('splits CRLF lines across notifications and tracks activity', () {
      final log = CommunicationLog();
      final session = SfraSession(log: log)..start();
      expect(session.mode, RobotMode.standby);

      session.willSend('M');
      session.addBytes('MODE:MANUAL_MENU\r\n'.codeUnits);
      expect(session.mode, RobotMode.manualMenu);
      expect(session.activity, RobotActivity.idle);

      session.willSend('0:90');
      expect(session.activity, RobotActivity.awaitingResponse);

      session.addBytes('Mov'.codeUnits);
      session.addBytes('ing...\r\nDO'.codeUnits);
      expect(session.activity, RobotActivity.moving);
      session.addBytes('NE\r\n'.codeUnits);
      expect(session.activity, RobotActivity.idle);

      session.dispose();
    });

    test('tracks sorting and emergency stop / clear lifecycle', () {
      final session = SfraSession(log: CommunicationLog())..start();
      session.willSend('R');
      session.addBytes('SORTING...\r\n'.codeUnits);
      expect(session.activity, RobotActivity.sorting);

      session.willSend('E');
      session.addBytes('EMERGENCY_STOPPED\r\n'.codeUnits);
      expect(session.activity, RobotActivity.emergency);

      session.willSend('CLEAR EMERGENCY');
      session.addBytes('EMERGENCY_CLEARED\r\n'.codeUnits);
      expect(session.activity, RobotActivity.sorting);

      session.addBytes('SORT_DONE\r\n'.codeUnits);
      expect(session.activity, RobotActivity.idle);
      session.dispose();
    });

    test('emergency stop from idle returns cleanly to idle on clear', () {
      final session = SfraSession(log: CommunicationLog())..start();
      expect(session.activity, RobotActivity.idle);

      session.willSend('E');
      session.addBytes('EMERGENCY_STOPPED\r\n'.codeUnits);
      expect(session.activity, RobotActivity.emergency);

      session.willSend('CLEAR EMERGENCY');
      session.addBytes('EMERGENCY_CLEARED\r\n'.codeUnits);
      expect(session.activity, RobotActivity.idle);

      // FinalManualModeP2 also sends DONE right after; it stays idle.
      session.addBytes('DONE\r\n'.codeUnits);
      expect(session.activity, RobotActivity.idle);
      session.dispose();
    });

    test('SORT_RESUMED restores manualSort mode and sorting activity', () {
      final session = SfraSession(log: CommunicationLog())..start();
      session.addBytes('SORT_RESUMED\r\n'.codeUnits);
      expect(session.mode, RobotMode.manualSort);
      expect(session.activity, RobotActivity.sorting);
      session.addBytes('SORT_DONE\r\n'.codeUnits);
      expect(session.activity, RobotActivity.idle);
      session.dispose();
    });

    test('double stop while awaitingResponse preserves motion state', () {
      final session = SfraSession(log: CommunicationLog())..start();
      session.willSend('0:90');
      session.addBytes('Moving...\r\n'.codeUnits);
      expect(session.activity, RobotActivity.moving);

      session.willSend('E');
      session.willSend('E');
      session.addBytes('EMERGENCY_STOPPED\r\n'.codeUnits);
      expect(session.activity, RobotActivity.emergency);

      session.willSend('CLEAR EMERGENCY');
      session.addBytes('EMERGENCY_CLEARED\r\n'.codeUnits);
      expect(session.activity, RobotActivity.moving);
      session.dispose();
    });

    test('times out when the robot stays silent', () async {
      final log = CommunicationLog();
      final session = SfraSession(
        log: log,
        ackTimeout: const Duration(milliseconds: 20),
      )..start();
      session.willSend('0:90');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(session.activity, RobotActivity.idle);
      expect(log.entries.last.direction, LogDirection.error);
      session.dispose();
    });
  });

  group('App modes, sorting grid & global command dock', () {
    Future<FakeRobotService> startApp(
      WidgetTester tester, {
      bool connected = true,
    }) async {
      final service = FakeRobotService(connected: connected);
      await tester.pumpWidget(RobotArmApp(communicationService: service));
      await tester.pumpAndSettle();
      return service;
    }

    Future<void> openFromDrawer(WidgetTester tester, String label) async {
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      final target = find.descendant(
        of: find.byType(NavigationDrawer),
        matching: find.text(label),
      );
      await tester.scrollUntilVisible(
        target,
        100,
        scrollable: find.descendant(
          of: find.byType(NavigationDrawer),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    testWidgets(
      'Home, Automatic Mode and Settings send nothing; Manual modes sync & re-enter sends M',
      (tester) async {
        final service = await startApp(tester);
        expect(service.written, isEmpty);

        await tester.tap(find.widgetWithText(FeatureCard, 'Automatic Mode'));
        await tester.pumpAndSettle();
        expect(service.written, isEmpty);

        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        await openFromDrawer(tester, 'Settings');
        expect(service.written, isEmpty);

        await openFromDrawer(tester, 'Manual Mode');
        expect(service.written, ['M']);
        expect(service.robotMode, RobotMode.manualMenu);

        await tester.tap(
          find.widgetWithText(FeatureCard, 'Robotic Arm Control'),
        );
        await tester.pumpAndSettle();
        expect(service.written, ['M', '1']);
        expect(service.robotMode, RobotMode.armControl);

        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(service.written, ['M', '1', 'BACK']);
        expect(service.robotMode, RobotMode.manualMenu);

        await tester.tap(find.widgetWithText(FeatureCard, 'Manual Sorting'));
        await tester.pumpAndSettle();
        expect(service.written, ['M', '1', 'BACK', '2']);
        expect(service.robotMode, RobotMode.manualSort);

        // Going back to Manual Mode sends BACK, then Back to Home sends 0;
        // re-entering Manual Mode sends M again.
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(service.written, ['M', '1', 'BACK', '2', 'BACK', '0']);
        expect(service.robotMode, RobotMode.standby);

        await tester.tap(find.widgetWithText(FeatureCard, 'Manual Mode'));
        await tester.pumpAndSettle();
        expect(service.written, ['M', '1', 'BACK', '2', 'BACK', '0', 'M']);
        expect(service.robotMode, RobotMode.manualMenu);
      },
    );

    testWidgets(
      'Emergency Stop freezes with 30s countdown and resumes or times out',
      (tester) async {
        final service = await startApp(tester);
        await tester.tap(find.widgetWithText(FeatureCard, 'Manual Mode'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(FeatureCard, 'Robotic Arm Control'),
        );
        await tester.pumpAndSettle();
        service.written.clear();

        // Start a servo movement, then trigger Emergency Stop from the pinned bar.
        await tester.tap(find.text('Send all'));
        await tester.pump();
        service.reply('Moving...');
        await tester.pump();
        expect(service.activity, RobotActivity.moving);

        await tester.tap(find.text('EMERGENCY STOP'));
        await tester.pump();
        expect(service.written.last, 'E');
        service.reply('EMERGENCY_STOPPED');
        await tester.pump();

        expect(service.activity, RobotActivity.emergency);
        expect(find.text('EMERGENCY STOP ACTIVE'), findsOneWidget);
        expect(find.text('E-STOP 30s'), findsOneWidget);
        expect(find.textContaining('30s'), findsWidgets);

        // Countdown ticks down every second.
        await tester.pump(const Duration(seconds: 5));
        expect(find.text('E-STOP 25s'), findsOneWidget);

        // Resume via CLEAR EMERGENCY continues the interrupted move until DONE.
        await tester.tap(find.text('Clear emergency & resume'));
        await tester.pump();
        expect(service.written.last, 'CLEAR EMERGENCY');
        service.reply('EMERGENCY_CLEARED');
        await tester.pump();
        expect(service.activity, RobotActivity.moving);

        service.reply('DONE');
        await tester.pump();
        expect(service.activity, RobotActivity.idle);

        // Trigger another Emergency Stop and simulate the 30s auto-HOME timeout.
        await tester.tap(find.text('EMERGENCY STOP'));
        await tester.pump();
        service.reply('EMERGENCY_STOPPED');
        await tester.pump();
        expect(service.activity, RobotActivity.emergency);

        service.reply('EMERGENCY_TIMEOUT -> Returning HOME');
        await tester.pump();
        expect(service.activity, RobotActivity.moving);
        expect(service.emergencySecondsRemaining, isNull);

        service.reply('DONE');
        await tester.pump();
        expect(service.activity, RobotActivity.idle);
      },
    );

    testWidgets('Manual Sorting displays 3x3 grid and sends P2 commands', (
      tester,
    ) async {
      final service = await startApp(tester);
      await openFromDrawer(tester, 'Manual Sorting');
      service.written.clear();

      for (final label in [
        'RED',
        'BLUE',
        'GREEN',
        'SQUARE',
        'TRIANGLE',
        'CIRCLE',
        'PAPER',
        'PLASTIC',
        'METAL',
      ]) {
        await tester.scrollUntilVisible(
          find.text(label),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text(label), findsOneWidget);
      }

      await tester.ensureVisible(find.text('METAL'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('METAL'));
      await tester.pump();
      expect(service.written, ['Z']);
      service.reply('SORTING...');
      service.reply('SORT_DONE');
      await tester.pump();

      await tester.ensureVisible(find.text('PLASTIC'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('PLASTIC'));
      await tester.pump();
      expect(service.written, ['Z', 'L']);
      service.reply('SORTING...');
      service.reply('SORT_DONE');
      await tester.pump();

      await tester.scrollUntilVisible(
        find.text('Return arm HOME'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Return arm HOME'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Return arm HOME'));
      await tester.pump();
      expect(service.written, ['Z', 'L', 'H']);
    });

    testWidgets('global command dock works from any page', (tester) async {
      final service = await startApp(tester);
      expect(find.byType(CommandDock), findsOneWidget);

      // Expand the dock directly on the Home page.
      await tester.tap(find.byTooltip('Show command window'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const ValueKey('console-input')), 'M');
      await tester.pump();
      await tester.tap(find.byTooltip('Send command'));
      await tester.pump();
      expect(service.written, ['M']);
      expect(find.textContaining('MODE:MANUAL_MENU'), findsOneWidget);

      // Emergency STOP / RESUME button on the dock bar.
      await tester.tap(find.text('STOP'));
      await tester.pump();
      expect(service.written, ['M', 'E']);
      service.reply('EMERGENCY_STOPPED');
      await tester.pump();
      expect(find.text('RESUME'), findsOneWidget);
      expect(find.text('E-STOP 30s'), findsOneWidget);

      // Open log menu and clear.
      await tester.tap(find.byTooltip('Log options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear log'));
      await tester.pumpAndSettle();
      expect(service.log.isEmpty, isTrue);
    });

    testWidgets('warns when sending while disconnected', (tester) async {
      await startApp(tester, connected: false);
      await openFromDrawer(tester, 'Robotic Arm Control');
      expect(find.text('Connect'), findsOneWidget);
      expect(find.text('EMERGENCY STOP'), findsOneWidget);

      await tester.tap(find.text('EMERGENCY STOP'));
      await tester.pump();
      expect(
        find.textContaining('Connect first to use Emergency Stop'),
        findsOneWidget,
      );

      await tester.tap(find.text('Send all'));
      await tester.pump();
      expect(find.textContaining('Not connected'), findsWidgets);
    });

    testWidgets('fits narrow 360x640 phone screens without overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await startApp(tester);
      await tester.tap(find.byTooltip('Show command window'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.widgetWithText(FeatureCard, 'Manual Mode'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(
        find.widgetWithText(FeatureCard, 'Manual Mode'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FeatureCard, 'Manual Mode'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.widgetWithText(FeatureCard, 'Robotic Arm Control'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FeatureCard, 'Robotic Arm Control'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.widgetWithText(FeatureCard, 'Manual Sorting'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FeatureCard, 'Manual Sorting'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    });
  });
}
