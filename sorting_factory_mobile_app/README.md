# Robot Arm Controller (Flutter)

Mobile app for controlling the `SFRA_ESP` robotic arm (`Esp32-code/FinalManualModeP2.ino`) over Bluetooth Low Energy.

## Project structure

```
lib/
├── main.dart                     # Entry point (wires BleCommunicationService)
├── app/                          # App-level wiring
│   ├── app.dart                  # RobotArmApp: theme + scopes (navigation, communication, mode sync)
│   ├── app_shell.dart            # Single Scaffold with body switcher + global CommandDock
│   ├── app_destinations.dart     # Registry of every page (drawer + home cards read from here)
│   ├── theme/app_theme.dart
│   └── widgets/
│       ├── app_drawer.dart       # Hamburger menu
│       └── command_dock.dart     # Drop-up command window & emergency STOP/RESUME bar
├── core/                         # Feature-agnostic building blocks
│   ├── constants/                # App name, version, ...
│   ├── navigation/               # AppPageId, AppDestination, NavigationController/Scope
│   ├── communication/            # BLE service, SfraProtocol, SfraSession, RobotModeSynchronizer, log
│   └── robot/                    # ServoConfig, RobotArmConfig, SortItem
├── features/                     # One folder per feature / control mode
│   ├── home/
│   ├── manual_mode/              # Hub linking to Robotic Arm Control and Manual Sorting
│   ├── arm_control/              # Direct servo angle control + HOME
│   ├── manual_sorting/           # 3×3 sorting grid (Color / Shape / Material)
│   ├── automatic_mode/           # Placeholder for future AI sorting
│   └── settings/                 # BLE connection, scanner, robot config, protocol reference
└── shared/                       # Reusable UI pieces & command-sending helper
```

## Navigation & Firmware Mode Sync

There is only one page (`AppShell`). Selecting an item in the drawer or a
card on Home/Manual Mode calls `NavigationController.goTo(...)`, which swaps
the shell body. The drop-up `CommandDock` stays pinned at the bottom of every
screen.

`RobotModeSynchronizer` watches page changes and sends mode-switch commands
(`M`, `1`, `2`, `BACK`) when entering `Manual Mode`, `Robotic Arm Control`, or
`Manual Sorting`. Pages without a firmware mode (`Home`, `Automatic Mode`,
`Settings`) send nothing.

## Adjusting the arm

Edit `lib/core/robot/robot_arm_config.dart` to change servo display order,
names, channels, or angle limits.
