import 'dart:math';

import '../../../core/models/alarm_item.dart';
import '../../../core/notifications/notification_service.dart';

abstract interface class AlarmRepository {
  Future<List<AlarmItem>> fetchAlarms();
  Future<List<AlarmItem>> saveAlarm(AlarmItem alarm);
  Future<List<AlarmItem>> deleteAlarm(String id);
}

class LocalAlarmRepository implements AlarmRepository {
  LocalAlarmRepository(this._notifications);
  final NotificationService _notifications;

  @override
  Future<List<AlarmItem>> fetchAlarms() => _notifications.loadAlarms();

  @override
  Future<List<AlarmItem>> saveAlarm(AlarmItem alarm) async {
    final alarms = await _notifications.loadAlarms();
    final idx = alarms.indexWhere((a) => a.id == alarm.id);
    final next = [...alarms];
    if (idx >= 0) {
      await _notifications.cancelAlarm(alarms[idx]);
      next[idx] = alarm;
    } else {
      next.add(alarm);
    }
    next.sort((a, b) => (a.hour * 60 + a.minute).compareTo(b.hour * 60 + b.minute));
    await _notifications.saveAlarms(next);
    await _notifications.scheduleAlarm(alarm, requestPermissions: true);
    return next;
  }

  @override
  Future<List<AlarmItem>> deleteAlarm(String id) async {
    final alarms = await _notifications.loadAlarms();
    final target = alarms.where((a) => a.id == id).cast<AlarmItem?>().firstWhere((a) => true, orElse: () => null);
    if (target != null) await _notifications.cancelAlarm(target);
    final next = alarms.where((a) => a.id != id).toList();
    await _notifications.saveAlarms(next);
    return next;
  }

  static AlarmItem create({required String label, required int hour, required int minute, required AlarmRepeat repeat, int? weekday}) {
    final rand = Random();
    return AlarmItem(
      id: '${DateTime.now().microsecondsSinceEpoch}-${rand.nextInt(0x7fffffff)}',
      label: label,
      hour: hour,
      minute: minute,
      enabled: true,
      repeat: repeat,
      notificationId: 500000 + rand.nextInt(400000),
      weekday: weekday,
    );
  }
}
