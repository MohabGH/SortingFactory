import 'package:flutter/material.dart';

import '../../app/app_destinations.dart';
import '../../core/laptop/auto_sorting_coordinator.dart';
import '../../core/navigation/app_page_id.dart';
import '../../core/navigation/navigation_scope.dart';
import '../../shared/robot_actions.dart';
import '../../shared/widgets/feature_card.dart';
import '../../shared/widgets/page_body.dart';
import '../../shared/widgets/responsive_grid.dart';
import '../../shared/widgets/section_header.dart';
import 'widgets/laptop_connection_card.dart';

/// Automatic Mode Hub supporting the two-phone setup:
///  * **Phone 1 (Camera Streamer)**: streams the camera feed overlaid with
///    uniform squares and a red middle square `(0, 0)` over a browser URL.
///  * **Phone 2 (Monitoring & Control)**: connects to the ESP32 (Bluetooth)
///    and the Laptop (Wi-Fi), activates **Shape**, **Color**, or **Material**
///    AI models, relays sort commands & completion signals, and monitors logs.
class AutomaticModePage extends StatelessWidget {
  const AutomaticModePage({super.key});

  @override
  Widget build(BuildContext context) {
    final cameraDest = AppDestinations.byId(AppPageId.autoCameraStream);
    final aiModes = [
      AppDestinations.byId(AppPageId.autoShapeMode),
      AppDestinations.byId(AppPageId.autoColorMode),
      AppDestinations.byId(AppPageId.autoMaterialMode),
    ];

    final scheme = Theme.of(context).colorScheme;
    final coordinator = AutoSortingScope.of(context);

    return Column(
      children: [
        Expanded(
          child: PageBody(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                const SectionHeader('Camera phone (video stream)'),
                FeatureCard(
                  icon: cameraDest.selectedIcon ?? cameraDest.icon,
                  title: cameraDest.title,
                  description: cameraDest.description,
                  onTap: () => NavigationScope.read(context).goTo(cameraDest.id),
                ),
                const SectionHeader('Monitoring phone · Laptop Wi-Fi'),
                const LaptopConnectionCard(),
                const SectionHeader('Monitoring phone · AI sorting modes'),
                ResponsiveGrid(
                  children: [
                    for (final mode in aiModes)
                      FeatureCard(
                        icon: mode.selectedIcon ?? mode.icon,
                        title: mode.title,
                        description: mode.description,
                        onTap: () => NavigationScope.read(context).goTo(mode.id),
                      ),
                  ],
                ),
                const SectionHeader('Protocol reference'),
                const LaptopProtocolGuideCard(),
              ],
            ),
          ),
        ),
        Material(
          color: scheme.surfaceContainer,
          child: PageBody(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const ValueKey('auto-hub-home-button'),
                  onPressed: () => sendHomeFromAutomaticHub(
                    context,
                    workingMode: coordinator.requiredEspMode,
                  ),
                  icon: const Icon(Icons.home_rounded),
                  label: const Text('Return arm HOME'),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
