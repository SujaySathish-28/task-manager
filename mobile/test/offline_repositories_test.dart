import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow_mobile/core/errors/api_exception.dart';
import 'package:taskflow_mobile/core/models/reminder_item.dart';
import 'package:taskflow_mobile/core/models/task_item.dart';
import 'package:taskflow_mobile/core/offline/offline_store.dart';
import 'package:taskflow_mobile/core/offline/offline_sync_service.dart';
import 'package:taskflow_mobile/features/reminders/data/offline_reminder_repository.dart';
import 'package:taskflow_mobile/features/reminders/data/reminder_repository.dart';
import 'package:taskflow_mobile/features/tasks/data/offline_task_repository.dart';
import 'package:taskflow_mobile/features/tasks/data/task_repository.dart';

const _offlineError = ApiException('Offline', isNetworkError: true);

class _RemoteTasks implements TaskRepository {
  bool offline = true;
  int _sequence = 0;
  final List<TaskItem> serverTasks = [];

  void _checkOnline() {
    if (offline) throw _offlineError;
  }

  @override
  Future<TaskPage> fetchTasks({
    String? search,
    TaskStatus? status,
    TaskPriority? priority,
    int page = 1,
    int limit = 100,
  }) async {
    _checkOnline();
    return TaskPage(
      tasks: List<TaskItem>.from(serverTasks),
      total: serverTasks.length,
      page: page,
      pages: 1,
    );
  }

  @override
  Future<TaskItem> createTask(TaskDraft draft) async {
    _checkOnline();
    _sequence++;
    final task = TaskItem(
      id: 'server-task-$_sequence',
      title: draft.title.trim(),
      description: draft.description.trim(),
      priority: draft.priority,
      status: draft.status,
      dueDateTime: draft.dueDateTime,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    serverTasks.add(task);
    return task;
  }

  @override
  Future<TaskItem> updateTask(String id, Map<String, dynamic> changes) async {
    _checkOnline();
    final index = serverTasks.indexWhere((task) => task.id == id);
    if (index < 0) throw const ApiException('Task not found.', statusCode: 404);
    final current = serverTasks[index];
    final updated = TaskItem(
      id: current.id,
      title: changes['title']?.toString().trim() ?? current.title,
      description:
          changes['description']?.toString().trim() ?? current.description,
      priority: changes.containsKey('priority')
          ? TaskPriority.fromApi(changes['priority']?.toString())
          : current.priority,
      status: changes.containsKey('status')
          ? TaskStatus.fromApi(changes['status']?.toString())
          : current.status,
      dueDateTime: changes.containsKey('dueDateTime')
          ? DateTime.tryParse(changes['dueDateTime']?.toString() ?? '')
                ?.toLocal()
          : current.dueDateTime,
      createdAt: current.createdAt,
      updatedAt: DateTime.now(),
    );
    serverTasks[index] = updated;
    return updated;
  }

  @override
  Future<void> deleteTask(String id) async {
    _checkOnline();
    serverTasks.removeWhere((task) => task.id == id);
  }
}

class _RemoteReminders implements ReminderRepository {
  bool offline = true;
  int _sequence = 0;
  final List<ReminderItem> serverReminders = [];
  final List<ReminderDraft> createdDrafts = [];
  final List<Map<String, dynamic>> updates = [];

  void _checkOnline() {
    if (offline) throw _offlineError;
  }

  @override
  Future<List<ReminderItem>> fetchReminders({
    bool? completed,
    bool upcoming = false,
  }) async {
    _checkOnline();
    return List<ReminderItem>.from(serverReminders);
  }

