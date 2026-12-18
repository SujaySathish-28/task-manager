import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/errors/api_exception.dart';
import '../../../core/models/reminder_item.dart';
import '../../../core/offline/offline_store.dart';
import '../../../core/offline/offline_sync_service.dart';
import 'reminder_repository.dart';

/// Offline-first reminder repository. Remote calls are still attempted first when
/// possible, but network failures fall back to an app-private cache and queue
/// mutations for sync instead of losing the user's change.
class OfflineReminderRepository extends ChangeNotifier
    implements ReminderRepository, OfflineSyncSource {
  OfflineReminderRepository({
    required ReminderRepository remote,
    required OfflineStore store,
    required OfflineSyncService sync,
  })  : _remote = remote,
        _store = store,
        _sync = sync {
    _sync.attach(this);
    unawaited(_refreshCounts());
  }

  static const String _key = 'reminders';

  final ReminderRepository _remote;
  final OfflineStore _store;
  final OfflineSyncService _sync;
  int _sequence = 0;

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
  Future<List<ReminderItem>> fetchReminders({bool? completed, bool upcoming = false}) async {
    try {
      final remoteItems = await _remote.fetchReminders(completed: completed, upcoming: upcoming);
      _sync.markOnline();
      await _store.update((data) {
        final section = offlineSection(data, _key);
        final existing = offlineSectionItems(section).toList();
        final fetchedIds = remoteItems.map((r) => r.id).toSet();
        final next = <Map<String, dynamic>>[];
        for (final entry in existing) {
          final entryStatus = OfflineSyncStatus.parse(entry['syncStatus']);
          final id = entry['id']?.toString() ?? '';
          if (entryStatus == OfflineSyncStatus.synced && !fetchedIds.contains(id)) continue;
          next.add(entry);
        }
        for (final item in remoteItems) {
          final serialized = _reminderToCache(item, OfflineSyncStatus.synced);
          final index = next.indexWhere((entry) => entry['id'] == item.id);
          if (index >= 0) {
            if (OfflineSyncStatus.parse(next[index]['syncStatus']) == OfflineSyncStatus.synced) {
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
      final pending = offlineSectionItems(section);
      final result = _applyFilters(pending, completed: completed, upcoming: upcoming);
      return result;
    } on ApiException catch (error) {
      if (!error.isNetworkError && error.statusCode != 503) rethrow;
      _sync.markOffline(error.message);
      return _readCachedReminders(completed: completed, upcoming: upcoming);
    } on Exception {
      _sync.markOffline('You are offline.');
      return _readCachedReminders(completed: completed, upcoming: upcoming);
    }
  }

  Future<List<ReminderItem>> _readCachedReminders({
    bool? completed,
    bool upcoming = false,
  }) async {
    final data = await _store.read();
    final section = offlineSection(data, _key);
    _updateCounts(section);
    notifyListeners();
    _sync.notifyChanged();
    final filtered = _applyFilters(offlineSectionItems(section), completed: completed, upcoming: upcoming);
    return filtered;
  }

  List<ReminderItem> _applyFilters(
    List<Map<String, dynamic>> items, {
    bool? completed,
    bool upcoming = false,
  }) {
    final result = items
        .map(_reminderFromCache)
        .where((item) {
          if (completed != null && item.completed != completed) return false;
          if (upcoming && (!item.remindAt.isAfter(DateTime.now().subtract(const Duration(minutes: 1))))) return false;
          return true;
        })
        .toList(growable: false);
    result.sort((a, b) => a.remindAt.compareTo(b.remindAt));
    return result;
  }

  @override
  Future<ReminderItem> createReminder(ReminderDraft draft) async {
    try {
      final item = await _remote.createReminder(draft);
      _sync.markOnline();
      await _store.update((data) {
        final section = offlineSection(data, _key);
        final items = offlineSectionItems(section).toList();
        items.removeWhere((entry) => entry['id'] == item.id);
        items.add(_reminderToCache(item, OfflineSyncStatus.synced));
        saveOfflineSection(
          data,
          _key,
          items,
          offlineSectionQueue(section),
        );
      });
      await _refreshCounts();
      return item;
    } on ApiException catch (error) {
      if (!error.isNetworkError && error.statusCode != 503) rethrow;
      _sync.markOffline(error.message);
      return _createLocalReminder(draft);
    }
  }

  Future<ReminderItem> _createLocalReminder(ReminderDraft draft) async {
    final now = DateTime.now();
    final id = _nextLocalId('reminder');
    final item = ReminderItem(
      id: id,
      title: draft.title.trim(),
      notes: draft.notes.trim(),
      remindAt: draft.remindAt,
      completed: false,
      taskId: draft.taskId,
      recurrenceType: draft.recurrenceType,
      recurrenceInterval: draft.recurrenceInterval,
      createdAt: now,
      updatedAt: now,
    );
    await _store.update((data) {
      final section = offlineSection(data, _key);
      final items = offlineSectionItems(section).toList();
      items.add(_reminderToCache(item, OfflineSyncStatus.pending));
      final queue = offlineSectionQueue(section).toList();
      queue.add(
        OfflineQueueEntry(
          id: _nextLocalId('queue'),
          entity: 'reminder',
          operation: 'create',
          localId: id,
          payload: draft.toJson(),
          createdAt: now,
        ),
      );
      saveOfflineSection(data, _key, items, queue);
    });
    await _refreshCounts();
    return item;
  }

  @override
  Future<ReminderItem> updateReminder(String id, Map<String, dynamic> changes) async {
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
        final item = await _remote.updateReminder(id, changes);
        _sync.markOnline();
        await _store.update((data) {
          final section = offlineSection(data, _key);
          final items = offlineSectionItems(section).toList();
          final index = items.indexWhere((entry) => entry['id'] == id);
          if (index >= 0) {
            items[index] = _reminderToCache(item, OfflineSyncStatus.synced);
          } else {
            items.add(_reminderToCache(item, OfflineSyncStatus.synced));
          }
          saveOfflineSection(data, _key, items, offlineSectionQueue(section));
        });
        await _refreshCounts();
        return item;
      } on ApiException catch (error) {
        if (!error.isNetworkError && error.statusCode != 503) rethrow;
        _sync.markOffline(error.message);
      }
    } else if (_sync.isOnline) {
      _sync.markOffline('Saved on this device. Sync is pending.');
    }

    return _updateLocalReminder(id, changes);
  }

  Future<ReminderItem> _updateLocalReminder(
    String id,
    Map<String, dynamic> changes,
  ) async {
    late ReminderItem updated;
    await _store.update((data) {
      final section = offlineSection(data, _key);
      final items = offlineSectionItems(section).toList();
      final index = items.indexWhere((entry) => entry['id'] == id);
      if (index < 0) {
        throw const ApiException('Reminder was not found on this device.');
      }
      final current = _reminderFromCache(items[index]);
      updated = _applyReminderChanges(current, changes);
      items[index] = _reminderToCache(updated, OfflineSyncStatus.pending);
      var queue = offlineSectionQueue(section).toList();
      final createIndex = queue.indexWhere(
        (entry) =>
            entry.entity == 'reminder' &&
            entry.operation == 'create' &&
            entry.localId == id,
      );
      if (createIndex >= 0) {
        final merged = Map<String, dynamic>.from(queue[createIndex].payload)
          ..addAll(_reminderChangesPayload(updated));
        queue[createIndex] = queue[createIndex].copyWith(payload: merged);
      } else {
        final updateIndex = queue.indexWhere(
          (entry) =>
              entry.entity == 'reminder' &&
              entry.operation == 'update' &&
              entry.localId == id,
        );
        if (updateIndex >= 0) {
          final merged = Map<String, dynamic>.from(queue[updateIndex].payload)
            ..addAll(_reminderChangesPayload(updated));
          queue[updateIndex] = queue[updateIndex].copyWith(payload: merged);
        } else if (!_isLocalId(id)) {
          queue.add(
            OfflineQueueEntry(
              id: _nextLocalId('queue'),
              entity: 'reminder',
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

  Map<String, dynamic> _reminderChangesPayload(ReminderItem item) => {
    'title': item.title,
    'notes': item.notes,
    'remindAt': item.remindAt.toUtc().toIso8601String(),
    'taskId': item.taskId,
    'completed': item.completed,
    'recurrence': {
      'type': item.recurrenceType,
      'interval': item.recurrenceInterval,
    },
  };

  ReminderItem _applyReminderChanges(ReminderItem current, Map<String, dynamic> changes) {
    var recurrenceType = current.recurrenceType;
    var recurrenceInterval = current.recurrenceInterval;
    final recurrence = changes['recurrence'];
    if (recurrence is Map) {
      final type = recurrence['type']?.toString();
      if (type != null && type.isNotEmpty) recurrenceType = type;
      final interval = (recurrence['interval'] as num?)?.toInt();
      if (interval != null && interval > 0) recurrenceInterval = interval;
    }
    if (changes.containsKey('recurrenceType')) {
      final type = changes['recurrenceType']?.toString();
      if (type != null && type.isNotEmpty) recurrenceType = type;
    }
    if (changes.containsKey('recurrenceInterval')) {
      final interval = (changes['recurrenceInterval'] as num?)?.toInt();
      if (interval != null && interval > 0) recurrenceInterval = interval;
    }
    final title = changes.containsKey('title')
        ? changes['title'].toString().trim()
        : current.title;
    final remindAt = changes.containsKey('remindAt')
        ? DateTime.tryParse(changes['remindAt'].toString())?.toLocal()
        : null;
    final taskId = changes.containsKey('taskId')
        ? (changes['taskId'] == null || changes['taskId'].toString().isEmpty
            ? null
            : changes['taskId'].toString())
        : current.taskId;
    return ReminderItem(
      id: current.id,
      title: title.isEmpty ? current.title : title,
      notes: changes.containsKey('notes')
          ? changes['notes'].toString().trim()
          : current.notes,
      remindAt: remindAt ?? current.remindAt,
      completed: changes.containsKey('completed')
          ? changes['completed'] as bool? ?? current.completed
          : current.completed,
      completedAt: changes.containsKey('completed')
          ? (changes['completed'] == true ? DateTime.now() : null)
          : current.completedAt,
      recurrenceType: recurrenceType,
      recurrenceInterval: recurrenceInterval,
      taskId: taskId,
      createdAt: current.createdAt,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> deleteReminder(String id) async {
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
        await _remote.deleteReminder(id);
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
            entity: 'reminder',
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

  @override
  Future<void> syncPending() async {
    while (true) {
      final data = await _store.read();
      final queue = offlineSectionQueue(offlineSection(data, _key));
      if (queue.isEmpty) break;
      final entry = queue.first;
      try {
        if (entry.operation == 'create') {
          final local = _reminderFromPayload(entry.payload);
          final snapshot = await _store.read();
          final cached = _findEntry(
            offlineSectionItems(offlineSection(snapshot, _key)),
            entry.localId,
          );
          final wasCompleted = cached?['completed'] == true;
          final remote = await _remote.createReminder(local);
          final needsCompletionSync = wasCompleted && !remote.completed;
          final stored = needsCompletionSync
              ? _reminderWithCompleted(remote, completed: true)
              : remote;
          await _store.update((data) {
            final section = offlineSection(data, _key);
            final items = offlineSectionItems(section).toList();
            final index = items.indexWhere(
              (item) => item['id'] == entry.localId,
            );
            if (index >= 0) {
              items[index] = _reminderToCache(
                stored,
                needsCompletionSync
                    ? OfflineSyncStatus.pending
                    : OfflineSyncStatus.synced,
              );
            } else {
              items.add(
                _reminderToCache(
                  stored,
                  needsCompletionSync
                      ? OfflineSyncStatus.pending
                      : OfflineSyncStatus.synced,
                ),
              );
            }
            var remaining = offlineSectionQueue(section)
                .where((queued) => queued.id != entry.id)
                .toList();
            if (remote.id != entry.localId) {
              remaining = rewriteOfflineQueueIds(
                remaining,
                entry.localId,
                remote.id,
              ).toList();
            }
            if (needsCompletionSync) {
              remaining.add(
                OfflineQueueEntry(
                  id: _nextLocalId('queue'),
                  entity: 'reminder',
                  operation: 'update',
                  localId: remote.id,
                  payload: const {'completed': true},
                  createdAt: DateTime.now(),
                ),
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
          final remote = await _remote.updateReminder(entry.localId, entry.payload);
          await _store.update((data) {
            final section = offlineSection(data, _key);
            final items = offlineSectionItems(section).toList();
            final index = items.indexWhere(
              (item) => item['id'] == entry.localId,
            );
            if (index >= 0) {
              items[index] = _reminderToCache(remote, OfflineSyncStatus.synced);
            }
            final remaining = offlineSectionQueue(section)
                .where((queued) => queued.id != entry.id)
                .toList();
            saveOfflineSection(data, _key, items, remaining);
          });
        } else if (entry.operation == 'delete') {
          await _remote.deleteReminder(entry.localId);
          await _store.update((data) {
            final section = offlineSection(data, _key);
            final items = offlineSectionItems(section).where((item) => item['id'] != entry.localId).toList();
            final remaining = offlineSectionQueue(section).where((queued) => queued.id != entry.id).toList();
            saveOfflineSection(data, _key, items, remaining);
          });
        } else {
          await _store.update((data) {
            final section = offlineSection(data, _key);
            final remaining = offlineSectionQueue(section).where((queued) => queued.id != entry.id).toList();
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

  ReminderDraft _reminderFromPayload(Map<String, dynamic> payload) {
    final recurrence = payload['recurrence'] is Map
        ? Map<String, dynamic>.from(payload['recurrence'] as Map)
        : const <String, dynamic>{};
    final rawTaskId = payload['taskId'];
    return ReminderDraft(
      title: payload['title']?.toString() ?? '',
      notes: payload['notes']?.toString() ?? '',
      remindAt: DateTime.tryParse(payload['remindAt']?.toString() ?? '') ??
          DateTime.now(),
      taskId: rawTaskId == null || rawTaskId.toString().isEmpty
          ? null
          : rawTaskId.toString(),
      recurrenceType: recurrence['type']?.toString() ?? 'none',
      recurrenceInterval: (recurrence['interval'] as num?)?.toInt() ?? 1,
    );
  }

  ReminderItem _reminderWithCompleted(
    ReminderItem item, {
    required bool completed,
  }) {
    return ReminderItem(
      id: item.id,
      title: item.title,
      notes: item.notes,
      remindAt: item.remindAt,
      completed: completed,
      taskId: item.taskId,
      completedAt: completed ? DateTime.now() : null,
      recurrenceType: item.recurrenceType,
      recurrenceInterval: item.recurrenceInterval,
      createdAt: item.createdAt,
      updatedAt: DateTime.now(),
    );
  }

  ReminderItem _reminderFromCache(Map<String, dynamic> json) {
    final recurrence = json['recurrence'] is Map
        ? Map<String, dynamic>.from(json['recurrence'] as Map)
        : const <String, dynamic>{};
    final rawTaskId = json['taskId'];
    return ReminderItem(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      notes: json['notes']?.toString() ?? '',
      remindAt: DateTime.tryParse(json['remindAt']?.toString() ?? '')?.toLocal() ?? DateTime.now(),
      completed: json['completed'] as bool? ?? false,
      taskId: rawTaskId == null || rawTaskId.toString().isEmpty
          ? null
          : rawTaskId.toString(),
      completedAt: DateTime.tryParse(json['completedAt']?.toString() ?? '')?.toLocal(),
      recurrenceType: recurrence['type']?.toString() ?? 'none',
      recurrenceInterval: (recurrence['interval'] as num?)?.toInt() ?? 1,
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '')?.toLocal(),
      updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? '')?.toLocal(),
    );
  }

  Map<String, dynamic> _reminderToCache(ReminderItem item, OfflineSyncStatus status) {
    final recurrence = item.recurrenceType != 'none'
        ? {'type': item.recurrenceType, 'interval': item.recurrenceInterval}
        : null;
    return {
      'id': item.id,
      'title': item.title,
      'notes': item.notes,
      'remindAt': item.remindAt.toUtc().toIso8601String(),
      'completed': item.completed,
      'taskId': item.taskId,
      'completedAt': item.completedAt?.toUtc().toIso8601String(),
      'createdAt': item.createdAt?.toUtc().toIso8601String(),
      'updatedAt': item.updatedAt?.toUtc().toIso8601String(),
      'syncStatus': status.storageValue,
      if (recurrence != null) 'recurrence': recurrence,
    };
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

  String _nextLocalId(String prefix) {
    _sequence++;
    return 'local-$prefix-${DateTime.now().microsecondsSinceEpoch}-$_sequence';
  }

  bool _isLocalId(String id) => id.startsWith('local-');
}
