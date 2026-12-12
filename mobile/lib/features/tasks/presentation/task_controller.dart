import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/errors/api_exception.dart';
import '../../../core/models/task_item.dart';
import '../data/task_repository.dart';

class TaskController extends ChangeNotifier {
  TaskController(this._repository);

  final TaskRepository _repository;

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
    return _mutate(() => _repository.createTask(draft), 'Task created.');
  }

  Future<bool> updateTask(String id, Map<String, dynamic> changes) {
    return _mutate(() => _repository.updateTask(id, changes), 'Task updated.');
  }

  Future<bool> setCompleted(TaskItem task, bool completed) {
    return _mutate(
      () => _repository.updateTask(task.id, {
        'status': completed ? 'Completed' : 'Pending',
      }),
      completed ? 'Task completed.' : 'Task reopened.',
    );
  }

  Future<bool> deleteTask(TaskItem task) {
    return _mutate(() async {
      await _repository.deleteTask(task.id);
      return task;
    }, 'Task deleted.');
  }

  Future<bool> _mutate(
    Future<Object?> Function() operation,
    String successMessage,
  ) async {
    if (_mutating) return false;
    _mutating = true;
    _error = null;
    _notice = null;
    _notify();
    try {
      await operation();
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
