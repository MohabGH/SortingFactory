import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sorting_factory_mobile_app/app/app.dart';
import 'package:sorting_factory_mobile_app/features/arm_control/arm_control_page.dart';
import 'package:sorting_factory_mobile_app/features/automatic_mode/automatic_mode_page.dart';
import 'package:sorting_factory_mobile_app/features/home/home_page.dart';
import 'package:sorting_factory_mobile_app/features/manual_mode/manual_mode_page.dart';
import 'package:sorting_factory_mobile_app/features/manual_sorting/manual_sorting_page.dart';
import 'package:sorting_factory_mobile_app/features/settings/settings_page.dart';
import 'package:sorting_factory_mobile_app/shared/widgets/feature_card.dart';

Future<void> _selectFromDrawer(WidgetTester tester, String label) async {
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

void main() {
  testWidgets('starts on the home page with top-level shortcuts', (
    tester,
  ) async {
    await tester.pumpWidget(const RobotArmApp());
    expect(find.byType(HomePage), findsOneWidget);
    expect(find.widgetWithText(FeatureCard, 'Manual Mode'), findsOneWidget);
    expect(find.widgetWithText(FeatureCard, 'Automatic Mode'), findsOneWidget);
    expect(find.widgetWithText(FeatureCard, 'Settings'), findsOneWidget);
    expect(
      find.widgetWithText(FeatureCard, 'Robotic Arm Control'),
      findsNothing,
    );
    expect(find.widgetWithText(FeatureCard, 'Manual Sorting'), findsNothing);
  });

  testWidgets('manual mode leads to arm control and manual sorting', (
    tester,
  ) async {
    await tester.pumpWidget(const RobotArmApp());

    await tester.tap(find.widgetWithText(FeatureCard, 'Manual Mode'));
    await tester.pumpAndSettle();
    expect(find.byType(ManualModePage), findsOneWidget);
    expect(
      find.widgetWithText(FeatureCard, 'Robotic Arm Control'),
      findsOneWidget,
    );
    expect(find.widgetWithText(FeatureCard, 'Manual Sorting'), findsOneWidget);

    await tester.tap(find.widgetWithText(FeatureCard, 'Robotic Arm Control'));
    await tester.pumpAndSettle();
    expect(find.byType(ArmControlPage), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(ManualModePage), findsOneWidget);

    await tester.tap(find.widgetWithText(FeatureCard, 'Manual Sorting'));
    await tester.pumpAndSettle();
    expect(find.byType(ManualSortingPage), findsOneWidget);
  });

  testWidgets(
    'Manual Mode and Automatic Mode show a back button instead of burger menu',
    (tester) async {
      await tester.pumpWidget(const RobotArmApp());
      expect(find.byTooltip('Open navigation menu'), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);

      await tester.tap(find.widgetWithText(FeatureCard, 'Manual Mode'));
      await tester.pumpAndSettle();
      expect(find.byType(ManualModePage), findsOneWidget);
      expect(find.byType(BackButton), findsOneWidget);
      expect(find.byTooltip('Open navigation menu'), findsNothing);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byType(HomePage), findsOneWidget);
      expect(find.byTooltip('Open navigation menu'), findsOneWidget);

      await tester.tap(find.widgetWithText(FeatureCard, 'Automatic Mode'));
      await tester.pumpAndSettle();
      expect(find.byType(AutomaticModePage), findsOneWidget);
      expect(find.byType(BackButton), findsOneWidget);
      expect(find.byTooltip('Open navigation menu'), findsNothing);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byType(HomePage), findsOneWidget);
    },
  );

  testWidgets('drawer substitutes the page body', (tester) async {
    await tester.pumpWidget(const RobotArmApp());

    await _selectFromDrawer(tester, 'Manual Mode');
    expect(find.byType(ManualModePage), findsOneWidget);
    expect(find.byType(HomePage), findsNothing);
    expect(find.byType(NavigationDrawer), findsNothing);

    // Return home via BackButton where the drawer icon lives, then go to Auto.
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await _selectFromDrawer(tester, 'Automatic Mode');
    expect(find.byType(AutomaticModePage), findsOneWidget);
    expect(find.byType(ManualModePage), findsNothing);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await _selectFromDrawer(tester, 'Settings');
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byType(AutomaticModePage), findsNothing);
    expect(find.byTooltip('Open navigation menu'), findsOneWidget);
  });

  testWidgets('selecting the current page only closes the drawer', (
    tester,
  ) async {
    await tester.pumpWidget(const RobotArmApp());
    await _selectFromDrawer(tester, 'Settings');
    await _selectFromDrawer(tester, 'Settings');

    expect(find.byType(NavigationDrawer), findsNothing);
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('home cards open their feature', (tester) async {
    await tester.pumpWidget(const RobotArmApp());
    await tester.tap(find.widgetWithText(FeatureCard, 'Settings'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets(
    'arm control orders servos 0..5 with Wrist pitch (#3) before Wrist roll (#4)',
    (tester) async {
      await tester.pumpWidget(const RobotArmApp());
      await _selectFromDrawer(tester, 'Robotic Arm Control');

      expect(find.widgetWithText(CircleAvatar, '0'), findsOneWidget);
      expect(find.widgetWithText(CircleAvatar, '1'), findsOneWidget);
      expect(find.widgetWithText(CircleAvatar, '2'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Gripper'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      final pitchY = tester.getTopLeft(find.text('Wrist pitch')).dy;
      final rollY = tester.getTopLeft(find.text('Wrist roll')).dy;
      expect(pitchY, lessThan(rollY));
      expect(find.textContaining('Channel 3'), findsOneWidget);
      expect(find.textContaining('Channel 4'), findsOneWidget);
      expect(find.widgetWithText(CircleAvatar, '3'), findsOneWidget);
      expect(find.widgetWithText(CircleAvatar, '4'), findsOneWidget);
      expect(find.widgetWithText(CircleAvatar, '5'), findsOneWidget);
      expect(find.widgetWithText(CircleAvatar, '6'), findsNothing);
    },
  );

  testWidgets('send all validates servo angles', (tester) async {
    await tester.pumpWidget(const RobotArmApp());
    await _selectFromDrawer(tester, 'Robotic Arm Control');

    await tester.enterText(find.byType(TextFormField).first, '200');
    await tester.tap(find.text('Send all'));
    await tester.pump();
    expect(find.text('0–180°'), findsOneWidget);
  });
}
