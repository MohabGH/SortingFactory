import 'package:flutter/material.dart';

import '../core/navigation/app_page_id.dart';
import '../core/navigation/navigation_scope.dart';
import '../shared/widgets/connection_status_chip.dart';
import 'app_destinations.dart';
import 'widgets/app_drawer.dart';
import 'widgets/command_dock.dart';

/// The single page of the application.
///
/// Instead of pushing routes with the Navigator, the shell keeps one
/// [Scaffold] alive and swaps its body according to the current
/// [AppPageId] held by the navigation controller. The command window lives
/// in a drop-up dock at the bottom of the shell, so it is reachable from
/// every page.
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final ValueNotifier<bool> _dockExpanded = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _dockExpanded.dispose();
    super.dispose();
  }

  void _onDestinationSelected(AppPageId page) {
    _scaffoldKey.currentState?.closeDrawer();
    // `goTo` ignores requests for the page that is already visible, so
    // selecting the current page only closes the drawer.
    NavigationScope.read(context).goTo(page);
  }

  void _goUp() {
    final navigation = NavigationScope.read(context);
    final parent = AppDestinations.byId(navigation.current).parent;
    navigation.goTo(parent ?? AppPageId.home);
  }

  /// Android back button: close the drawer or the command window if open,
  /// otherwise go to the parent page (or home). Only exits the app when
  /// already on the home page.
  void _onBackPressed(bool didPop, Object? _) {
    if (didPop) return;
    final scaffold = _scaffoldKey.currentState;
    if (scaffold != null && scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
      return;
    }
    if (_dockExpanded.value) {
      _dockExpanded.value = false;
      return;
    }
    _goUp();
  }

  @override
  Widget build(BuildContext context) {
    final currentPage = NavigationScope.of(context).current;
    final destination = AppDestinations.byId(currentPage);

    return ValueListenableBuilder<bool>(
      valueListenable: _dockExpanded,
      builder: (context, dockExpanded, child) => PopScope(
        canPop: currentPage == AppPageId.home && !dockExpanded,
        onPopInvokedWithResult: _onBackPressed,
        child: child!,
      ),
      child: Scaffold(
        key: _scaffoldKey,
        appBar: AppBar(
          leading: destination.parent == null
              ? null
              : BackButton(onPressed: _goUp),
          title: Text(destination.title),
          actions: const [ConnectionStatusChip(), SizedBox(width: 12)],
        ),
        drawer: AppDrawer(
          destinations: AppDestinations.all,
          currentPage: currentPage,
          onSelected: _onDestinationSelected,
        ),
        body: LayoutBuilder(
          builder: (context, constraints) => Column(
            children: [
              Expanded(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 250),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, 0.02),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                  child: KeyedSubtree(
                    key: ValueKey<AppPageId>(destination.id),
                    child: destination.builder(context),
                  ),
                ),
              ),
              CommandDock(
                expanded: _dockExpanded,
                // Never let the dock take more than ~55 % of the body, so
                // the page stays usable even with the keyboard open.
                maxHeight: constraints.maxHeight * 0.55,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
