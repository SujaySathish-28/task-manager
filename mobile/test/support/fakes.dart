import 'package:taskflow_mobile/core/errors/api_exception.dart';
import 'package:taskflow_mobile/core/models/task_item.dart';
import 'package:taskflow_mobile/core/models/user.dart';
import 'package:taskflow_mobile/features/auth/data/auth_repository.dart';
import 'package:taskflow_mobile/features/tasks/data/task_repository.dart';

class FakeAuthRepository implements AuthRepository {
  FakeAuthRepository({this.restoredUser, this.loginError, this.signupError});

  User? restoredUser;
  ApiException? loginError;
  ApiException? signupError;
  int logoutCalls = 0;
  int clearCalls = 0;

  @override
  Future<AuthSession> login({
    required String email,
    required String password,
  }) async {
    final error = loginError;
    if (error != null) throw error;
    return AuthSession(
      user: User(id: 'user-1', name: 'Ada Lovelace', email: email),
      token: 'test-token',
    );
  }

  @override
  Future<AuthSession> signup({
    required String name,
    required String email,
    required String password,
  }) async {
    final error = signupError;
    if (error != null) throw error;
    return AuthSession(
      user: User(id: 'user-1', name: name, email: email),
      token: 'test-token',
    );
  }

  @override
  Future<User?> restoreSession() async => restoredUser;

  @override
  Future<void> logout() async {
    logoutCalls++;
  }

  @override
  Future<void> clearLocalSession() async {
    clearCalls++;
  }
}

class FakeTaskRepository implements TaskRepository {
  FakeTaskRepository(List<TaskItem> tasks) : _tasks = [...tasks];

  final List<TaskItem> _tasks;
  int fetchCount = 0;

  @override
  Future<TaskPage> fetchTasks({
    String? search,
    TaskStatus? status,
    TaskPriority? priority,
    int page = 1,
    int limit = 100,
  }) async {
    fetchCount++;
    final filtered = _tasks
        .where((task) {
          final matchesSearch =
              search == null ||
              search.trim().isEmpty ||
              task.title.toLowerCase().contains(search.toLowerCase());
          final matchesStatus = status == null || task.status == status;
          final matchesPriority = priority == null || task.priority == priority;
          return matchesSearch && matchesStatus && matchesPriority;
        })
        .toList(growable: false);
    return TaskPage(
      tasks: filtered,
      total: filtered.length,
      page: page,
      pages: 1,
    );
  }

  @override
  Future<TaskItem> createTask(TaskDraft draft) async {
    final task = TaskItem(
      id: 'task-${_tasks.length + 1}',
      title: draft.title.trim(),
      description: draft.description.trim(),
      priority: draft.priority,
      status: draft.status,
      dueDateTime: draft.dueDateTime,
    );
    _tasks.add(task);
    return task;
  }

  @override
  Future<TaskItem> updateTask(String id, Map<String, dynamic> changes) async {
    final index = _tasks.indexWhere((task) => task.id == id);
    final current = _tasks[index];
    final updated = TaskItem(
      id: current.id,
      title: changes['title']?.toString() ?? current.title,
      description: changes['description']?.toString() ?? current.description,
      priority: changes['priority'] == null
          ? current.priority
          : TaskPriority.fromApi(changes['priority'].toString()),
      status: changes['status'] == null
          ? current.status
          : TaskStatus.fromApi(changes['status'].toString()),
      dueDateTime: changes.containsKey('dueDateTime')
          ? DateTime.tryParse(changes['dueDateTime']?.toString() ?? '')
          : current.dueDateTime,
    );
    _tasks[index] = updated;
    return updated;
  }

  @override
  Future<void> deleteTask(String id) async {
    _tasks.removeWhere((task) => task.id == id);
  }
}
