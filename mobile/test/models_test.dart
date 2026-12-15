import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow_mobile/core/models/assistant_profile.dart';
import 'package:taskflow_mobile/core/models/dashboard_summary.dart';
import 'package:taskflow_mobile/core/models/task_item.dart';
import 'package:taskflow_mobile/core/utils/wake_word_profiles.dart';

void main() {
  group('AssistantProfile', () {
    test('parses defaults and normalizes legacy wake words to Jarvis', () {
      final profile = AssistantProfile.fromJson(const {
        'displayName': 'Ada',
        'wakeWordProfile': 'nova',
        'supportedWakeWords': ['jarvis'],
        'notificationPreferences': {'todoNudges': true},
      });

      expect(profile.displayName, 'Ada');
      expect(profile.wakeWordProfile, 'jarvis');
      expect(profile.supportedWakeWords, ['jarvis']);
      expect(profile.voiceEnabled, isTrue);
      expect(profile.onboardingCompleted, isFalse);
      expect(profile.notificationPreferences.taskReminders, isTrue);
      expect(profile.notificationPreferences.todoNudges, isTrue);
    });

    test('renaming the assistant does not change the wake word', () {
      final profile = AssistantProfile.fromJson(const {
        'displayName': 'Jarvis',
        'wakeWordProfile': 'jarvis',
      });

      final renamed = profile.copyWith(displayName: 'Orion');

      expect(renamed.displayName, 'Orion');
      expect(renamed.wakeWordProfile, 'jarvis');
      expect(wakeWordLabel(renamed.wakeWordProfile), 'Hey Jarvis');
    });

    test('notification preferences copyWith only changes one value', () {
      const preferences = NotificationPreferences();
      final updated = preferences.copyWith(dailySummary: true);

      expect(updated.dailySummary, isTrue);
      expect(updated.taskReminders, preferences.taskReminders);
      expect(updated.alarms, preferences.alarms);
      expect(updated.todoNudges, preferences.todoNudges);
    });
  });

  group('TaskItem', () {
    test('parses API values and falls back safely', () {
      final task = TaskItem.fromJson(const {
        '_id': 'abc',
        'title': 'Review PR',
        'description': 'Check the auth flow',
        'priority': 'High',
        'status': 'In Progress',
        'dueDateTime': '2026-12-10T15:30:00.000Z',
      });
      final fallback = TaskItem.fromJson(const {
        '_id': 'def',
        'title': 'Unknown values',
        'priority': 'Urgent',
        'status': 'Blocked',
      });

      expect(task.id, 'abc');
      expect(task.priority, TaskPriority.high);
      expect(task.status, TaskStatus.inProgress);
      expect(task.dueDateTime?.isUtc, isFalse);
      expect(
        task.dueDateTime?.toUtc().toIso8601String(),
        '2026-12-10T15:30:00.000Z',
      );
      expect(fallback.priority, TaskPriority.medium);
      expect(fallback.status, TaskStatus.pending);
    });

    test('draft serializes a trimmed UTC due date', () {
      final draft = TaskDraft(
        title: '  Plan the day  ',
        description: '  Notes  ',
        dueDateTime: DateTime.utc(2026, 12, 10, 9, 30),
        priority: TaskPriority.low,
      );

      final json = draft.toJson();

      expect(json['title'], 'Plan the day');
      expect(json['description'], 'Notes');
      expect(json['priority'], 'Low');
      expect(json['status'], 'Pending');
      expect(json['dueDateTime'], '2026-12-10T09:30:00.000Z');
    });
  });

  group('DashboardSummary', () {
    test('parses counts and task collections', () {
      final summary = DashboardSummary.fromJson(const {
        'tasks': {'total': 5, 'pending': 2, 'inProgress': 1, 'completed': 2},
        'today': [
          {'_id': 'today-1', 'title': 'Morning standup'},
        ],
        'upcoming': [],
        'recent': [
          {'_id': 'recent-1', 'title': 'Draft plan'},
        ],
      });

      expect(summary.tasks.total, 5);
      expect(summary.tasks.pending, 2);
      expect(summary.tasks.inProgress, 1);
      expect(summary.tasks.completed, 2);
      expect(summary.today.single.title, 'Morning standup');
      expect(summary.upcoming, isEmpty);
      expect(summary.recent.single.title, 'Draft plan');
    });
  });
}
