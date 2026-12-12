import '../../../core/models/task_item.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/response_data.dart';

class TaskPage {
  const TaskPage({
    required this.tasks,
    required this.total,
    required this.page,
    required this.pages,
  });

  final List<TaskItem> tasks;
  final int total;
  final int page;
  final int pages;
}

abstract interface class TaskRepository {
  Future<TaskPage> fetchTasks({
    String? search,
    TaskStatus? status,
    TaskPriority? priority,
    int page = 1,
    int limit = 100,
  });

  Future<TaskItem> createTask(TaskDraft draft);
  Future<TaskItem> updateTask(String id, Map<String, dynamic> changes);
  Future<void> deleteTask(String id);
}

class HttpTaskRepository implements TaskRepository {
  HttpTaskRepository(this._api);

  final ApiClient _api;

  @override
  Future<TaskPage> fetchTasks({
    String? search,
    TaskStatus? status,
    TaskPriority? priority,
    int page = 1,
    int limit = 100,
  }) async {
    final query = <String, String>{'page': '$page', 'limit': '$limit'};
    if (search != null && search.trim().isNotEmpty) {
      query['search'] = search.trim();
    }
    if (status != null) query['status'] = status.apiValue;
    if (priority != null) query['priority'] = priority.apiValue;

    final payload = await _api.get('/tasks', query: query);
    final data = responseData(payload);
    final tasksJson = data['tasks'];
    final pagination = data['pagination'];
    return TaskPage(
      tasks: tasksJson is List
          ? tasksJson
                .whereType<Map>()
                .map(
                  (json) => TaskItem.fromJson(Map<String, dynamic>.from(json)),
                )
                .toList(growable: false)
          : const [],
      total: pagination is Map
          ? (pagination['total'] as num?)?.toInt() ?? 0
          : 0,
      page: pagination is Map
          ? (pagination['page'] as num?)?.toInt() ?? page
          : page,
      pages: pagination is Map
          ? (pagination['pages'] as num?)?.toInt() ?? 1
          : 1,
    );
  }

  @override
  Future<TaskItem> createTask(TaskDraft draft) async {
    final payload = await _api.post('/tasks', body: draft.toJson());
    return _taskFrom(payload);
  }

  @override
  Future<TaskItem> updateTask(String id, Map<String, dynamic> changes) async {
    final payload = await _api.patch('/tasks/$id', body: changes);
    return _taskFrom(payload);
  }

  @override
  Future<void> deleteTask(String id) async {
    await _api.delete('/tasks/$id');
  }

  TaskItem _taskFrom(Map<String, dynamic> payload) {
    final taskJson = responseData(payload)['task'];
    if (taskJson is! Map) {
      throw const FormatException('Task was missing from the response.');
    }
    return TaskItem.fromJson(Map<String, dynamic>.from(taskJson));
  }
}
