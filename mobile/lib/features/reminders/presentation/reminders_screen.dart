import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/utils/date_formatters.dart';
import '../../../core/widgets/app_backdrop.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/error_banner.dart';
import '../../../core/widgets/loading_view.dart';
import '../../../core/widgets/section_card.dart';
import '../../alarms/presentation/alarms_screen.dart';
import '../presentation/reminder_controller.dart';
import 'reminder_editor_sheet.dart';

class RemindersScreen extends StatefulWidget {
  const RemindersScreen({super.key});
  @override
  State<RemindersScreen> createState() => _RemindersScreenState();
}

class _RemindersScreenState extends State<RemindersScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<ReminderController>().load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ReminderController>();
    final theme = Theme.of(context);
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          titleSpacing: 20,
          title: Text('Reminders', style: theme.textTheme.titleLarge),
          actions: [
            IconButton(tooltip: 'Alarms', onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AlarmsScreen())), icon: const Icon(Icons.alarm_rounded)),
            IconButton(tooltip: 'New reminder', onPressed: () => showReminderEditor(context), icon: const Icon(Icons.add_alert_rounded)),
            const SizedBox(width: 8),
          ],
          bottom: const TabBar(tabs: [Tab(text: 'Upcoming'), Tab(text: 'Completed'), Tab(text: 'All')]),
        ),
        floatingActionButton: FloatingActionButton(onPressed: () => showReminderEditor(context), child: const Icon(Icons.add)),
        body: AppBackdrop(child: controller.loading && !controller.loaded
            ? const LoadingView(message: 'Loading reminders…')
            : Column(children: [
                if (controller.error != null) Padding(padding: const EdgeInsets.fromLTRB(20, 8, 20, 0), child: ErrorBanner(message: controller.error!)),
                Expanded(child: TabBarView(children: [
                  _ReminderList(items: controller.upcoming, emptyTitle: 'No upcoming reminders', emptyBody: 'Create a reminder for a task or anything you want to remember.'),
                  _ReminderList(items: controller.completed, emptyTitle: 'No completed reminders', emptyBody: 'Reminders you mark done will appear here.'),
                  _ReminderList(items: controller.items, emptyTitle: 'No reminders yet', emptyBody: 'Create a reminder to get a local notification at the right time.'),
                ])),
              ])),
      ),
    );
  }
}

class _ReminderList extends StatelessWidget {
  const _ReminderList({required this.items, required this.emptyTitle, required this.emptyBody});
  final List<dynamic> items;
  final String emptyTitle;
  final String emptyBody;
  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return EmptyState(icon: Icons.notifications_none_rounded, title: emptyTitle, message: emptyBody);
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 100),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final item = items[index];
        return SectionCard(child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Checkbox(value: item.completed, onChanged: (_) => context.read<ReminderController>().toggleCompleted(item)),
          const SizedBox(width: 6),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(item.title, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(formatDateTime(item.remindAt), style: Theme.of(context).textTheme.bodySmall),
            if ((item.notes as String).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(item.notes, style: Theme.of(context).textTheme.bodySmall)),
            if (item.isRecurring) Padding(padding: const EdgeInsets.only(top: 4), child: Text('Repeats ${item.recurrenceType}', style: Theme.of(context).textTheme.labelSmall)),
          ])),
          PopupMenuButton<String>(onSelected: (value) async {
            final controller = context.read<ReminderController>();
            if (value == 'edit') await showReminderEditor(context, reminder: item);
            if (value == 'delete') await controller.delete(item.id);
          }, itemBuilder: (_) => const [PopupMenuItem(value: 'edit', child: Text('Edit')), PopupMenuItem(value: 'delete', child: Text('Delete'))]),
        ]));
      },
    );
  }
}
