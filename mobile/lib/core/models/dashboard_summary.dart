import 'task_item.dart';

class TaskCounts {
  const TaskCounts({
    this.total = 0,
    this.pending = 0,
    this.inProgress = 0,
    this.completed = 0,
  });

  final int total;
  final int pending;
  final int inProgress;
  final int completed;

  factory TaskCounts.fromJson(Map<String, dynamic>? json) {
    final source = json ?? const <String, dynamic>{};
    return TaskCounts(
      total: (source['total'] as num?)?.toInt() ?? 0,
      pending: (source['pending'] as num?)?.toInt() ?? 0,
      inProgress: (source['inProgress'] as num?)?.toInt() ?? 0,
      completed: (source['completed'] as num?)?.toInt() ?? 0,
    );
  }
}

class DashboardSummary {
  const DashboardSummary({
    required this.tasks,
    required this.today,
    required this.upcoming,
    required this.recent,
  });

  final TaskCounts tasks;
  final List<TaskItem> today;
  final List<TaskItem> upcoming;
  final List<TaskItem> recent;

  factory DashboardSummary.fromJson(Map<String, dynamic> json) {
    List<TaskItem> parseTasks(dynamic value) {
      if (value is! List) return const [];
      return value
          .whereType<Map<String, dynamic>>()
          .map(TaskItem.fromJson)
          .toList(growable: false);
    }

    return DashboardSummary(
      tasks: TaskCounts.fromJson(json['tasks'] as Map<String, dynamic>?),
      today: parseTasks(json['today']),
      upcoming: parseTasks(json['upcoming']),
      recent: parseTasks(json['recent']),
    );
  }
}