  @override
  Future<ReminderItem> createReminder(ReminderDraft draft) async {
    _checkOnline();
    createdDrafts.add(draft);
    _sequence++;
    final item = ReminderItem(
      id: 'server-reminder-$_sequence',
      title: draft.title.trim(),
      notes: draft.notes.trim(),
      remindAt: draft.remindAt,
      completed: false,
      taskId: draft.taskId,
      recurrenceType: draft.recurrenceType,
      recurrenceInterval: draft.recurrenceInterval,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    serverReminders.add(item);
    return item;
  }

  @override
  Future<ReminderItem> updateReminder(
    String id,
    Map<String, dynamic> changes,
  ) async {
    _checkOnline();
    updates.add(Map<String, dynamic>.from(changes));
    final index = serverReminders.indexWhere((item) => item.id == id);
    if (index < 0) {
      throw const ApiException('Reminder not found.', statusCode: 404);
    }
    final current = serverReminders[index];
    var recurrenceType = current.recurrenceType;
    var recurrenceInterval = current.recurrenceInterval;
    final recurrence = changes['recurrence'];
    if (recurrence is Map) {
      recurrenceType = recurrence['type']?.toString() ?? recurrenceType;
      recurrenceInterval =
          (recurrence['interval'] as num?)?.toInt() ?? recurrenceInterval;
    }
    final updated = ReminderItem(
      id: current.id,
      title: changes['title']?.toString().trim() ?? current.title,
      notes: changes['notes']?.toString().trim() ?? current.notes,
      remindAt: changes.containsKey('remindAt')
          ? DateTime.tryParse(changes['remindAt'].toString())?.toLocal() ??
                current.remindAt
          : current.remindAt,
      completed: changes.containsKey('completed')
          ? changes['completed'] as bool? ?? current.completed
          : current.completed,
      taskId: changes.containsKey('taskId')
          ? changes['taskId']?.toString()
          : current.taskId,
      completedAt: changes['completed'] == true
          ? DateTime.now()
          : current.completedAt,
      recurrenceType: recurrenceType,
      recurrenceInterval: recurrenceInterval,
      createdAt: current.createdAt,
      updatedAt: DateTime.now(),
    );
    serverReminders[index] = updated;
    return updated;
  }

  @override
  Future<void> deleteReminder(String id) async {
    _checkOnline();
    serverReminders.removeWhere((item) => item.id == id);
  }
}

Future<void> main() async {
  late Directory tempDir;
  late File storeFile;

  setUp(() async {
    tempDir = await tempDirCreate();
    storeFile = File('${tempDir.path}/offline_cache.json');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('OfflineTaskRepository', () {
    test('persists local tasks and edits offline across instances', () async {
      final remote = _RemoteTasks();
      final sync = OfflineSyncService();
      final store = OfflineStore(fileProvider: () async => storeFile);
      final repository = OfflineTaskRepository(
        remote: remote,
        store: store,
        sync: sync,
      );

      final created = await repository.createTask(
        TaskDraft(
          title: 'Offline task',
          description: 'Created while offline',
          dueDateTime: DateTime(2026, 12, 20, 9, 30),
          priority: TaskPriority.high,
        ),
      );
      expect(created.id, startsWith('local-task-'));
      expect(repository.pendingSyncCount, 1);

      final edited = await repository.updateTask(created.id, {
        'title': 'Offline task edited',
        'dueDateTime': DateTime(2026, 12, 21, 10, 15).toUtc().toIso8601String(),
      });
      expect(edited.title, 'Offline task edited');
      expect(edited.dueDateTime, DateTime(2026, 12, 21, 10, 15));

      final raw = await store.read();
      final queue = offlineSectionQueue(offlineSection(raw, 'tasks'));
      expect(queue, hasLength(1));
      expect(queue.single.operation, 'create');
      expect(queue.single.payload['title'], 'Offline task edited');
      expect(
        queue.single.payload['dueDateTime'],
        DateTime(2026, 12, 21, 10, 15).toUtc().toIso8601String(),
      );
      repository.dispose();

      final reopenedStore = OfflineStore(fileProvider: () async => storeFile);
      final reopenedSync = OfflineSyncService();
      final reopened = OfflineTaskRepository(
        remote: _RemoteTasks(),
        store: reopenedStore,
        sync: reopenedSync,
      );
      final page = await reopened.fetchTasks();
      expect(page.tasks, hasLength(1));
      expect(page.tasks.single.title, 'Offline task edited');
      expect(page.tasks.single.dueDateTime, DateTime(2026, 12, 21, 10, 15));

      await reopened.deleteTask(page.tasks.single.id);
      expect((await reopened.fetchTasks()).tasks, isEmpty);
      expect(reopened.pendingSyncCount, 0);
      reopened.dispose();
    });

    test('queues updates to synced tasks and sends them on sync', () async {
      final remote = _RemoteTasks()..offline = false;
      final existing = await remote.createTask(
        TaskDraft(
          title: 'Synced task',
          dueDateTime: DateTime(2026, 12, 22, 8),
        ),
      );
      final sync = OfflineSyncService();
      final store = OfflineStore(fileProvider: () async => storeFile);
      final repository = OfflineTaskRepository(
        remote: remote,
        store: store,
        sync: sync,
      );
      expect((await repository.fetchTasks()).tasks.single.id, existing.id);

      remote.offline = true;
      final updated = await repository.updateTask(existing.id, {
        'title': 'Edited offline',
        'status': 'In Progress',
      });
      expect(updated.title, 'Edited offline');
      expect(repository.pendingSyncCount, 1);

      remote.offline = false;
      await repository.syncPending();
      expect(repository.pendingSyncCount, 0);
      expect(remote.serverTasks.single.title, 'Edited offline');
      expect(remote.serverTasks.single.status, TaskStatus.inProgress);
      expect((await repository.fetchTasks()).tasks.single.title, 'Edited offline');
      repository.dispose();
    });

    test('replaces a pending offline edit with a delete when synced', () async {
      final remote = _RemoteTasks()..offline = false;
      final existing = await remote.createTask(
        TaskDraft(title: 'Delete me', dueDateTime: DateTime(2026, 12, 24)),
      );
      final sync = OfflineSyncService();
      final store = OfflineStore(fileProvider: () async => storeFile);
      final repository = OfflineTaskRepository(
        remote: remote,
        store: store,
        sync: sync,
      );
      await repository.fetchTasks();

      remote.offline = true;
      await repository.updateTask(existing.id, {'title': 'Edited'});
      await repository.deleteTask(existing.id);
      final raw = await store.read();
      final queue = offlineSectionQueue(offlineSection(raw, 'tasks'));
      expect(queue, hasLength(1));
      expect(queue.single.operation, 'delete');
      expect(queue.single.localId, existing.id);
      expect((await repository.fetchTasks()).tasks, isEmpty);

      remote.offline = false;
      expect(await sync.syncAll(), isTrue);
      expect(remote.serverTasks, isEmpty);
      expect(sync.pendingCount, 0);
      repository.dispose();
    });
  });

  group('OfflineReminderRepository', () {
    test('persists local reminders and does not queue deletes for local ids', () async {
      final remote = _RemoteReminders();
      final sync = OfflineSyncService();
      final store = OfflineStore(fileProvider: () async => storeFile);
      final repository = OfflineReminderRepository(
        remote: remote,
        store: store,
        sync: sync,
      );

      final created = await repository.createReminder(
        ReminderDraft(
          title: 'Offline reminder',
          notes: 'Check the oven',
          remindAt: DateTime(2026, 12, 20, 18),
          taskId: 'local-task-1',
          recurrenceType: 'daily',
        ),
      );
      expect(created.id, startsWith('local-reminder-'));
      expect(created.taskId, 'local-task-1');
      expect(repository.pendingSyncCount, 1);

      final edited = await repository.updateReminder(created.id, {
        'title': 'Updated reminder',
        'completed': true,
        'recurrence': {'type': 'weekly', 'interval': 2},
      });
      expect(edited.title, 'Updated reminder');
      expect(edited.completed, isTrue);
      expect(edited.recurrenceType, 'weekly');
      expect(edited.recurrenceInterval, 2);

      final raw = await store.read();
      final queue = offlineSectionQueue(offlineSection(raw, 'reminders'));
      expect(queue, hasLength(1));
      expect(queue.single.operation, 'create');
      expect(queue.single.payload['title'], 'Updated reminder');
      expect(queue.single.payload['completed'], isTrue);
      expect(queue.single.payload['taskId'], 'local-task-1');

      await repository.deleteReminder(created.id);
      expect(await repository.fetchReminders(), isEmpty);
      expect(repository.pendingSyncCount, 0);
      repository.dispose();
    });

    test('does not queue a create after a successful remote create', () async {
      final remote = _RemoteReminders()..offline = false;
      final sync = OfflineSyncService();
      final store = OfflineStore(fileProvider: () async => storeFile);
      final repository = OfflineReminderRepository(
        remote: remote,
        store: store,
        sync: sync,
      );

      final created = await repository.createReminder(
        ReminderDraft(
          title: 'Online reminder',
          remindAt: DateTime(2026, 12, 20, 12),
        ),
      );
      expect(created.id, 'server-reminder-1');
      expect(repository.pendingSyncCount, 0);
      final raw = await store.read();
      expect(
        offlineSectionQueue(offlineSection(raw, 'reminders')),
        isEmpty,
      );
      expect((await repository.fetchReminders()).single.title, 'Online reminder');
      repository.dispose();
    });

    test('syncs local task and reminder ids and completed state', () async {
      final remoteTasks = _RemoteTasks();
      final remoteReminders = _RemoteReminders();
      final sync = OfflineSyncService();
      final store = OfflineStore(fileProvider: () async => storeFile);
      final tasks = OfflineTaskRepository(
        remote: remoteTasks,
        store: store,
        sync: sync,
      );
      final reminders = OfflineReminderRepository(
        remote: remoteReminders,
        store: store,
        sync: sync,
      );

      final task = await tasks.createTask(
        TaskDraft(title: 'Offline task', dueDateTime: DateTime(2026, 12, 23)),
      );
      final reminder = await reminders.createReminder(
        ReminderDraft(
          title: 'Linked reminder',
          remindAt: DateTime(2026, 12, 23, 9),
          taskId: task.id,
        ),
      );
      await reminders.updateReminder(reminder.id, {'completed': true});
      expect(sync.pendingCount, 2);

      remoteTasks.offline = false;
      remoteReminders.offline = false;
      final synced = await sync.syncAll();
      expect(synced, isTrue);
      expect(sync.pendingCount, 0);

      expect(remoteTasks.serverTasks, hasLength(1));
      expect(remoteTasks.serverTasks.single.title, 'Offline task');
      expect(remoteReminders.createdDrafts, hasLength(1));
      expect(
        remoteReminders.createdDrafts.single.taskId,
        remoteTasks.serverTasks.single.id,
      );
      expect(remoteReminders.updates, hasLength(1));
      expect(remoteReminders.updates.single, {'completed': true});
      expect(remoteReminders.serverReminders.single.completed, isTrue);

      final cachedTasks = await tasks.fetchTasks();
      expect(cachedTasks.tasks.single.id, remoteTasks.serverTasks.single.id);
      final cachedReminders = await reminders.fetchReminders();
      expect(
        cachedReminders.single.taskId,
        remoteTasks.serverTasks.single.id,
      );
      expect(cachedReminders.single.completed, isTrue);
      tasks.dispose();
      reminders.dispose();
    });

    test('replaces a pending offline edit with a delete when synced', () async {
      final remote = _RemoteReminders()..offline = false;
      final sync = OfflineSyncService();
      final store = OfflineStore(fileProvider: () async => storeFile);
      final repository = OfflineReminderRepository(
        remote: remote,
        store: store,
        sync: sync,
      );
      final created = await repository.createReminder(
        ReminderDraft(
          title: 'Reminder to delete',
          remindAt: DateTime(2026, 12, 24, 9),
        ),
      );
      expect(created.id, 'server-reminder-1');
      await repository.fetchReminders();

      remote.offline = true;
      await repository.updateReminder(created.id, {'title': 'Edited'});
      await repository.deleteReminder(created.id);
      final raw = await store.read();
      final queue = offlineSectionQueue(offlineSection(raw, 'reminders'));
      expect(queue, hasLength(1));
      expect(queue.single.operation, 'delete');
      expect(queue.single.localId, created.id);
      expect(await repository.fetchReminders(), isEmpty);

      remote.offline = false;
      expect(await sync.syncAll(), isTrue);
      expect(remote.serverReminders, isEmpty);
      expect(sync.pendingCount, 0);
      repository.dispose();
    });
  });
}

Future<Directory> tempDirCreate() =>
    Directory.systemTemp.createTemp('taskflow_offline_repo_test_');
