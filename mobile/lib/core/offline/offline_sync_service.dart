import 'package:flutter/foundation.dart';

import '../errors/api_exception.dart';

/// Implemented by offline-first repositories so the sync center can aggregate
/// pending work and replay it when connectivity returns.
abstract interface class OfflineSyncSource {
  int get pendingSyncCount;
  int get failedSyncCount;
  Future<void> syncPending();
}

/// Shared connectivity/sync status shown in Settings and used to keep spoken
/// confirmations truthful ("saved on this device, will sync later").
class OfflineSyncService extends ChangeNotifier {
  final List<OfflineSyncSource> _sources = [];
  bool _online = true;
  bool _syncing = false;
  String? _lastError;
  DateTime? _lastSyncedAt;
  String? _lastSyncMessage;

  bool get isOnline => _online;
  bool get isSyncing => _syncing;
  String? get lastError => _lastError;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  String? get lastSyncMessage => _lastSyncMessage;

  int get pendingCount =>
      _sources.fold(0, (sum, source) => sum + source.pendingSyncCount);
  int get failedCount =>
      _sources.fold(0, (sum, source) => sum + source.failedSyncCount);
  bool get hasPendingChanges => pendingCount > 0 || failedCount > 0;

  void attach(OfflineSyncSource source) {
    if (_sources.contains(source)) return;
    _sources.add(source);
    notifyListeners();
  }

  void markOnline() {
    var changed = !_online;
    if (!_online) {
      _online = true;
      _lastError = null;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  void markOffline([String? message]) {
    final changed = _online || (message != null && message != _lastError);
    _online = false;
    if (message != null && message.isNotEmpty) {
      _lastError = message;
    }
    if (changed) notifyListeners();
  }

  void notifyChanged() {
    notifyListeners();
  }

  /// Replays every queued mutation. Returns true when all queues are empty.
  Future<bool> syncAll() async {
    if (_syncing) return false;
    _syncing = true;
    _lastError = null;
    _lastSyncMessage = null;
    notifyListeners();
    var succeeded = true;
    try {
      for (final source in _sources) {
        try {
          await source.syncPending();
        } on ApiException catch (error) {
          succeeded = false;
          _lastError = error.message;
          if (error.isNetworkError) {
            _online = false;
          }
          break;
        } catch (_) {
          succeeded = false;
          _lastError = 'Sync could not finish. Please try again.';
          break;
        }
      }
      if (succeeded) {
        _online = true;
        _lastSyncedAt = DateTime.now();
        _lastSyncMessage = pendingCount == 0
            ? 'Everything is synced.'
            : 'Some changes still need attention.';
        if (failedCount > 0) _lastSyncMessage = null;
      }
    } finally {
      _syncing = false;
      notifyListeners();
    }
    return succeeded && pendingCount == 0 && failedCount == 0;
  }
}
