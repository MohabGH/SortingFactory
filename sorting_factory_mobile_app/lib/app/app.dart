import 'package:flutter/material.dart';

import '../core/communication/communication_scope.dart';
import '../core/communication/robot_communication_service.dart';
import '../core/communication/robot_mode_synchronizer.dart';
import '../core/communication/unconfigured_communication_service.dart';
import '../core/constants/app_info.dart';
import '../core/navigation/app_page_id.dart';
import '../core/navigation/navigation_controller.dart';
import '../core/navigation/navigation_scope.dart';
import 'app_destinations.dart';
import 'app_shell.dart';
import 'theme/app_theme.dart';

/// Root widget of the application.
///
/// Owns the app-wide singletons (navigation state, the communication
/// service and the robot mode synchronizer) and exposes them to the widget
/// tree through inherited scopes.
class RobotArmApp extends StatefulWidget {
  const RobotArmApp({super.key, this.communicationService});

  /// Transport used to talk to the robot. `main.dart` passes a
  /// `BleCommunicationService`; tests can inject fakes. Defaults to the
  /// no-op [UnconfiguredCommunicationService].
  final RobotCommunicationService? communicationService;

  @override
  State<RobotArmApp> createState() => _RobotArmAppState();
}

class _RobotArmAppState extends State<RobotArmApp> {
  final NavigationController _navigation = NavigationController();
  late final RobotCommunicationService _communication =
      widget.communicationService ?? UnconfiguredCommunicationService();
  late final RobotModeSynchronizer _modeSync = RobotModeSynchronizer(
    service: _communication,
  );

  bool _inManualFlow = false;

  @override
  void initState() {
    super.initState();
    _navigation.addListener(_onPageChanged);
    _onPageChanged();
  }

  /// Keeps the ESP32 mode synced with the manual pages, returns to STANDBY
  /// (`0`) when leaving Manual Mode for Home / Automatic Mode so re-entering
  /// Manual Mode sends `M` again, and sends nothing on Home / Automatic /
  /// Settings otherwise.
  void _onPageChanged() {
    final destination = AppDestinations.byId(_navigation.current);
    if (destination.robotMode != null) {
      _inManualFlow = true;
      _modeSync.target = destination.robotMode;
    } else if (destination.id == AppPageId.home ||
        destination.id == AppPageId.automaticMode) {
      if (_inManualFlow) {
        _inManualFlow = false;
        _modeSync.exitToStandby();
      } else {
        _modeSync.target = null;
      }
    } else {
      // Settings: leave the ESP32 in its current mode without sending anything.
      _modeSync.target = null;
    }
  }

  @override
  void dispose() {
    _navigation.removeListener(_onPageChanged);
    _modeSync.dispose();
    _navigation.dispose();
    _communication.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CommunicationScope(
      service: _communication,
      child: RobotModeScope(
        synchronizer: _modeSync,
        child: NavigationScope(
          controller: _navigation,
          child: MaterialApp(
            title: AppInfo.name,
            debugShowCheckedModeBanner: false,
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: ThemeMode.system,
            home: const AppShell(),
          ),
        ),
      ),
    );
  }
}
