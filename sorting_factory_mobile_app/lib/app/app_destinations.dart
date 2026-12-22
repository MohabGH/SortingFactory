import 'package:flutter/material.dart';

import '../core/communication/connection_status.dart';
import '../core/laptop/laptop_protocol.dart';
import '../core/navigation/app_destination.dart';
import '../core/navigation/app_page_id.dart';
import '../features/arm_control/arm_control_page.dart';
import '../features/automatic_mode/auto_camera_stream_page.dart';
import '../features/automatic_mode/auto_mode_session_page.dart';
import '../features/automatic_mode/automatic_mode_page.dart';
import '../features/home/home_page.dart';
import '../features/manual_mode/manual_mode_page.dart';
import '../features/manual_sorting/manual_sorting_page.dart';
import '../features/settings/settings_page.dart';

/// Central registry of every page reachable from the drawer / home page.
///
/// To add a new feature:
///   1. Create its folder under `lib/features/<feature_name>/`.
///   2. Add a value to [AppPageId].
///   3. Register an [AppDestination] below.
/// The drawer, the home page shortcuts and the app bar title update
/// automatically.
abstract final class AppDestinations {
  static final List<AppDestination> all = List.unmodifiable(<AppDestination>[
    AppDestination(
      id: AppPageId.home,
      title: 'Home',
      icon: Icons.home_outlined,
      selectedIcon: Icons.home_rounded,
      group: DestinationGroup.general,
      builder: (_) => HomePage(shortcuts: homeShortcuts),
    ),
    AppDestination(
      id: AppPageId.manualMode,
      title: 'Manual Mode',
      description: 'Drive the joints yourself or sort objects into bins.',
      icon: Icons.back_hand_outlined,
      selectedIcon: Icons.back_hand_rounded,
      group: DestinationGroup.controlModes,
      showOnHome: true,
      parent: AppPageId.home,
      robotMode: RobotMode.manualMenu,
      builder: (_) => const ManualModePage(),
    ),
    AppDestination(
      id: AppPageId.armControl,
      title: 'Robotic Arm Control',
      description: 'Type an exact angle for each servo and send it.',
      icon: Icons.tune_outlined,
      selectedIcon: Icons.tune_rounded,
      group: DestinationGroup.controlModes,
      parent: AppPageId.manualMode,
      robotMode: RobotMode.armControl,
      builder: (_) => const ArmControlPage(),
    ),
    AppDestination(
      id: AppPageId.manualSorting,
      title: 'Manual Sorting',
      description: 'Pick a color, shape or material to sort into its bin.',
      icon: Icons.grid_view_outlined,
      selectedIcon: Icons.grid_view_rounded,
      group: DestinationGroup.controlModes,
      parent: AppPageId.manualMode,
      robotMode: RobotMode.manualSort,
      builder: (_) => const ManualSortingPage(),
    ),
    AppDestination(
      id: AppPageId.automaticMode,
      title: 'Automatic Mode',
      description:
          'Two-phone AI sorting: grid camera streamer & Shape / Color / Material controller.',
      icon: Icons.auto_awesome_outlined,
      selectedIcon: Icons.auto_awesome_rounded,
      group: DestinationGroup.controlModes,
      showOnHome: true,
      parent: AppPageId.home,
      builder: (_) => const AutomaticModePage(),
    ),
    AppDestination(
      id: AppPageId.autoCameraStream,
      title: 'Camera Streamer',
      description:
          'Stream live video (optional square grid + red center) with table-parallel tilt angle.',
      icon: Icons.videocam_outlined,
      selectedIcon: Icons.videocam_rounded,
      group: DestinationGroup.controlModes,
      parent: AppPageId.automaticMode,
      builder: (_) => const AutoCameraStreamPage(),
    ),
    AppDestination(
      id: AppPageId.autoShapeMode,
      title: AutoClassificationMode.shape.title,
      description: AutoClassificationMode.shape.description,
      icon: AutoClassificationMode.shape.icon,
      selectedIcon: AutoClassificationMode.shape.selectedIcon,
      group: DestinationGroup.controlModes,
      parent: AppPageId.automaticMode,
      robotMode: RobotMode.manualSort,
      builder: (_) =>
          const AutoModeSessionPage(mode: AutoClassificationMode.shape),
    ),
    AppDestination(
      id: AppPageId.autoColorMode,
      title: AutoClassificationMode.color.title,
      description: AutoClassificationMode.color.description,
      icon: AutoClassificationMode.color.icon,
      selectedIcon: AutoClassificationMode.color.selectedIcon,
      group: DestinationGroup.controlModes,
      parent: AppPageId.automaticMode,
      robotMode: RobotMode.manualSort,
      builder: (_) =>
          const AutoModeSessionPage(mode: AutoClassificationMode.color),
    ),
    AppDestination(
      id: AppPageId.autoMaterialMode,
      title: AutoClassificationMode.material.title,
      description: AutoClassificationMode.material.description,
      icon: AutoClassificationMode.material.icon,
      selectedIcon: AutoClassificationMode.material.selectedIcon,
      group: DestinationGroup.controlModes,
      parent: AppPageId.automaticMode,
      robotMode: RobotMode.manualSort,
      builder: (_) =>
          const AutoModeSessionPage(mode: AutoClassificationMode.material),
    ),
    AppDestination(
      id: AppPageId.settings,
      title: 'Settings',
      description: 'Connection, robot arm configuration and app info.',
      icon: Icons.settings_outlined,
      selectedIcon: Icons.settings_rounded,
      group: DestinationGroup.system,
      showOnHome: true,
      builder: (_) => const SettingsPage(),
    ),
  ]);

  /// Destinations displayed as cards on the home page.
  static List<AppDestination> get homeShortcuts =>
      all.where((d) => d.showOnHome).toList(growable: false);

  /// Sub-pages of [parent], in registration order.
  static List<AppDestination> childrenOf(AppPageId parent) =>
      all.where((d) => d.parent == parent).toList(growable: false);

  static AppDestination byId(AppPageId id) => all.firstWhere(
    (d) => d.id == id,
    orElse: () => throw StateError(
      'No AppDestination registered for $id. '
      'Add one to AppDestinations.all.',
    ),
  );
}
