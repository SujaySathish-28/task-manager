class ReminderItem {
  const ReminderItem({
    required this.id,
    required this.title,
    required this.notes,
    required this.remindAt,
    required this.completed,
    this.taskId,
    this.completedAt,
    this.recurrenceType = 'none',
    this.recurrenceInterval = 1,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String title;
  final String notes;
  final DateTime remindAt;
  final bool completed;
  final String? taskId;
  final DateTime? completedAt;
  final String recurrenceType;
  final int recurrenceInterval;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get isRecurring => recurrenceType != 'none';
  bool get isUpcoming => !completed && remindAt.isAfter(DateTime.now());

  factory ReminderItem.fromJson(Map<String, dynamic> json) {
    final recurrence = json['recurrence'] is Map
        ? Map<String, dynamic>.from(json['recurrence'] as Map)
        : const <String, dynamic>{};
    return ReminderItem(
      id: json['id']?.toString() ?? json['_id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      notes: json['notes']?.toString() ?? '',
      remindAt: DateTime.tryParse(json['remindAt']?.toString() ?? '')?.toLocal() ?? DateTime.now(),
      completed: json['completed'] as bool? ?? false,
      taskId: json['taskId']?.toString(),
      completedAt: DateTime.tryParse(json['completedAt']?.toString() ?? '')?.toLocal(),
      recurrenceType: recurrence['type']?.toString() ?? 'none',
      recurrenceInterval: (recurrence['interval'] as num?)?.toInt() ?? 1,
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '')?.toLocal(),
      updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? '')?.toLocal(),
    );
  }
}

class ReminderDraft {
  const ReminderDraft({
    required this.title,
    required this.remindAt,
    this.notes = '',
    this.taskId,
    this.recurrenceType = 'none',
    this.recurrenceInterval = 1,
  });

  final String title;
  final DateTime remindAt;
  final String notes;
  final String? taskId;
  final String recurrenceType;
  final int recurrenceInterval;

  factory ReminderDraft.fromReminder(ReminderItem item) => ReminderDraft(
        title: item.title,
        remindAt: item.remindAt,
        notes: item.notes,
        taskId: item.taskId,
        recurrenceType: item.recurrenceType,
        recurrenceInterval: item.recurrenceInterval,
      );

  Map<String, dynamic> toJson() => {
        'title': title.trim(),
        'notes': notes.trim(),
        'remindAt': remindAt.toUtc().toIso8601String(),
        'taskId': taskId,
        'recurrence': {'type': recurrenceType, 'interval': recurrenceInterval},
      };
}
