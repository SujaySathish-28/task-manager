import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/models/task_item.dart';
import '../../../core/widgets/app_backdrop.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/error_banner.dart';
import '../../../core/widgets/error_state.dart';
import '../../../core/widgets/loading_view.dart';
import '../presentation/task_controller.dart';
import '../presentation/task_editor_sheet.dart';
import 'widgets/task_tile.dart';

class TasksScreen extends StatefulWidget {
  const TasksScreen({super.key});

  @override
  State<TasksScreen> createState() => _TasksScreenState();
}

class _TasksScreenState extends State<TasksScreen> {
  late final TextEditingController _searchController;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(
      text: context.read<TaskController>().search,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<TaskController>().load();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _openEditor([TaskItem? task]) async {
    final changed = await showTaskEditor(context, task: task);
    if (changed != true || !mounted) return;
    final controller = context.read<TaskController>();
    final notice = controller.notice;
    if (notice != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(notice)));
    }
  }

  Future<void> _toggle(TaskItem task, bool completed) async {
    final controller = context.read<TaskController>();
    final saved = await controller.setCompleted(task, completed);
    if (!mounted) return;
    if (!saved && controller.error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(controller.error!)));
    }
  }

  void _clearFilters() {
    _searchController.clear();
    context.read<TaskController>().clearFilters();
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<TaskController>();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tasks = controller.tasks;
    final showEmpty =
        !controller.loading && controller.error == null && tasks.isEmpty;
    final showError = controller.error != null && tasks.isEmpty;
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        titleSpacing: 20,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Tasks', style: theme.textTheme.titleLarge),
            Text(
              controller.total == 1 ? '1 task' : '${controller.total} tasks',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: controller.loading ? null : controller.load,
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _openEditor,
        tooltip: 'New task',
        child: const Icon(Icons.add_rounded),
      ),
      body: AppBackdrop(
        child: SafeArea(
          top: false,
          bottom: false,
          child: RefreshIndicator(
            onRefresh: controller.load,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 110),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _searchController,
                        textInputAction: TextInputAction.search,
                        onChanged: controller.setSearch,
                        decoration: InputDecoration(
                          hintText: 'Search tasks',
                          prefixIcon: const Icon(Icons.search_rounded),
                          suffixIcon: controller.search.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: 'Clear search',
                                  onPressed: () {
                                    _searchController.clear();
                                    controller.setSearch('');
                                  },
                                  icon: const Icon(Icons.close_rounded),
                                ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    PopupMenuButton<String>(
                      tooltip: 'Filter by priority',
                      initialValue:
                          controller.priorityFilter?.apiValue ?? 'all',
                      onSelected: (value) {
                        controller.setPriorityFilter(
                          value == 'all' ? null : TaskPriority.fromApi(value),
                        );
                      },
                      itemBuilder: (context) => [
                        const PopupMenuItem(
                          value: 'all',
                          child: Text('All priorities'),
                        ),
                        for (final priority in TaskPriority.values)
                          PopupMenuItem(
                            value: priority.apiValue,
                            child: Text('${priority.apiValue} priority'),
                          ),
                      ],
                      icon: Badge(
                        isLabelVisible: controller.priorityFilter != null,
                        child: const Icon(Icons.tune_rounded),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ChoiceChip(
                      label: const Text('All'),
                      selected: controller.statusFilter == null,
                      onSelected: (_) => controller.setStatusFilter(null),
                    ),
                    for (final status in TaskStatus.values)
                      ChoiceChip(
                        label: Text(status.apiValue),
                        selected: controller.statusFilter == status,
                        onSelected: (_) => controller.setStatusFilter(
                          controller.statusFilter == status ? null : status,
                        ),
                      ),
                    if (controller.hasFilters)
                      TextButton.icon(
                        onPressed: _clearFilters,
                        icon: const Icon(
                          Icons.filter_alt_off_rounded,
                          size: 18,
                        ),
                        label: const Text('Clear'),
                      ),
                  ],
                ),
                if (controller.error != null && tasks.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  ErrorBanner(message: controller.error!),
                ],
                const SizedBox(height: 16),
                if (controller.loading && tasks.isEmpty)
                  const SizedBox(
                    height: 320,
                    child: LoadingView(message: 'Loading tasks…'),
                  )
                else if (showError)
                  SizedBox(
                    height: 340,
                    child: ErrorState(
                      message: controller.error!,
                      onRetry: controller.load,
                    ),
                  )
                else if (showEmpty)
                  EmptyState(
                    icon: controller.hasFilters
                        ? Icons.search_off_rounded
                        : Icons.checklist_rounded,
                    title: controller.hasFilters
                        ? 'No matching tasks'
                        : 'No tasks yet',
                    message: controller.hasFilters
                        ? 'Try a different search or clear your filters.'
                        : 'Capture what you need to do and it will show up '
                              'here and on your dashboard.',
                    action: controller.hasFilters
                        ? OutlinedButton(
                            onPressed: _clearFilters,
                            child: const Text('Clear filters'),
                          )
                        : FilledButton.icon(
                            onPressed: _openEditor,
                            icon: const Icon(Icons.add_rounded),
                            label: const Text('Create a task'),
                          ),
                  )
                else
                  for (final task in tasks)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: TaskTile(
                        task: task,
                        busy: controller.mutating,
                        onTap: () => _openEditor(task),
                        onToggleCompleted: (value) => _toggle(task, value),
                      ),
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
