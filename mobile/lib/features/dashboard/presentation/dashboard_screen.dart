import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/errors/api_exception.dart';
import '../../../core/models/dashboard_summary.dart';
import '../../../core/models/task_item.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/date_formatters.dart';
import '../../../core/utils/timezone_service.dart';
import '../../../core/widgets/app_backdrop.dart';
import '../../../core/widgets/assistant_orb.dart';
import '../../../core/widgets/brand_mark.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/error_banner.dart';
import '../../../core/widgets/error_state.dart';
import '../../../core/widgets/loading_view.dart';
import '../../../core/widgets/section_card.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../onboarding/presentation/assistant_profile_controller.dart';
import '../../tasks/presentation/task_controller.dart';
import '../../tasks/presentation/task_editor_sheet.dart';
import '../../tasks/presentation/widgets/task_tile.dart';
import '../data/dashboard_repository.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, this.onOpenTasks});

  final VoidCallback? onOpenTasks;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final _timezone = DeviceTimezoneService();
  DashboardSummary? _summary;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = _summary == null;
        _error = null;
      });
    }
    try {
      final timezone = await _timezone.current();
      if (!mounted) return;
      final summary = await context.read<DashboardRepository>().fetchSummary(
        timezone: timezone,
      );
      if (!mounted) return;
      setState(() {
        _summary = summary;
        _loading = false;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load your dashboard.';
        _loading = false;
      });
    }
  }

  Future<void> _openEditor([TaskItem? task]) async {
    final changed = await showTaskEditor(context, task: task);
    if (changed == true && mounted) await _load();
  }

  Future<void> _toggle(TaskItem task, bool completed) async {
    final tasks = context.read<TaskController>();
    final saved = await tasks.setCompleted(task, completed);
    if (!mounted) return;
    if (saved) {
      await _load();
    } else if (tasks.error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(tasks.error!)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = _summary;
    final auth = context.watch<AuthController>();
    final assistant = context.watch<AssistantProfileController>();
    final taskController = context.watch<TaskController>();
    final now = DateTime.now();
    final firstName = (auth.user?.name ?? '')
        .trim()
        .split(RegExp(r'\s+'))
        .first;
    final greetingName = firstName.isEmpty ? 'there' : firstName;
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openEditor,
        icon: const Icon(Icons.add_rounded),
        label: const Text('New task'),
      ),
      body: AppBackdrop(
        child: SafeArea(
          bottom: false,
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 110),
              children: [
                Row(
                  children: [
                    const BrandMark(size: 42),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Taskflow',
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.3,
                                ),
                          ),
                          Text(
                            '${greetingFor(now)}, $greetingName',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                        ],
                      ),
                    ),
                    _Avatar(label: initialsFor(auth.user?.name ?? 'Taskflow')),
                  ],
                ),
                const SizedBox(height: 18),
                Text(
                  formatLongDate(now),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 14),
                if (_loading && summary == null)
                  const SizedBox(
                    height: 300,
                    child: LoadingView(message: 'Loading your day…'),
                  )
                else if (_error != null && summary == null)
                  SizedBox(
                    height: 320,
                    child: ErrorState(message: _error!, onRetry: _load),
                  )
                else if (summary != null) ...[
                  _HeroCard(
                    summary: summary,
                    assistantName: assistant.profile?.displayName ?? 'Magnus',
                    onOpenTasks: widget.onOpenTasks,
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: _StatCard(
                          icon: Icons.inbox_rounded,
                          label: 'Pending',
                          value: summary.tasks.pending,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _StatCard(
                          icon: Icons.timelapse_rounded,
                          label: 'In progress',
                          value: summary.tasks.inProgress,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _StatCard(
                          icon: Icons.task_alt_rounded,
                          label: 'Done',
                          value: summary.tasks.completed,
                        ),
                      ),
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    ErrorBanner(message: _error!),
                  ],
                  const SizedBox(height: 24),
                  _SectionHeader(
                    title: 'Today',
                    trailing: '${summary.today.length} due',
                  ),
                  const SizedBox(height: 10),
                  if (summary.today.isEmpty)
                    const _QuietCard(
                      icon: Icons.wb_sunny_outlined,
                      message: 'Nothing is due today. A little breathing room.',
                    )
                  else
                    for (final task in summary.today)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: TaskTile(
                          task: task,
                          busy: taskController.mutating,
                          onTap: () => _openEditor(task),
                          onToggleCompleted: (value) => _toggle(task, value),
                        ),
                      ),
                  if (summary.upcoming.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    const _SectionHeader(title: 'Next up'),
                    const SizedBox(height: 10),
                    for (final task in summary.upcoming.take(3))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: TaskTile(
                          task: task,
                          busy: taskController.mutating,
                          onTap: () => _openEditor(task),
                          onToggleCompleted: (value) => _toggle(task, value),
                        ),
                      ),
                  ],
                  if (summary.recent.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    const _SectionHeader(title: 'Recently added'),
                    const SizedBox(height: 10),
                    for (final task in summary.recent.take(3))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: TaskTile(
                          task: task,
                          busy: taskController.mutating,
                          onTap: () => _openEditor(task),
                          onToggleCompleted: (value) => _toggle(task, value),
                        ),
                      ),
                  ],
                  if (summary.tasks.total == 0) ...[
                    EmptyState(
                      icon: Icons.playlist_add_rounded,
                      title: 'A fresh start',
                      message:
                          'Create your first task to see it here and in the '
                          'task list.',
                      action: FilledButton.icon(
                        onPressed: _openEditor,
                        icon: const Icon(Icons.add_rounded),
                        label: const Text('Add a task'),
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 42,
      height: 42,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        shape: BoxShape.circle,
        border: Border.all(color: scheme.primary.withValues(alpha: 0.25)),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: scheme.onPrimaryContainer,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({
    required this.summary,
    required this.assistantName,
    this.onOpenTasks,
  });

  final DashboardSummary summary;
  final String assistantName;
  final VoidCallback? onOpenTasks;

  @override
  Widget build(BuildContext context) {
    final open = summary.tasks.pending + summary.tasks.inProgress;
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 22, 18, 20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppTheme.forest, AppTheme.forestDeep],
        ),
        boxShadow: [
          BoxShadow(
            color: AppTheme.forest.withValues(alpha: 0.28),
            blurRadius: 30,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${assistantName.toUpperCase()} · YOUR ASSISTANT',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: AppTheme.amber,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.1,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      open == 1 ? '1 open task' : '$open open tasks',
                      style: Theme.of(context).textTheme.headlineSmall
                          ?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.8,
                          ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      summary.tasks.completed == 1
                          ? '1 completed so far'
                          : '${summary.tasks.completed} completed so far',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Colors.white.withValues(alpha: 0.72),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              const AssistantOrb(size: 68),
            ],
          ),
          const SizedBox(height: 18),
          OutlinedButton(
            onPressed: onOpenTasks,
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: BorderSide(color: Colors.white.withValues(alpha: 0.35)),
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: 18),
            ),
            child: const Text('View all tasks'),
          ),
        ],
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final int value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SectionCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: scheme.primary),
          const SizedBox(height: 10),
          Text(
            '$value',
            style: Theme.of(context).textTheme.headlineSmall
                ?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.trailing});

  final String title;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        const Spacer(),
        if (trailing != null)
          Text(
            trailing!,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
      ],
    );
  }
}

class _QuietCard extends StatelessWidget {
  const _QuietCard({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SectionCard(
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          Icon(icon, color: scheme.secondary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}
