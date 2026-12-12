enum TaskPriority {
  low('Low'),
  medium('Medium'),
  high('High');

  const TaskPriority(this.apiValue);

  final String apiValue;

  static TaskPriority fromApi(String? value) {
    return TaskPriority.values.firstWhere(
      (priority) => priority.apiValue == value,
      orElse: () => TaskPriority.medium,
    );
  }
}

enum TaskStatus {
  pending('Pending'),
  inProgress('In Progress'),
  completed('Completed');

  const TaskStatus(this.apiValue);

  final String apiValue;

  static TaskStatus fromApi(String? value) {
    return TaskStatus.values.firstWhere(
      (status) => status.apiValue == value,
      orElse: () => TaskStatus.pending,
    );
  }
}

class TaskItem {
  const TaskItem({
    required this.id,
    required this.title,
    required this.description,
    required this.priority,
    required this.status,
    this.dueDateTime,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String title;
  final String description;
  final TaskPriority priority;
  final TaskStatus status;
  final DateTime? dueDateTime;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get isCompleted => status == TaskStatus.completed;

  bool get isOverdue {
    final due = dueDateTime;
    return !isCompleted && due != null && due.isBefore(DateTime.now());
  }

  factory TaskItem.fromJson(Map<String, dynamic> json) {
    return TaskItem(
      id: json['_id']?.toString() ?? json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      priority: TaskPriority.fromApi(json['priority']?.toString()),
      status: TaskStatus.fromApi(json['status']?.toString()),
      dueDateTime: DateTime.tryParse(json['dueDateTime']?.toString() ?? '')
          ?.toLocal(),
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '')
          ?.toLocal(),
      updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? '')
          ?.toLocal(),
    );
  }
}

class TaskDraft {
  const TaskDraft({
    required this.title,
    this.description = '',
    this.dueDateTime,
    this.priority = TaskPriority.medium,
    this.status = TaskStatus.pending,
  });

  final String title;
  final String description;
  final DateTime? dueDateTime;
  final TaskPriority priority;
  final TaskStatus status;

  factory TaskDraft.fromTask(TaskItem task) {
    return TaskDraft(
      title: task.title,
      description: task.description,
      dueDateTime: task.dueDateTime,
      priority: task.priority,
      status: task.status,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'title': title.trim(),
      'description': description.trim(),
      'dueDateTime': dueDateTime?.toUtc().toIso8601String(),
      'priority': priority.apiValue,
      'status': status.apiValue,
    };
  }
}
