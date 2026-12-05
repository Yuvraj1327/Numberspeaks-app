import 'package:flutter/material.dart';

import '../core/responsive.dart';
import '../widgets/app_bottom_nav.dart';
import '../widgets/ui_kit.dart';
import 'account_screen.dart';
import 'dashboard_screen.dart';
import 'reports_screen.dart';
import 'results_screen.dart';
import 'settings_screen.dart';

/// The app's home — no top navbar (removed per the latest UI round: every
/// tab's content starts right at the top of the screen for a more compact,
/// less chrome-heavy layout), just a fixed bottom navigation bar for the
/// five main features (Dashboard, Reports, Results, Account, Settings).
/// Reached after login (see AppRoutes.home); every other screen (upload,
/// processing, a specific report's results, user detail, terms) is still
/// pushed on top of this via the normal Navigator and keeps its own AppBar
/// — those aren't a persistent "navbar", they're the back-navigation
/// affordance for a screen that isn't one of the five tabs, so removing
/// them would remove real functionality rather than just chrome.
///
/// Tabs are kept alive with [IndexedStack] rather than rebuilt on every
/// switch, so scroll position and in-flight loads survive tapping between
/// tabs.
class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  static const _resultsIndex = 2;
  static const _accountIndex = 3;

  static const _navItems = [
    AppNavItem('Home', Icons.home_outlined, Icons.home_rounded),
    AppNavItem('Reports', Icons.description_outlined, Icons.description_rounded),
    AppNavItem('Results', Icons.bar_chart_outlined, Icons.bar_chart_rounded),
    AppNavItem('Account', Icons.person_outline, Icons.person_rounded),
    AppNavItem('Settings', Icons.settings_outlined, Icons.settings_rounded),
  ];

  int _index = 0;

  void _goToTab(int index) => setState(() => _index = index);

  @override
  Widget build(BuildContext context) {
    final tabs = [
      DashboardTab(onOpenResults: () => _goToTab(_resultsIndex)),
      const ReportsTab(),
      const ResultsTab(),
      const AccountTab(),
      SettingsTab(onOpenAccount: () => _goToTab(_accountIndex)),
    ];

    return Scaffold(
      // No AppBar here (see class doc) — SafeArea replaces the top inset
      // an AppBar would otherwise have provided, so content never sits
      // under a status bar/notch.
      // On tablets / desktop windows the content stops growing at a readable
      // width and is centred instead of stretching edge to edge.
      body: PageBackdrop(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Responsive.maxContentWidth),
              child: IndexedStack(index: _index, children: tabs),
            ),
          ),
        ),
      ),
      bottomNavigationBar: AppBottomNav(
        items: _navItems,
        selectedIndex: _index,
        onSelected: _goToTab,
      ),
    );
  }
}
