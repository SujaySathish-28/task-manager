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
  bool _lastWriteQueued = false;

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
      _lastWriteQueued = false;
      _sync.markOnline();
      await _store.update((data) {
        final section = offlineSection(data, _key);
        final items = offlineSectionItems(section).toList();
        items.removeWhere((entry) => entry['id'] == item.id);
        items.add(_reminderToCache(item, OfflineSyncStatus.synced));
        final queue = offlineSectionQueue(section).toList();
        queue.add(
          OfflineQueueEntry(
            id: _nextLocalId('queue'),
            entity: 'reminder',
            operation: 'create',
            localId: item.id,
            payload: draft.toJson(),
            createdAt: DateTime.now(),
          ),
        );
        saveOfflineSection(data, _key, items, queue);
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
      recurrenceType: draft.recurrenceType,
      recurrenceInterval: draft.recurrenceInterval,
      createdAt: now,
      updatedAt: now,
    );
    _lastWriteQueued = true;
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
    final existing = offlineSectionItems(section)
        .where((entry) => entry['id'] == id)
        .cast<Map<String, dynamic>>()
        .firstWhere((entry) => true);
    final localOnly =
        _isLocalId(id) ||
        existing == null ||
        OfflineSyncStatus.parse(existing['syncStatus']) != OfflineSyncStatus.synced;

    if (!localOnly) {
      try {
        final item = await _remote.updateReminder(id, changes);
        _lastWriteQueued = false;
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
    _lastWriteQueued = true;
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
            ..addAll(changes);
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
    'recurrence': {'type': item.recurrenceType, 'interval': item.recurrenceInterval},
  };

  ReminderItem _applyReminderChanges(ReminderItem current, Map<String, dynamic> changes) {
    return ReminderItem(
      id: current.id,
      title: changes.containsKey('title')
          ? changes['title'].toString().trim().isNotEmpty
              ? changes['title'].toString().trim()
              : current.title
          : current.title,
      notes: changes.containsKey('notes')
          ? changes['notes'].toString().trim().isNotEmpty
              ? changes['notes'].toString().trim()
              : current.notes
          : current.notes,
      remindAt: changes.containsKey('remindAt')
          ? DateTime.tryParse(changes['remindAt'].toString()) ?? current.remindAt
          : current.remindAt,
      completed: changes.containsKey('completed')
          ? changes['completed'] as bool? ?? current.completed
          : current.completed,
      recurrenceType: changes.containsKey('recurrenceType')
          ? changes['recurrenceType'].toString() ?? current.recurrenceType
          : current.recurrenceType,
      recurrenceInterval: changes.containsKey('recurrenceInterval')
          ? (changes['recurrenceInterval'] as num?)?.toInt() ?? current.recurrenceInterval
          : current.recurrenceInterval,
      createdAt: current.createdAt,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> deleteReminder(String id) async {
    final data = await _store.read();
    final section = offlineSection(data, _key);
    final existing = offlineSectionItems(section)
        .where((entry) => entry['id'] == id)
        .cast<Map<String, dynamic>>()
        .firstWhere((entry) => true);
    final localOnly = _isLocalId(id) ||
        existing == null ||
        OfflineSyncStatus.parse(existing['syncStatus']) != OfflineSyncStatus.synced;

    if (!localOnly) {
      try {
        await _remote.deleteReminder(id);
        _lastWriteQueued = false;
        _sync.markOnline();
        await _store.update((data) {
          final section = offlineSection(data, _key);
          final items = offlineSectionItems(section).where((entry) => entry['id'] != id).toList();
          var queue = offlineSectionQueue(section).where((entry) => entry.localId != id).toList();
          if (!_isLocalId(id) && existing != null) {
            queue = queue
                .where(
                  (entry) =>
                      !(entry.localId == id && entry.operation != 'delete'),
                )
                .toList();
          }
          saveOfflineSection(data, _key, items, queue);
        });
        await _refreshCounts();
        return;
      } on ApiException catch (error) {
        if (!error.isNetworkError && error.statusCode != 503) rethrow;
        _sync.markOffline(error.message);
      }
    } else {
      _lastWriteQueued = true;
    }

    await _store.update((data) {
      final section = offlineSection(data, _key);
      final items = offlineSectionItems(section).where((entry) => entry['id'] != id).toList();
      var queue = offlineSectionQueue(section).where((entry) => !(entry.localId == id && entry.operation != 'delete')).toList();
      if (!_isLocalId(id) && existing != null) {
        queue = queue
            .where(
              (entry) => !(entry.localId == id && entry.operation == 'delete'),
            )
            .toList();
      }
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
          final remote = await _remote.createReminder(local);
          await _store.update((data) {
            final section = offlineSection(data, _key);
            final items = offlineSectionItems(section).toList();
            final index = items.indexWhere(
              (item) => item['id'] == entry.localId,
            );
            if (index >= 0) {
              items[index] = _reminderToCache(remote, OfflineSyncStatus.synced);
            } else {
              items.add(_reminderToCache(remote, OfflineSyncStatus.synced));
            }
            var remaining = offlineSectionQueue(section)
                .where((queued) => queued.id != entry.id)
                .toList();
            if (remote.id != entry.localId) {
              remaining = rewriteOfflineQueueIds(remaining, entry.localId, remote.id);
            }
            saveOfflineSection(data, _key, items, remaining);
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
    return ReminderDraft(
      title: payload['title']?.toString() ?? '',
      notes: payload['notes']?.toString() ?? '',
      remindAt: DateTime.tryParse(payload['remindAt']?.toString() ?? '') ?? DateTime.now(),
      taskId: payload['taskId'],
      recurrenceType: payload['recurrence']?['type']?.toString() ?? 'none',
      recurrenceInterval: (payload['recurrence']?['interval'] as num?)?.toInt() ?? 1,
    );
  }

  ReminderItem _reminderFromCache(Map<String, dynamic> json) {
    final recurrence = json['recurrence'] is Map
        ? Map<String, dynamic>.from(json['recurrence'] as Map)
        : const <String, dynamic>{};
    return ReminderItem(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      notes: json['notes']?.toString() ?? '',
      remindAt: DateTime.tryParse(json['remindAt']?.toString() ?? '')?.toLocal() ?? DateTime.now(),
      completed: json['completed'] as bool? ?? false,
      taskId: json['taskId']?.toString() ?? '',
      completedAt: DateTime.tryParse(json['completedAt']?.toString() ?? '')?.toLocal(),
      recurrenceType: recurrence['type']?.toString() ?? 'none',
      recurrenceInterval: (recurrence['interval'] ?? 0).toInt(),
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
      'syncStatus': status.storageValue,
      if (recurrence != null) 'recurrence': recurrence,
    };
  }

  String _nextLocalId(String prefix) {
    _sequence++;
    return 'local-$prefix-${DateTime.now().microsecondsSinceEpoch}-$_sequence';
  }

  bool _isLocalId(String id) => id.startsWith('local-');
}
