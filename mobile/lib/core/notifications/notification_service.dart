import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import '../config/app_config.dart';
import '../models/alarm_item.dart';
import '../models/reminder_item.dart';

const _reminderChannelId = 'taskflow_reminders';
const _alarmChannelId = 'taskflow_alarms';
const _reminderActionDone = 'reminder_done';
const _alarmActionDismiss = 'alarm_dismiss';
const _alarmActionSnooze = 'alarm_snooze';
const _prefsBaseUrlKey = 'taskflow_api_base_url';
const _prefsAlarmsKey = 'taskflow_local_alarms';

const AndroidNotificationChannel _reminderChannel = AndroidNotificationChannel(
  _reminderChannelId,
  'Reminders',
  description: 'Task and personal reminders',
  importance: Importance.high,
);
const AndroidNotificationChannel _alarmChannel = AndroidNotificationChannel(
  _alarmChannelId,
  'Alarms',
  description: 'Scheduled alarms',
  importance: Importance.max,
  playSound: true,
  enableVibration: true,
);

@pragma('vm:entry-point')
void notificationTapBackground(NotificationResponse response) {
  unawaited(NotificationService.handleBackgroundAction(response));
}

class NotificationService {
  NotificationService({FlutterLocalNotificationsPlugin? plugin})
      : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  bool _initialized = false;

  static final FlutterLocalNotificationsPlugin backgroundPlugin = FlutterLocalNotificationsPlugin();

