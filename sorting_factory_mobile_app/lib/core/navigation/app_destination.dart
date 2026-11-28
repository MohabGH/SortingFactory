import 'package:flutter/widgets.dart';

import '../communication/connection_status.dart';
import 'app_page_id.dart';

/// Groups destinations into sections in the drawer and on the home page.
/// Sections are displayed in declaration order.
enum DestinationGroup {
  general('General'),
  controlModes('Control modes'),
  system('System');

  const DestinationGroup(this.label);

  final String label;
}

/// Describes a page that can be displayed by the app shell.
@immutable
class AppDestination {
  const AppDestination({
    required this.id,
    required this.title,
    required this.icon,
    required this.builder,
    this.selectedIcon,
    this.description,
    this.group = DestinationGroup.general,
    this.showOnHome = false,
    this.parent,
    this.robotMode,
  });

  final AppPageId id;
  final String title;
  final IconData icon;
  final IconData? selectedIcon;

  /// Short text shown on the home page / mode cards.
  final String? description;

  final DestinationGroup group;

  /// Whether a shortcut card for this destination appears on the home page.
  final bool showOnHome;

  /// Page the back button returns to (`null` = home).
  final AppPageId? parent;

  /// Firmware mode this page needs. The app switches the ESP32 to it when
  /// the page is shown; `null` means the page sends no mode command.
  final RobotMode? robotMode;

  /// Builds the page body. Pages must NOT contain their own [Scaffold]
  /// app bar or drawer; the shell provides those.
  final WidgetBuilder builder;
}
