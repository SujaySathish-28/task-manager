import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Persistent state of a local entity relative to the Taskflow server.
enum OfflineSyncStatus {
  synced,
  pending,
  failed;

  static OfflineSyncStatus parse(Object? value) {
    return switch (value?.toString()) {
      'pending' => OfflineSyncStatus.pending,
      'failed' => OfflineSyncStatus.failed,
      _ => OfflineSyncStatus.synced,
    };
  }

  String get storageValue => name;

  String get label => switch (this) {
    OfflineSyncStatus.synced => 'Synced',
    OfflineSyncStatus.pending => 'Waiting to sync',
    OfflineSyncStatus.failed => 'Sync failed',
  };
}

/// A single queued local write that must be replayed against the API once the
/// device is back online.
class OfflineQueueEntry {
  const OfflineQueueEntry({
    required this.id,
    required this.entity,
    required this.operation,
    required this.localId,
    required this.payload,
    required this.createdAt,
    this.error,
  });

  final String id;

  /// `task`, `reminder`, `todoList`, or `todoItem`.
  final String entity;

  /// `create`, `update`, or `delete`.
  final String operation;
  final String localId;
  final Map<String, dynamic> payload;
  final DateTime createdAt;
  final String? error;

  OfflineQueueEntry copyWith({
    String? id,
    String? entity,
    String? operation,
    String? localId,
    Map<String, dynamic>? payload,
    DateTime? createdAt,
    String? error,
    bool clearError = false,
  }) {
    return OfflineQueueEntry(
      id: id ?? this.id,
      entity: entity ?? this.entity,
      operation: operation ?? this.operation,
      localId: localId ?? this.localId,
      payload: payload ?? this.payload,
      createdAt: createdAt ?? this.createdAt,
      error: clearError ? null : error ?? this.error,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'entity': entity,
    'operation': operation,
    'localId': localId,
    'payload': payload,
    'createdAt': createdAt.toUtc().toIso8601String(),
    if (error != null) 'error': error,
  };

  factory OfflineQueueEntry.fromJson(Map<String, dynamic> json) {
    final rawPayload = json['payload'];
    return OfflineQueueEntry(
      id: json['id']?.toString() ?? '',
      entity: json['entity']?.toString() ?? '',
      operation: json['operation']?.toString() ?? '',
      localId: json['localId']?.toString() ?? '',
      payload: rawPayload is Map
          ? Map<String, dynamic>.from(rawPayload)
          : const <String, dynamic>{},
      createdAt:
          DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.now(),
      error: json['error']?.toString(),
    );
  }
}

/// JSON-file backed cache used by the local-first repositories.
///
/// Data lives in app-private support storage (`offline/offline_cache.json`),
/// writes are serialized and atomic, and corrupted files fall back to an empty
/// snapshot instead of crashing the app.
class OfflineStore {
  OfflineStore({Future<File> Function()? fileProvider})
    : _fileProvider = fileProvider ?? _defaultFileProvider;

  final Future<File> Function() _fileProvider;
  Future<File>? _fileFuture;
  Future<void> _tail = Future<void>.value();

  static Future<File> _defaultFileProvider() async {
    final support = await getApplicationSupportDirectory();
    return File(p.join(support.path, 'offline', 'offline_cache.json'));
  }

  Future<File> _resolveFile() {
    return _fileFuture ??= _fileProvider();
  }

  Future<Map<String, dynamic>> read() {
    return _serialized(() async {
      final file = await _resolveFile();
      return _readFile(file);
    });
  }

  /// Runs [action] exclusively, then persists the mutated [data] map.
  ///
  /// The callback may modify [data] in place; its return value is passed back
  /// to the caller. If [action] throws, nothing is written.
  Future<T> update<T>(
    FutureOr<T> Function(Map<String, dynamic> data) action,
  ) {
    return _serialized(() async {
      final file = await _resolveFile();
      final data = await _readFile(file);
      final result = await action(data);
      await _writeFile(file, data);
      return result;
    });
  }

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<Map<String, dynamic>> _readFile(File file) async {
    try {
      if (!await file.exists()) return <String, dynamic>{};
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return <String, dynamic>{};
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // Corrupted cache: keep a backup for debugging and start clean.
      try {
        await file.rename('${file.path}.corrupt');
      } catch (_) {}
    }
    return <String, dynamic>{};
  }

