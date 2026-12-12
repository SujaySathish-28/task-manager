import 'package:material_ui/material_ui.dart';

import '../../assistant/presentation/assistant_screen.dart';
import '../../dashboard/presentation/dashboard_screen.dart';
import '../../reminders/presentation/reminders_screen.dart';
import '../../settings/presentation/settings_screen.dart';
import '../../tasks/presentation/tasks_screen.dart';
import '../../../core/widgets/brand_mark.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;

  void _select(int index) {
    if (index == _index) return;
    setState(() => _index = index);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pages = <Widget>[
      DashboardScreen(onOpenTasks: () => _select(1)),
      const TasksScreen(),
      const RemindersScreen(),
      AssistantScreen(onOpenSettings: () => _select(4)),
      const SettingsScreen(),
    ];
    final isWide = MediaQuery.sizeOf(context).width >= 900;
    final destinations = _destinations;
    final content = KeyedSubtree(key: ValueKey(_index), child: pages[_index]);

    if (isWide) {
      final extended = MediaQuery.sizeOf(context).width >= 1180;
      return Scaffold(
        body: Row(
          children: [
            SafeArea(
              right: false,
              child: NavigationRail(
                extended: extended,
                selectedIndex: _index,
                onDestinationSelected: _select,
                labelType: extended
                    ? NavigationRailLabelType.none
                    : NavigationRailLabelType.all,
                minExtendedWidth: 200,
                backgroundColor: theme.colorScheme.surface,
                indicatorColor: theme.colorScheme.primary.withValues(
                  alpha: 0.14,
                ),
                groupAlignment: -0.85,
                leading: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: BrandMark(size: extended ? 44 : 38),
                ),
                destinations: [
                  for (final destination in destinations)
                    NavigationRailDestination(
                      icon: Icon(destination.icon),
                      selectedIcon: Icon(destination.selectedIcon),
                      label: Text(destination.label),
                      padding: const EdgeInsets.symmetric(vertical: 4),
                    ),
                ],
              ),
            ),
            VerticalDivider(
              width: 1,
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
            ),
            Expanded(child: content),
          ],
        ),
      );
    }

    return Scaffold(
      body: content,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: _select,
        destinations: [
          for (final destination in destinations)
            NavigationDestination(
              icon: Icon(destination.icon),
              selectedIcon: Icon(destination.selectedIcon),
              label: destination.label,
            ),
        ],
      ),
    );
  }
}

class _Destination {
  const _Destination({
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

const List<_Destination> _destinations = [
  _Destination(
    label: 'Home',
    icon: Icons.space_dashboard_outlined,
    selectedIcon: Icons.space_dashboard_rounded,
  ),
  _Destination(
    label: 'Tasks',
    icon: Icons.checklist_outlined,
    selectedIcon: Icons.checklist_rounded,
  ),
  _Destination(
    label: 'Reminders',
    icon: Icons.notifications_none_rounded,
    selectedIcon: Icons.notifications_active_rounded,
  ),
  _Destination(
    label: 'Assistant',
    icon: Icons.graphic_eq_rounded,
    selectedIcon: Icons.graphic_eq_rounded,
  ),
  _Destination(
    label: 'Settings',
    icon: Icons.settings_outlined,
    selectedIcon: Icons.settings_rounded,
  ),
];
