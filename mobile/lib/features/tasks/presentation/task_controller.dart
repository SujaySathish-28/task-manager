import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/errors/api_exception.dart';
import '../../../core/models/task_item.dart';
import '../../../core/notifications/notification_service.dart';
import '../data/task_repository.dart';

class TaskController extends ChangeNotifier {
  TaskController(this._repository, {NotificationService? notifications})
    : _notifications = notifications;

  final TaskRepository _repository;
  final NotificationService? _notifications;

  List<TaskItem> _tasks = const [];
  bool _loading = false;
  bool _mutating = false;
  String? _error;
  String? _notice;
  int _total = 0;
  String _search = '';
  TaskStatus? _statusFilter;
  TaskPriority? _priorityFilter;
  Timer? _searchDebounce;
  int _requestId = 0;
  bool _disposed = false;
  bool _syncedNotificationsOnce = false;

  List<TaskItem> get tasks => _tasks;
  bool get loading => _loading;
  bool get mutating => _mutating;
  String? get error => _error;
  String? get notice => _notice;
  int get total => _total;
  String get search => _search;
  TaskStatus? get statusFilter => _statusFilter;
  TaskPriority? get priorityFilter => _priorityFilter;
  bool get hasFilters =>
      _search.trim().isNotEmpty ||
      _statusFilter != null ||
      _priorityFilter != null;

  Future<void> load({bool showLoading = true}) async {
    final requestId = ++_requestId;
    if (showLoading) {
      _loading = true;
      _error = null;
      _notify();
    }
    try {
      final page = await _repository.fetchTasks(
        search: _search,
        status: _statusFilter,
        priority: _priorityFilter,
      );
      if (requestId != _requestId) return;
      _tasks = page.tasks;
      _total = page.total;
      _error = null;
      if (!_syncedNotificationsOnce &&
          !hasFilters &&
          _notifications != null) {
        _syncedNotificationsOnce = true;
        try {
          await _notifications.syncTasks(page.tasks);
        } catch (_) {
          // Task data is still loaded even if notification scheduling fails.
        }
      }
    } on ApiException catch (error) {
      if (requestId != _requestId) return;
      _error = error.message;
    } catch (_) {
      if (requestId != _requestId) return;
      _error = 'Could not load your tasks.';
    } finally {
      if (requestId == _requestId) {
        _loading = false;
        _notify();
      }
    }
  }

  void setSearch(String value) {
    _search = value;
    _notify();
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), load);
  }

  void setStatusFilter(TaskStatus? status) {
    if (_statusFilter == status) return;
    _statusFilter = status;
    load();
  }

  void setPriorityFilter(TaskPriority? priority) {
    if (_priorityFilter == priority) return;
    _priorityFilter = priority;
    load();
  }

  void clearFilters() {
    _search = '';
    _statusFilter = null;
    _priorityFilter = null;
    load();
  }

  Future<bool> createTask(TaskDraft draft) {
    return _mutate<TaskItem>(
      () => _repository.createTask(draft),
      'Task created.',
      onSaved: (task) => _scheduleTask(task, requestPermissions: true),
    );
  }

  Future<bool> updateTask(String id, Map<String, dynamic> changes) {
    return _mutate<TaskItem>(
      () => _repository.updateTask(id, changes),
      'Task updated.',
      onSaved: (task) => _scheduleTask(task, requestPermissions: true),
    );
  }

  Future<bool> setCompleted(TaskItem task, bool completed) {
    return _mutate<TaskItem>(
      () => _repository.updateTask(task.id, {
        'status': completed ? 'Completed' : 'Pending',
      }),
      completed ? 'Task completed.' : 'Task reopened.',
      onSaved: (updated) => _scheduleTask(updated),
    );
  }

  Future<bool> deleteTask(TaskItem task) {
    return _mutate<TaskItem>(
      () async {
        await _repository.deleteTask(task.id);
        return task;
      },
      'Task deleted.',
      onSaved: (deleted) => _cancelTask(deleted.id),
    );
  }

  Future<void> _scheduleTask(
    TaskItem task, {
    bool requestPermissions = false,
  }) async {
    final notifications = _notifications;
    if (notifications == null) return;
    try {
      await notifications.scheduleTask(
        task,
        requestPermissions: requestPermissions,
      );
    } catch (_) {
      // Keep the task saved even when notification scheduling fails.
    }
  }

  Future<void> _cancelTask(String id) async {
    final notifications = _notifications;
    if (notifications == null) return;
    try {
      await notifications.cancelTask(id);
    } catch (_) {
      // Best effort cancellation.
    }
  }

  Future<bool> _mutate<T>(
    Future<T> Function() operation,
    String successMessage, {
    Future<void> Function(T result)? onSaved,
  }) async {
    if (_mutating) return false;
    _mutating = true;
    _error = null;
    _notice = null;
    _notify();
    try {
      final result = await operation();
      if (onSaved != null) {
        try {
          await onSaved(result);
        } catch (_) {
          // Notification scheduling must not discard a saved task change.
        }
      }
      _notice = successMessage;
      await load(showLoading: false);
      return true;
    } on ApiException catch (error) {
      _error = error.message;
      return false;
    } catch (_) {
      _error = 'The task change could not be saved.';
      return false;
    } finally {
      _mutating = false;
      _notify();
    }
  }

  void clearFeedback() {
    if (_error == null && _notice == null) return;
    _error = null;
    _notice = null;
    _notify();
  }

  void reset() {
    _searchDebounce?.cancel();
    _requestId++;
    _tasks = const [];
    _total = 0;
    _search = '';
    _statusFilter = null;
    _priorityFilter = null;
    _error = null;
    _notice = null;
    _loading = false;
    _mutating = false;
    _syncedNotificationsOnce = false;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _searchDebounce?.cancel();
    super.dispose();
  }
}
