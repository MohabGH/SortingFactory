import 'package:flutter/material.dart';

import '../../app/app_destinations.dart';
import '../../core/communication/connection_status.dart';
import '../../core/navigation/app_page_id.dart';
import '../../core/navigation/navigation_scope.dart';
import '../../shared/widgets/emergency_stop_bar.dart';
import '../../shared/widgets/feature_card.dart';
import '../../shared/widgets/page_body.dart';
import '../../shared/widgets/responsive_grid.dart';
import '../../shared/widgets/robot_status_banner.dart';
import '../../shared/widgets/section_header.dart';

/// Manual Mode hub: lets the user pick one of the two manual sub-modes.
///
/// Showing this page puts the firmware in MANUAL_MENU (`M` from STANDBY,
/// `BACK` from a sub-mode), from where `1` / `2` select the sub-modes.
class ManualModePage extends StatelessWidget {
  const ManualModePage({super.key});

  @override
  Widget build(BuildContext context) {
    final modes = AppDestinations.childrenOf(AppPageId.manualMode);

    return Column(
      children: [
        const EmergencyStopBar(),
        Expanded(
          child: PageBody(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                const RobotStatusBanner(
                  requiredMode: RobotMode.manualMenu,
                  readyMessage: 'Choose how you want to control the arm.',
                ),
                const SectionHeader('Manual modes'),
                ResponsiveGrid(
                  children: [
                    for (final mode in modes)
                      FeatureCard(
                        icon: mode.selectedIcon ?? mode.icon,
                        title: mode.title,
                        description: mode.description,
                        onTap: () =>
                            NavigationScope.read(context).goTo(mode.id),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
