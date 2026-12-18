import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/errors/api_exception.dart';
import '../../../core/models/task_item.dart';
import '../../../core/offline/offline_store.dart';
import '../../../core/offline/offline_sync_service.dart';
import 'task_repository.dart';

/// Offline-first task repository. Remote calls are still attempted first when
/// possible, but network failures fall back to an app-private cache and queue
/// mutations for sync instead of losing the user's change.
class OfflineTaskRepository extends ChangeNotifier
    implements TaskRepository, OfflineSyncSource {
  OfflineTaskRepository({
    required TaskRepository remote,
    required OfflineStore store,
    required OfflineSyncService sync,
  })  : _remote = remote,
        _store = store,
        _sync = sync {
    _sync.attach(this);
    unawaited(_refreshCounts());
  }

  static const String _key = 'tasks';

  final TaskRepository _remote;
  final OfflineStore _store;
  final OfflineSyncService _sync;
  int _sequence = 0;

  /// Statuses of tasks keyed by id, for sync tracking.
  Map<String, OfflineSyncStatus>? _statuses;

  @override
  int get pendingSyncCount {
    return _cachedPendingCount ?? 0;
  }

  @override
  int get failedSyncCount => _cachedFailedCount ?? 0;

  int? _cachedPendingCount;
  int? _cachedFailedCount;

  /// Refreshes the cached queue counters without touching the network.
  Future<void> _refreshCounts() async {
    final data = await _store.read();
    final section = offlineSection(data, _key);
    _lastItems = offlineSectionItems(section);
    _statuses = {
      for (final item in _lastItems)
        item['id']?.toString() ?? '':
            OfflineSyncStatus.parse(item['syncStatus']),
    };
    _updateCounts(section);
    notifyListeners();
    _sync.notifyChanged();
  }

  void _updateCounts(Map<String, dynamic> section) {
    _cachedPendingCount = offlineSectionQueue(section).length;
    _cachedFailedCount = offlineSectionItems(section)
        .where((item) => item['syncStatus'] == 'failed')
        .length;
  }

  @override
  Future<TaskPage> fetchTasks({
    String? search,
    TaskStatus? status,
    TaskPriority? priority,
    int page = 1,
    int limit = 100,
  }) async {
    final filtered = search != null && search.trim().isNotEmpty;
    try {
      final remotePage = await _remote.fetchTasks(
        search: search,
        status: status,
        priority: priority,
        page: page,
        limit: limit,
      );
      _sync.markOnline();
      await _store.update((data) {
        final section = offlineSection(data, _key);
        final existing = offlineSectionItems(section).toList();
        final fetchedIds = remotePage.tasks.map((task) => task.id).toSet();
        final next = <Map<String, dynamic>>[];
        for (final entry in existing) {
          final entryStatus = OfflineSyncStatus.parse(entry['syncStatus']);
          final id = entry['id']?.toString() ?? '';
          if (entryStatus == OfflineSyncStatus.synced &&
              !filtered &&
              !fetchedIds.contains(id)) {
            continue;
          }
          next.add(entry);
        }
        for (final task in remotePage.tasks) {
          final index = next.indexWhere((entry) => entry['id'] == task.id);
          final serialized = _taskToCache(task, OfflineSyncStatus.synced);
          if (index >= 0) {
            // Keep a locally modified pending copy if one exists.
            if (OfflineSyncStatus.parse(next[index]['syncStatus']) ==
                OfflineSyncStatus.synced) {
              next[index] = serialized;
            }
          } else {
            next.add(serialized);
          }
        }
        saveOfflineSection(
          data,
          _key,
          next,
          offlineSectionQueue(section),
        );
      });
      final cached = await _store.read();
      final section = offlineSection(cached, _key);
      _updateCounts(section);
      _sync.notifyChanged();
      final combined = _applyFilters(
        offlineSectionItems(section),
        search: search,
        status: status,
        priority: priority,
      );
      return TaskPage(
        tasks: combined,
        total: combined.length,
        page: 1,
        pages: combined.isEmpty ? 1 : ((combined.length + 99) ~/ 100),
      );
    } on ApiException catch (error) {
      if (!error.isNetworkError && error.statusCode != 503) rethrow;
      _sync.markOffline(error.message);
      return _readCachedPage(
        search: search,
        status: status,
        priority: priority,
        page: page,
        limit: limit,
      );
    } on Exception {
      _sync.markOffline('You are offline.');
      return _readCachedPage(
        search: search,
        status: status,
        priority: priority,
        page: page,
        limit: limit,
      );
    }
  }

  Future<TaskPage> _readCachedPage({
    String? search,
    TaskStatus? status,
    TaskPriority? priority,
    int page = 1,
    int limit = 100,
  }) async {
    final data = await _store.read();
    final section = offlineSection(data, _key);
    _updateCounts(section);
    notifyListeners();
    _sync.notifyChanged();
    final filtered = _applyFilters(
      offlineSectionItems(section),
      search: search,
      status: status,
      priority: priority,
    );
    final safeLimit = limit <= 0 ? 100 : limit;
    final safePage = page <= 0 ? 1 : page;
    final start = (safePage - 1) * safeLimit;
    final slice = start >= filtered.length
        ? <TaskItem>[]
        : filtered.sublist(
            start,
            (start + safeLimit).clamp(0, filtered.length),
          );
    return TaskPage(
      tasks: slice,
      total: filtered.length,
      page: safePage,
      pages: filtered.isEmpty
          ? 1
          : ((filtered.length + safeLimit - 1) ~/ safeLimit),
    );
  }

  List<TaskItem> _applyFilters(
    List<Map<String, dynamic>> items, {
    String? search,
    TaskStatus? status,
    TaskPriority? priority,
  }) {
    final query = search?.trim().toLowerCase() ?? '';
    final tasks = items
        .map(_taskFromCache)
        .where((task) {
          if (query.isNotEmpty &&
              !task.title.toLowerCase().contains(query) &&
              !task.description.toLowerCase().contains(query)) {
            return false;
          }
          if (status != null && task.status != status) return false;
          if (priority != null && task.priority != priority) return false;
          return true;
        })
        .toList(growable: false);
    tasks.sort((a, b) {
      final left = a.dueDateTime;
      final right = b.dueDateTime;
      if (left == null && right == null) return 0;
      if (left == null) return 1;
      if (right == null) return -1;
      return left.compareTo(right);
    });
    return tasks;
  }

  @override
  Future<TaskItem> createTask(TaskDraft draft) async {
    try {
      final task = await _remote.createTask(draft);
      await _store.update((data) {
        final section = offlineSection(data, _key);
        final items = offlineSectionItems(section).toList();
        items.removeWhere((entry) => entry['id'] == task.id);
        items.add(_taskToCache(task, OfflineSyncStatus.synced));
        saveOfflineSection(data, _key, items, offlineSectionQueue(section));
      });
      await _refreshCounts();
      return task;
    } on ApiException catch (error) {
      if (!error.isNetworkError && error.statusCode != 503) rethrow;
      _sync.markOffline(error.message);
      return _createLocalTask(draft);
    }
  }

  Future<TaskItem> _createLocalTask(TaskDraft draft) async {
    final now = DateTime.now();
    final id = _nextLocalId('task');
    final task = TaskItem(
      id: id,
      title: draft.title.trim(),
      description: draft.description.trim(),
      dueDateTime: draft.dueDateTime,
      priority: draft.priority,
      status: draft.status,
      createdAt: now,
      updatedAt: now,
    );
    await _store.update((data) {
      final section = offlineSection(data, _key);
      final items = offlineSectionItems(section).toList();
      items.add(_taskToCache(task, OfflineSyncStatus.pending));
      final queue = offlineSectionQueue(section).toList();
      queue.add(
        OfflineQueueEntry(
          id: _nextLocalId('queue'),
          entity: 'task',
          operation: 'create',
          localId: id,
          payload: draft.toJson(),
          createdAt: now,
        ),
      );
      saveOfflineSection(data, _key, items, queue);
    });
    await _refreshCounts();
    return task;
  }

  @override
  Future<TaskItem> updateTask(String id, Map<String, dynamic> changes) async {
    final data = await _store.read();
    final section = offlineSection(data, _key);
    final existing = _findEntry(offlineSectionItems(section), id);
    final localOnly =
        _isLocalId(id) ||
        (existing != null &&
            OfflineSyncStatus.parse(existing['syncStatus']) !=
                OfflineSyncStatus.synced);

    if (!localOnly) {
      try {
        final task = await _remote.updateTask(id, changes);
        _sync.markOnline();
        await _store.update((data) {
          final section = offlineSection(data, _key);
          final items = offlineSectionItems(section).toList();
          final index = items.indexWhere((entry) => entry['id'] == id);
          if (index >= 0) {
            items[index] = _taskToCache(task, OfflineSyncStatus.synced);
          } else {
            items.add(_taskToCache(task, OfflineSyncStatus.synced));
          }
          saveOfflineSection(data, _key, items, offlineSectionQueue(section));
        });
        await _refreshCounts();
        return task;
      } on ApiException catch (error) {
        if (!error.isNetworkError && error.statusCode != 503) rethrow;
        _sync.markOffline(error.message);
      }
    } else if (_sync.isOnline) {
      _sync.markOffline('Saved on this device. Sync is pending.');
    }

    return _updateLocalTask(id, changes);
  }

  Future<TaskItem> _updateLocalTask(
    String id,
    Map<String, dynamic> changes,
  ) async {
    late TaskItem updated;
    await _store.update((data) {
      final section = offlineSection(data, _key);
      final items = offlineSectionItems(section).toList();
      final index = items.indexWhere((entry) => entry['id'] == id);
      if (index < 0) {
        throw const ApiException('Task was not found on this device.');
      }
      final current = _taskFromCache(items[index]);
      updated = _applyTaskChanges(current, changes);
      items[index] = <String, dynamic>{
        ..._taskToCache(updated, OfflineSyncStatus.pending),
        if (items[index]['syncError'] != null) 'syncError': null,
      };
      var queue = offlineSectionQueue(section).toList();
      final createIndex = queue.indexWhere(
        (entry) =>
            entry.entity == 'task' &&
            entry.operation == 'create' &&
            entry.localId == id,
      );
      if (createIndex >= 0) {
        final merged = Map<String, dynamic>.from(queue[createIndex].payload)
          ..addAll(_taskChangesPayload(updated));
        queue[createIndex] = queue[createIndex].copyWith(payload: merged);
      } else {
        final updateIndex = queue.indexWhere(
          (entry) =>
              entry.entity == 'task' &&
              entry.operation == 'update' &&
              entry.localId == id,
        );
        if (updateIndex >= 0) {
          final merged = Map<String, dynamic>.from(queue[updateIndex].payload)
            ..addAll(_taskChangesPayload(updated));
          queue[updateIndex] = queue[updateIndex].copyWith(payload: merged);
        } else if (!_isLocalId(id)) {
          queue.add(
            OfflineQueueEntry(
              id: _nextLocalId('queue'),
              entity: 'task',
              operation: 'update',
              localId: id,
              payload: Map<String, dynamic>.from(changes),
              createdAt: DateTime.now(),
            ),
          );
        }
      }
      saveOfflineSection(data, _key, items, queue);
    });
    await _refreshCounts();
    return updated;
  }

  Map<String, dynamic> _taskChangesPayload(TaskItem task) => {
    'title': task.title,
    'description': task.description,
    'priority': task.priority.apiValue,
    'status': task.status.apiValue,
    'dueDateTime': task.dueDateTime?.toUtc().toIso8601String(),
  };

  TaskItem _applyTaskChanges(TaskItem current, Map<String, dynamic> changes) {
    return TaskItem(
      id: current.id,
      title: changes.containsKey('title')
          ? changes['title']?.toString().trim() ?? current.title
          : current.title,
      description: changes.containsKey('description')
          ? changes['description']?.toString() ?? current.description
          : current.description,
      priority: changes.containsKey('priority')
          ? TaskPriority.fromApi(changes['priority']?.toString())
          : current.priority,
      status: changes.containsKey('status')
          ? TaskStatus.fromApi(changes['status']?.toString())
          : current.status,
      dueDateTime: changes.containsKey('dueDateTime')
          ? DateTime.tryParse(changes['dueDateTime']?.toString() ?? '')?.toLocal()
          : current.dueDateTime,
      createdAt: current.createdAt,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> deleteTask(String id) async {
    final data = await _store.read();
    final section = offlineSection(data, _key);
    final existing = _findEntry(offlineSectionItems(section), id);
    final localOnly =
        _isLocalId(id) ||
        (existing != null &&
            OfflineSyncStatus.parse(existing['syncStatus']) !=
                OfflineSyncStatus.synced);

    if (!localOnly) {
      try {
        await _remote.deleteTask(id);
        _sync.markOnline();
        await _store.update((data) {
          final section = offlineSection(data, _key);
          final items = offlineSectionItems(section)
              .where((entry) => entry['id'] != id)
              .toList();
          final queue = offlineSectionQueue(section)
              .where((entry) => entry.localId != id)
              .toList();
          saveOfflineSection(data, _key, items, queue);
        });
        await _refreshCounts();
        return;
      } on ApiException catch (error) {
        if (!error.isNetworkError && error.statusCode != 503) rethrow;
        _sync.markOffline(error.message);
      }
    }

    await _store.update((data) {
      final section = offlineSection(data, _key);
      final items = offlineSectionItems(section)
          .where((entry) => entry['id'] != id)
          .toList();
      var queue = offlineSectionQueue(section)
          .where((entry) => entry.localId != id)
          .toList();
      if (!_isLocalId(id)) {
        queue.add(
          OfflineQueueEntry(
            id: _nextLocalId('queue'),
            entity: 'task',
            operation: 'delete',
            localId: id,
            payload: const <String, dynamic>{},
            createdAt: DateTime.now(),
          ),
        );
      }
      saveOfflineSection(data, _key, items, queue);
    });
    await _refreshCounts();
  }

  Map<String, dynamic>? _findEntry(
    List<Map<String, dynamic>> items,
    String id,
  ) {
    for (final entry in items) {
      if (entry['id']?.toString() == id) return entry;
    }
    return null;
  }

  @override
  Future<void> syncPending() async {
    while (true) {
      final data = await _store.read();
      final queue = offlineSectionQueue(offlineSection(data, _key));
      if (queue.isEmpty) break;
      final entry = queue.first;
      try {
        if (entry.operation == 'create') {
          final draft = _draftFromPayload(entry.payload);
          final remote = await _remote.createTask(draft);
          await _store.update((data) {
            final section = offlineSection(data, _key);
            final items = offlineSectionItems(section).toList();
            final index = items.indexWhere(
              (item) => item['id'] == entry.localId,
            );
            if (index >= 0) {
              items[index] = _taskToCache(remote, OfflineSyncStatus.synced);
            } else {
              items.add(_taskToCache(remote, OfflineSyncStatus.synced));
            }
            var remaining = offlineSectionQueue(section)
                .where((queued) => queued.id != entry.id)
                .toList();
            if (remote.id != entry.localId) {
              remaining = rewriteOfflineQueueIds(
                remaining,
                entry.localId,
                remote.id,
              );
            }
            saveOfflineSection(data, _key, items, remaining);
            if (remote.id != entry.localId) {
              rewriteOfflineStoreIds(
                data,
                entry.localId,
                remote.id,
                exceptKey: _key,
              );
            }
          });
        } else if (entry.operation == 'update') {
          final remote = await _remote.updateTask(entry.localId, entry.payload);
          await _store.update((data) {
            final section = offlineSection(data, _key);
            final items = offlineSectionItems(section).toList();
            final index = items.indexWhere(
              (item) => item['id'] == entry.localId,
            );
            if (index >= 0) {
              items[index] = _taskToCache(remote, OfflineSyncStatus.synced);
            }
            final remaining = offlineSectionQueue(section)
                .where((queued) => queued.id != entry.id)
                .toList();
            saveOfflineSection(data, _key, items, remaining);
          });
        } else if (entry.operation == 'delete') {
          await _remote.deleteTask(entry.localId);
          await _store.update((data) {
            final section = offlineSection(data, _key);
            final items = offlineSectionItems(section)
                .where((item) => item['id'] != entry.localId)
                .toList();
            final remaining = offlineSectionQueue(section)
                .where((queued) => queued.id != entry.id)
                .toList();
            saveOfflineSection(data, _key, items, remaining);
          });
        } else {
          await _store.update((data) {
            final section = offlineSection(data, _key);
            final remaining = offlineSectionQueue(section)
                .where((queued) => queued.id != entry.id)
                .toList();
            saveOfflineSection(
              data,
              _key,
              offlineSectionItems(section),
              remaining,
            );
          });
        }
        _sync.markOnline();
      } on ApiException catch (error) {
        if (error.isNetworkError ||
            error.isUnauthorized ||
            (error.statusCode ?? 0) >= 500) {
          rethrow;
        }
        // Permanent server rejection: remove from the replay queue, mark the
        // local entity as failed so the UI can show it honestly.
        await _store.update((data) {
          final section = offlineSection(data, _key);
          final items = offlineSectionItems(section).toList();
          final index = items.indexWhere(
            (item) => item['id'] == entry.localId,
          );
          if (index >= 0) {
            items[index] = {
              ...items[index],
              'syncStatus': OfflineSyncStatus.failed.storageValue,
              'syncError': error.message,
            };
          }
          final remaining = offlineSectionQueue(section)
              .where((queued) => queued.id != entry.id)
              .toList();
          saveOfflineSection(data, _key, items, remaining);
        });
      }
      await _refreshCounts();
    }
    await _refreshCounts();
  }

  TaskDraft _draftFromPayload(Map<String, dynamic> payload) {
    return TaskDraft(
      title: payload['title']?.toString() ?? '',
      description: payload['description']?.toString() ?? '',
      dueDateTime: DateTime.tryParse(
        payload['dueDateTime']?.toString() ?? '',
      )?.toLocal(),
      priority: TaskPriority.fromApi(payload['priority']?.toString()),
      status: TaskStatus.fromApi(payload['status']?.toString()),
    );
  }

  Future<void> refreshStatuses() async {
    final data = await _store.read();
    final section = offlineSection(data, _key);
    _statuses = {
      for (final item in offlineSectionItems(section))
        item['id']?.toString() ?? '':
            OfflineSyncStatus.parse(item['syncStatus']),
    };
  }

  Future<OfflineSyncStatus> syncStatusForTask(String id) async {
    if (_isLocalId(id)) return OfflineSyncStatus.pending;
    await refreshStatuses();
    return _statuses?[id] ?? OfflineSyncStatus.synced;
  }

  String? syncErrorForTask(String id) {
    for (final entry in _lastItems) {
      if (entry['id'] == id) return entry['syncError']?.toString();
    }
    return null;
  }

  List<Map<String, dynamic>> _lastItems = const [];

  /// No longer exposes _lastWriteQueued publicly; use sync status instead.

  Future<void> clearLocalCache() async {
    await _store.update((data) {
      data.remove(_key);
    });
    await _refreshCounts();
  }

  String _nextLocalId(String prefix) {
    _sequence++;
    return 'local-$prefix-${DateTime.now().microsecondsSinceEpoch}-$_sequence';
  }

  bool _isLocalId(String id) => id.startsWith('local-');

  Map<String, dynamic> _taskToCache(
    TaskItem task,
    OfflineSyncStatus status,
  ) {
    return {
      'id': task.id,
      'title': task.title,
      'description': task.description,
      'priority': task.priority.apiValue,
      'status': task.status.apiValue,
      'dueDateTime': task.dueDateTime?.toUtc().toIso8601String(),
      'createdAt': task.createdAt?.toUtc().toIso8601String(),
      'updatedAt': task.updatedAt?.toUtc().toIso8601String(),
      'syncStatus': status.storageValue,
    };
  }

  TaskItem _taskFromCache(Map<String, dynamic> json) {
    return TaskItem(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      priority: TaskPriority.fromApi(json['priority']?.toString()),
      status: TaskStatus.fromApi(json['status']?.toString()),
      dueDateTime: DateTime.tryParse(
        json['dueDateTime']?.toString() ?? '',
      )?.toLocal(),
      createdAt: DateTime.tryParse(
        json['createdAt']?.toString() ?? '',
      )?.toLocal(),
      updatedAt: DateTime.tryParse(
        json['updatedAt']?.toString() ?? '',
      )?.toLocal(),
    );
  }
}
