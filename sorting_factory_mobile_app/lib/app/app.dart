import 'package:flutter/material.dart';

import '../core/communication/communication_scope.dart';
import '../core/communication/connection_status.dart';
import '../core/communication/robot_communication_service.dart';
import '../core/communication/robot_mode_synchronizer.dart';
import '../core/communication/unconfigured_communication_service.dart';
import '../core/constants/app_info.dart';
import '../core/laptop/auto_sorting_coordinator.dart';
import '../core/laptop/laptop_communication_service.dart';
import '../core/laptop/laptop_scope.dart';
import '../core/navigation/app_page_id.dart';
import '../core/navigation/navigation_controller.dart';
import '../core/navigation/navigation_scope.dart';
import 'app_destinations.dart';
import 'app_shell.dart';
import 'theme/app_theme.dart';

/// Root widget of the application.
///
/// Owns the app-wide singletons (navigation state, ESP32 communication
/// service, Laptop Wi-Fi communication service, robot mode synchronizer and
/// automatic sorting coordinator) and exposes them through inherited scopes.
class RobotArmApp extends StatefulWidget {
  const RobotArmApp({
    super.key,
    this.communicationService,
    this.laptopService,
    this.autoEspProfile,
  });

  /// Transport used to talk to the ESP32 microcontroller.
  final RobotCommunicationService? communicationService;

  /// Wi-Fi transport used by the Monitoring Phone to talk to the AI Laptop.
  final LaptopCommunicationService? laptopService;

  /// Optional override for how Automatic Mode commands the ESP32 (Slot 1 legacy
  /// manual-sort vs Slot 2 native `A` + `<Letter>,<X>,<Y>`).
  final AutoEspDispatchProfile? autoEspProfile;

  @override
  State<RobotArmApp> createState() => _RobotArmAppState();
}

class _RobotArmAppState extends State<RobotArmApp> {
  final NavigationController _navigation = NavigationController();
  late final RobotCommunicationService _communication =
      widget.communicationService ?? UnconfiguredCommunicationService();
  late final LaptopCommunicationService _laptop =
      widget.laptopService ??
      WebSocketLaptopCommunicationService(log: _communication.log);
  late final RobotModeSynchronizer _modeSync = RobotModeSynchronizer(
    service: _communication,
  );
  late final AutoSortingCoordinator _autoCoordinator = AutoSortingCoordinator(
    espService: _communication,
    laptopService: _laptop,
    espProfile: widget.autoEspProfile,
  );

  bool _inRobotFlow = false;

  @override
  void initState() {
    super.initState();
    _navigation.addListener(_onPageChanged);
    _onPageChanged();
  }

  /// Syncs both the ESP32 firmware mode and the Laptop AI mode with the
  /// visible destination.
  void _onPageChanged() {
    final destination = AppDestinations.byId(_navigation.current);
    _autoCoordinator.syncWithPage(destination.id);

    if (destination.robotMode != null) {
      _inRobotFlow = true;
      final effectiveMode = destination.robotMode == RobotMode.auto
          ? _autoCoordinator.requiredEspMode
          : destination.robotMode;
      _modeSync.target = effectiveMode;
    } else if (destination.id == AppPageId.home ||
        destination.id == AppPageId.automaticMode ||
        destination.id == AppPageId.autoCameraStream) {
      if (_inRobotFlow) {
        _inRobotFlow = false;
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
    _autoCoordinator.dispose();
    _modeSync.dispose();
    _navigation.dispose();
    _laptop.dispose();
    _communication.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CommunicationScope(
      service: _communication,
      child: LaptopScope(
        service: _laptop,
        child: AutoSortingScope(
          coordinator: _autoCoordinator,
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
        ),
      ),
    );
  }
}
