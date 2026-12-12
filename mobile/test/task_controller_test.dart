import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow_mobile/core/models/task_item.dart';
import 'package:taskflow_mobile/features/tasks/presentation/task_controller.dart';

import 'support/fakes.dart';

TaskItem buildTask({
  String id = 'task-1',
  String title = 'Ship release',
  TaskPriority priority = TaskPriority.high,
  TaskStatus status = TaskStatus.pending,
}) {
  return TaskItem(
    id: id,
    title: title,
    description: '',
    priority: priority,
    status: status,
  );
}

void main() {
  group('TaskController', () {
    test('loads tasks and totals', () async {
      final repository = FakeTaskRepository([
        buildTask(),
        buildTask(id: 'task-2', title: 'Write notes'),
      ]);
      final controller = TaskController(repository);

      await controller.load();

      expect(controller.tasks, hasLength(2));
      expect(controller.total, 2);
      expect(controller.loading, isFalse);
      expect(controller.error, isNull);
      controller.dispose();
    });

    test('completes a task and refreshes the list', () async {
      final repository = FakeTaskRepository([buildTask()]);
      final controller = TaskController(repository);
      await controller.load();

      final saved = await controller.setCompleted(
        controller.tasks.single,
        true,
      );

      expect(saved, isTrue);
      expect(controller.tasks.single.status, TaskStatus.completed);
      expect(controller.notice, 'Task completed.');
      controller.dispose();
    });

    test('applies status and priority filters', () async {
      final repository = FakeTaskRepository([
        buildTask(),
        buildTask(
          id: 'task-2',
          title: 'Done thing',
          status: TaskStatus.completed,
          priority: TaskPriority.low,
        ),
      ]);
      final controller = TaskController(repository);
      await controller.load();

      controller.setStatusFilter(TaskStatus.completed);
      await Future<void>.delayed(Duration.zero);
      expect(controller.tasks.single.title, 'Done thing');

      controller.setPriorityFilter(TaskPriority.low);
      await Future<void>.delayed(Duration.zero);
      expect(controller.tasks.single.title, 'Done thing');
      controller.dispose();
    });

    test('reset clears user data and filters', () async {
      final repository = FakeTaskRepository([buildTask()]);
      final controller = TaskController(repository);
      await controller.load();
      controller.setSearch('ship');

      controller.reset();

      expect(controller.tasks, isEmpty);
      expect(controller.total, 0);
      expect(controller.search, isEmpty);
      expect(controller.error, isNull);
      controller.dispose();
    });
  });
}
