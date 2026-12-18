import 'package:flutter/foundation.dart';

import '../../../core/models/alarm_item.dart';
import '../data/alarm_repository.dart';

class AlarmController extends ChangeNotifier {
  AlarmController(this._repository);
  final AlarmRepository _repository;

  List<AlarmItem> _items = const [];
  bool _loading = false;
  bool _loaded = false;
  String? _error;

  List<AlarmItem> get items => _items;
  bool get loading => _loading;
  String? get error => _error;

  Future<void> load({bool force = false}) async {
    if (_loading || (_loaded && !force)) return;
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      _items = await _repository.fetchAlarms();
      _loaded = true;
    } catch (_) {
      _error = 'Could not load alarms.';
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> save(AlarmItem alarm) async {
    _error = null;
    try {
      _items = await _repository.saveAlarm(alarm);
    } catch (_) {
      _error = 'Could not save alarm.';
    }
    notifyListeners();
  }

  Future<void> delete(String id) async {
    _error = null;
    try {
      _items = await _repository.deleteAlarm(id);
    } catch (_) {
      _error = 'Could not delete alarm.';
    }
    notifyListeners();
  }

  Future<void> toggle(AlarmItem alarm, bool enabled) => save(alarm.copyWith(enabled: enabled));

  void reset() {
    _items = const [];
    _loading = false;
    _loaded = false;
    _error = null;
    notifyListeners();
  }
}