  Future<void> initialize({String? apiBaseUrl}) async {
    if (_initialized) return;
    tz.initializeTimeZones();
    try {
      final tzInfo = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(tzInfo.identifier));
    } catch (_) {
      tz.setLocalLocation(tz.UTC);
    }
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const settings = InitializationSettings(android: android);
    await _plugin.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: (response) =>
          unawaited(handleBackgroundAction(response, plugin: _plugin)),
      onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
    );
    final androidImpl = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await androidImpl?.createNotificationChannel(_reminderChannel);
    await androidImpl?.createNotificationChannel(_alarmChannel);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefsBaseUrlKey,
      apiBaseUrl ?? AppConfig.apiBaseUrl,
    );
    _initialized = true;
  }

  Future<void> updateApiBaseUrl(String apiBaseUrl) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsBaseUrlKey, apiBaseUrl);
  }

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  Future<bool> requestPermission() async {
    if (!Platform.isAndroid) return true;
    final enabled = await _android?.requestNotificationsPermission();
    return enabled ?? true;
  }

  Future<bool> areNotificationsEnabled() async {
    if (!Platform.isAndroid) return true;
    return await _android?.areNotificationsEnabled() ?? true;
  }

  Future<bool> canScheduleExactAlarms() async {
    if (!Platform.isAndroid) return true;
    return await _android?.canScheduleExactNotifications() ?? false;
  }

  Future<bool> requestExactAlarmPermission() async {
    if (!Platform.isAndroid) return true;
    return await _android?.requestExactAlarmsPermission() ?? false;
  }

  Future<void> showNow({required String title, required String body, String? payload}) async {
    await _plugin.show(
      id: DateTime.now().millisecondsSinceEpoch.remainder(100000000),
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _reminderChannelId,
          _reminderChannel.name,
          channelDescription: _reminderChannel.description,
          importance: Importance.high,
          priority: Priority.high,
        ),
      ),
      payload: payload,
    );
  }

  static int reminderNotificationId(String reminderId) => reminderId.hashCode & 0x3fffffff;

  Future<void> scheduleReminder(ReminderItem reminder) async {
    if (reminder.completed) {
      await cancelReminder(reminder.id);
      return;
    }
    final when = reminder.remindAt;
    final now = DateTime.now();
    final next = when.isAfter(now) ? when : _nextRecurrence(when, reminder.recurrenceType, reminder.recurrenceInterval);
    if (next == null || next.isBefore(now)) return;
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        _reminderChannelId,
        _reminderChannel.name,
        channelDescription: _reminderChannel.description,
        importance: Importance.high,
        priority: Priority.high,
        category: AndroidNotificationCategory.reminder,
        visibility: NotificationVisibility.private,
        actions: const [AndroidNotificationAction(_reminderActionDone, 'Mark done', showsUserInterface: false)],
      ),
    );
    final payload = 'reminder:${reminder.id}';
    final id = reminderNotificationId(reminder.id);
    final mode = await _scheduleMode();
    final scheduledDate = tz.TZDateTime.from(next, tz.local);
    if (reminder.recurrenceType == 'none') {
      await _plugin.zonedSchedule(id: id, title: reminder.title, body: reminder.notes.isEmpty ? 'Taskflow reminder' : reminder.notes,
          scheduledDate: scheduledDate, notificationDetails: details, androidScheduleMode: mode, payload: payload);
    } else {
      final components = _matchComponents(reminder.recurrenceType);
      if (components == null) {
        await _plugin.zonedSchedule(id: id, title: reminder.title, body: reminder.notes.isEmpty ? 'Taskflow reminder' : reminder.notes,
            scheduledDate: scheduledDate, notificationDetails: details, androidScheduleMode: mode, payload: payload);
      } else {
        await _plugin.zonedSchedule(id: id, title: reminder.title, body: reminder.notes.isEmpty ? 'Taskflow reminder' : reminder.notes,
            scheduledDate: scheduledDate, notificationDetails: details, androidScheduleMode: mode, matchDateTimeComponents: components, payload: payload);
      }
    }
  }

  Future<void> cancelReminder(String reminderId) => _plugin.cancel(id: reminderNotificationId(reminderId));

  Future<void> syncReminders(List<ReminderItem> reminders) async {
    final pending = await _plugin.pendingNotificationRequests();
    for (final request in pending) {
      if ((request.payload ?? '').startsWith('reminder:')) {
        await _plugin.cancel(id: request.id);
      }
    }
    for (final reminder in reminders) {
      if (!reminder.completed) await scheduleReminder(reminder);
    }
  }

  Future<AndroidScheduleMode> _scheduleMode() async {
    final exact = await canScheduleExactAlarms();
    return exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle;
  }

  static DateTimeComponents? _matchComponents(String type) {
    switch (type) {
      case 'daily':
        return DateTimeComponents.time;
      case 'weekly':
        return DateTimeComponents.dayOfWeekAndTime;
      default:
        return null;
    }
  }

  static DateTime? _nextRecurrence(DateTime from, String type, int interval) {
    if (type == 'none') return null;
    var next = from;
    final now = DateTime.now();
    for (var i = 0; i < 400 && !next.isAfter(now); i++) {
      switch (type) {
        case 'daily':
          next = next.add(Duration(days: interval));
          break;
        case 'weekly':
          next = next.add(Duration(days: 7 * interval));
          break;
        case 'monthly':
          final month = next.month + interval;
          final year = next.year + ((month - 1) ~/ 12);
          final normalizedMonth = ((month - 1) % 12) + 1;
          final day = next.day.clamp(1, DateTime(year, normalizedMonth + 1, 0).day);
          next = DateTime(year, normalizedMonth, day, next.hour, next.minute);
          break;
        default:
          return null;
      }
    }
    return next.isAfter(now) ? next : null;
  }

  Future<List<AlarmItem>> loadAlarms() async {
    final prefs = await SharedPreferences.getInstance();
    return AlarmItem.decodeList(prefs.getString(_prefsAlarmsKey));
  }

  Future<void> saveAlarms(List<AlarmItem> alarms) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsAlarmsKey, AlarmItem.encodeList(alarms));
  }

  Future<void> scheduleAlarm(AlarmItem alarm) async {
    if (!alarm.enabled) {
      await cancelAlarm(alarm);
      return;
    }
    final mode = await _scheduleMode();
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        _alarmChannelId,
        _alarmChannel.name,
        channelDescription: _alarmChannel.description,
        importance: Importance.max,
        priority: Priority.max,
        category: AndroidNotificationCategory.alarm,
        fullScreenIntent: true,
        visibility: NotificationVisibility.public,
        audioAttributesUsage: AudioAttributesUsage.alarm,
        actions: const [
          AndroidNotificationAction(_alarmActionDismiss, 'Dismiss', showsUserInterface: false, cancelNotification: true),
          AndroidNotificationAction(_alarmActionSnooze, 'Snooze 5 min', showsUserInterface: false),
        ],
      ),
    );
    final payload = 'alarm:${alarm.id}';
    final now = tz.TZDateTime.now(tz.local);

    Future<void> scheduleOne(int id, tz.TZDateTime when, {DateTimeComponents? match}) async {
      await _plugin.zonedSchedule(id: id, title: alarm.label.isEmpty ? 'Alarm' : alarm.label, body: 'Taskflow alarm',
          scheduledDate: when, notificationDetails: details, androidScheduleMode: mode, matchDateTimeComponents: match, payload: payload);
    }

    tz.TZDateTime nextTime(int hour, int minute) {
      var scheduled = tz.TZDateTime(tz.local, now.year, now.month, now.day, hour, minute);
      if (!scheduled.isAfter(now)) scheduled = scheduled.add(const Duration(days: 1));
      return scheduled;
    }

    switch (alarm.repeat) {
      case AlarmRepeat.once:
        await scheduleOne(alarm.notificationId, nextTime(alarm.hour, alarm.minute));
        break;
      case AlarmRepeat.daily:
        await scheduleOne(alarm.notificationId, nextTime(alarm.hour, alarm.minute), match: DateTimeComponents.time);
        break;
      case AlarmRepeat.weekly:
        final weekday = alarm.weekday ?? now.weekday;
        var scheduled = tz.TZDateTime(tz.local, now.year, now.month, now.day, alarm.hour, alarm.minute);
        while (scheduled.weekday != weekday || !scheduled.isAfter(now)) {
          scheduled = scheduled.add(const Duration(days: 1));
        }
        await scheduleOne(alarm.notificationId, scheduled, match: DateTimeComponents.dayOfWeekAndTime);
        break;
      case AlarmRepeat.weekdays:
        for (var day = DateTime.monday; day <= DateTime.friday; day++) {
          var scheduled = tz.TZDateTime(tz.local, now.year, now.month, now.day, alarm.hour, alarm.minute);
          while (scheduled.weekday != day || !scheduled.isAfter(now)) {
            scheduled = scheduled.add(const Duration(days: 1));
          }
          await scheduleOne(alarm.notificationId + day, scheduled, match: DateTimeComponents.dayOfWeekAndTime);
        }
        break;
    }
  }

  Future<void> cancelAlarm(AlarmItem alarm) async {
    if (alarm.repeat == AlarmRepeat.weekdays) {
      for (var day = DateTime.monday; day <= DateTime.friday; day++) {
        await _plugin.cancel(id: alarm.notificationId + day);
      }
    } else {
      await _plugin.cancel(id: alarm.notificationId);
    }
  }

  Future<void> rescheduleAllAlarms() async {
    final alarms = await loadAlarms();
    for (final alarm in alarms) {
      await cancelAlarm(alarm);
      if (alarm.enabled) await scheduleAlarm(alarm);
    }
  }

  static Future<void> handleBackgroundAction(NotificationResponse response, {FlutterLocalNotificationsPlugin? plugin}) async {
    final action = response.actionId;
    final payload = response.payload ?? '';
    if (action == null && !payload.startsWith('alarm:') && !payload.startsWith('reminder:')) return;
    final localPlugin = plugin ?? backgroundPlugin;
    if (plugin == null) {
      tz.initializeTimeZones();
      try {
        final tzInfo = await FlutterTimezone.getLocalTimezone();
        tz.setLocalLocation(tz.getLocation(tzInfo.identifier));
      } catch (_) {
        tz.setLocalLocation(tz.UTC);
      }
      const android = AndroidInitializationSettings('@mipmap/ic_launcher');
      await localPlugin.initialize(settings: const InitializationSettings(android: android));
    }

    if (payload.startsWith('reminder:')) {
      final reminderId = payload.substring('reminder:'.length);
      if (action == _reminderActionDone) {
        await _markReminderDone(reminderId);
        await localPlugin.cancel(id: reminderNotificationId(reminderId));
      }
      return;
    }

    if (payload.startsWith('alarm:')) {
      final alarmId = payload.substring('alarm:'.length);
      if (action == _alarmActionDismiss || action == null) {
        await _disableOneShotAlarm(alarmId);
      } else if (action == _alarmActionSnooze) {
        await _snoozeAlarm(alarmId, localPlugin);
      }
    }
  }

  static Future<void> _markReminderDone(String reminderId) async {
    try {
      const storage = FlutterSecureStorage();
      final token = await storage.read(key: 'taskflow.mobile.session_token');
      final prefs = await SharedPreferences.getInstance();
      final baseUrl = prefs.getString(_prefsBaseUrlKey) ?? AppConfig.apiBaseUrl;
      if (token == null || token.isEmpty) return;
      final uri = Uri.parse('$baseUrl/reminders/$reminderId');
      await http.patch(uri,
          headers: {'Authorization': 'Bearer $token', 'Content-Type': 'application/json', 'Accept': 'application/json'},
          body: jsonEncode({'completed': true})).timeout(const Duration(seconds: 10));
    } catch (_) {
      // Offline or unavailable; app will reconcile on next open.
    }
  }

  static Future<void> _disableOneShotAlarm(String alarmId) async {
    final prefs = await SharedPreferences.getInstance();
    final alarms = AlarmItem.decodeList(prefs.getString(_prefsAlarmsKey));
    var changed = false;
    final updated = alarms.map((alarm) {
      if (alarm.id != alarmId) return alarm;
      if (alarm.repeat != AlarmRepeat.once) return alarm;
      changed = true;
      return alarm.copyWith(enabled: false);
    }).toList();
    if (changed) await prefs.setString(_prefsAlarmsKey, AlarmItem.encodeList(updated));
  }

  static Future<void> _snoozeAlarm(String alarmId, FlutterLocalNotificationsPlugin plugin) async {
    final prefs = await SharedPreferences.getInstance();
    final alarms = AlarmItem.decodeList(prefs.getString(_prefsAlarmsKey));
    final alarm = alarms.where((a) => a.id == alarmId).cast<AlarmItem?>().firstWhere((a) => true, orElse: () => null);
    final label = alarm?.label ?? 'Alarm';
    final when = tz.TZDateTime.now(tz.local).add(const Duration(minutes: 5));
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        _alarmChannelId,
        'Alarms',
        channelDescription: 'Scheduled alarms',
        importance: Importance.max,
        priority: Priority.max,
        category: AndroidNotificationCategory.alarm,
        fullScreenIntent: true,
        audioAttributesUsage: AudioAttributesUsage.alarm,
        actions: [
          AndroidNotificationAction(_alarmActionDismiss, 'Dismiss', showsUserInterface: false, cancelNotification: true),
          AndroidNotificationAction(_alarmActionSnooze, 'Snooze 5 min', showsUserInterface: false),
        ],
      ),
    );
    await plugin.zonedSchedule(
      id: 900000000 + alarmId.hashCode.abs().remainder(1000000),
      title: label,
      body: 'Snoozed alarm',
      scheduledDate: when,
      notificationDetails: details,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      payload: 'alarm:$alarmId',
    );
  }
}
