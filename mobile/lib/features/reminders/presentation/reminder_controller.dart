import 'package:flutter/foundation.dart';

import '../../../core/errors/api_exception.dart';
import '../../../core/models/reminder_item.dart';
import '../../../core/notifications/notification_service.dart';
import '../data/reminder_repository.dart';

class ReminderController extends ChangeNotifier {
  ReminderController(this._repository, this._notifications);

  final ReminderRepository _repository;
  final NotificationService _notifications;

  List<ReminderItem> _items = const [];
  bool _loading = false;
  bool _saving = false;
  String? _error;
  bool _loaded = false;

  List<ReminderItem> get items => _items;
  List<ReminderItem> get upcoming => _items.where((r) => !r.completed && r.remindAt.isAfter(DateTime.now().subtract(const Duration(minutes: 1)))).toList()
    ..sort((a, b) => a.remindAt.compareTo(b.remindAt));
  List<ReminderItem> get completed => _items.where((r) => r.completed).toList()..sort((a, b) => b.remindAt.compareTo(a.remindAt));
  bool get loading => _loading;
  bool get saving => _saving;
  String? get error => _error;
  bool get loaded => _loaded;

  Future<void> load({bool force = false}) async {
    if (_loading || (_loaded && !force)) return;
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      _items = await _repository.fetchReminders();
      _loaded = true;
      try {
        await _notifications.syncReminders(_items);
      } catch (_) {
        // Reminder data stays available even if notification sync fails.
      }
    } on ApiException catch (e) {
      _error = e.message;
    } catch (_) {
      _error = 'Could not load reminders.';
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<bool> create(ReminderDraft draft) async => _mutate(() async {
        final item = await _repository.createReminder(draft);
        _items = [..._items, item];
        await _scheduleReminder(item, requestPermissions: true);
      });

  Future<bool> update(String id, Map<String, dynamic> changes) async => _mutate(() async {
        final item = await _repository.updateReminder(id, changes);
        _items = _items.map((r) => r.id == id ? item : r).toList();
        await _scheduleReminder(item, requestPermissions: true);
      });

  Future<void> _scheduleReminder(
    ReminderItem item, {
    bool requestPermissions = false,
  }) async {
    try {
      await _notifications.scheduleReminder(
        item,
        requestPermissions: requestPermissions,
      );
    } catch (_) {
      // Keep the reminder saved even when notification scheduling fails.
    }
  }

  Future<bool> toggleCompleted(ReminderItem item) => update(item.id, {'completed': !item.completed});

  Future<bool> delete(String id) async => _mutate(() async {
        await _repository.deleteReminder(id);
        _items = _items.where((r) => r.id != id).toList();
        try {
          await _notifications.cancelReminder(id);
        } catch (_) {
          // Best effort cancellation.
        }
      });

  Future<bool> _mutate(Future<void> Function() action) async {
    if (_saving) return false;
    _saving = true;
    _error = null;
    notifyListeners();
    try {
      await action();
      return true;
    } on ApiException catch (e) {
      _error = e.message;
      return false;
    } catch (_) {
      _error = 'Something went wrong. Please try again.';
      return false;
    } finally {
      _saving = false;
      notifyListeners();
    }
  }

  void reset() {
    _items = const [];
    _loading = false;
    _saving = false;
    _error = null;
    _loaded = false;
    notifyListeners();
  }
}