  Future<void> _writeFile(File file, Map<String, dynamic> data) async {
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(data), flush: true);
    try {
      await temp.rename(file.path);
    } on FileSystemException {
      // Windows/Android rename over existing can fail; fall back to copy.
      await temp.copy(file.path);
      if (await temp.exists()) await temp.delete();
    }
  }
}

Map<String, dynamic> offlineSection(Map<String, dynamic> data, String key) {
  final raw = data[key];
  final section = raw is Map
      ? Map<String, dynamic>.from(raw)
      : <String, dynamic>{};
  final items = section['items'];
  final queue = section['queue'];
  section['items'] = items is List
      ? List<dynamic>.from(items)
      : <dynamic>[];
  section['queue'] = queue is List
      ? List<dynamic>.from(queue)
      : <dynamic>[];
  data[key] = section;
  return section;
}

List<Map<String, dynamic>> offlineSectionItems(
  Map<String, dynamic> section,
) {
  final raw = section['items'];
  if (raw is! List) return <Map<String, dynamic>>[];
  return raw
      .whereType<Map>()
      .map((entry) => Map<String, dynamic>.from(entry))
      .toList(growable: false);
}

List<OfflineQueueEntry> offlineSectionQueue(Map<String, dynamic> section) {
  final raw = section['queue'];
  if (raw is! List) return const <OfflineQueueEntry>[];
  return raw
      .whereType<Map>()
      .map((entry) => OfflineQueueEntry.fromJson(Map<String, dynamic>.from(entry)))
      .toList(growable: false);
}

void saveOfflineSection(
  Map<String, dynamic> data,
  String key,
  List<Map<String, dynamic>> items,
  List<OfflineQueueEntry> queue,
) {
  data[key] = <String, dynamic>{
    'items': items,
    'queue': queue.map((entry) => entry.toJson()).toList(growable: false),
  };
}

/// Replaces references to a temporary local id with the server id once a
/// queued create succeeds (used for todo lists/items and task/reminder ids).
Object? replaceOfflineIdValue(Object? value, String oldId, String newId) {
  if (value is String) return value == oldId ? newId : value;
  if (value is List) {
    return value
        .map((entry) => replaceOfflineIdValue(entry, oldId, newId))
        .toList(growable: false);
  }
  if (value is Map) {
    return <String, dynamic>{
      for (final entry in value.entries)
        entry.key.toString(): replaceOfflineIdValue(
          entry.value,
          oldId,
          newId,
        ),
    };
  }
  return value;
}

List<OfflineQueueEntry> rewriteOfflineQueueIds(
  List<OfflineQueueEntry> queue,
  String oldId,
  String newId,
) {
  return queue.map((entry) {
    final payload = replaceOfflineIdValue(
      entry.payload,
      oldId,
      newId,
    );
    return entry.copyWith(
      localId: entry.localId == oldId ? newId : entry.localId,
      payload: payload is Map
          ? Map<String, dynamic>.from(payload)
          : entry.payload,
    );
  }).toList(growable: false);
}

/// Replaces references to a temporary local id across every cached offline
/// section (items and queued payloads), excluding [exceptKey] which the caller
/// is already rewriting.
void rewriteOfflineStoreIds(
  Map<String, dynamic> data,
  String oldId,
  String newId, {
  String? exceptKey,
}) {
  for (final key in data.keys.toList(growable: false)) {
    if (key == exceptKey) continue;
    final raw = data[key];
    if (raw is! Map) continue;
    final section = Map<String, dynamic>.from(raw);
    if (section['items'] is! List && section['queue'] is! List) continue;
    final replaced = replaceOfflineIdValue(section, oldId, newId);
    if (replaced is Map) {
      data[key] = Map<String, dynamic>.from(replaced);
    }
  }
}
