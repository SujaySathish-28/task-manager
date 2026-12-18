import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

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
import '../models/task_item.dart';
import '../offline/offline_store.dart';

const _reminderChannelId = 'taskflow_reminders';
const _taskChannelId = 'taskflow_tasks';
// Bumped so Android creates a channel with alarm audio attributes; channel
// settings are immutable once created on Android.
const _alarmChannelId = 'taskflow_alarms_v2';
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
const AndroidNotificationChannel _taskChannel = AndroidNotificationChannel(
  _taskChannelId,
  'Tasks',
  description: 'Task due-date reminders',
  importance: Importance.high,
);
const AndroidNotificationChannel _alarmChannel = AndroidNotificationChannel(
  _alarmChannelId,
  'Alarms',
  description: 'Scheduled alarms',
  importance: Importance.max,
  playSound: true,
  enableVibration: true,
  audioAttributesUsage: AudioAttributesUsage.alarm,
);

@pragma('vm:entry-point')
void notificationTapBackground(NotificationResponse response) {
  DartPluginRegistrant.ensureInitialized();
  unawaited(NotificationService.handleBackgroundAction(response));
}

class _NotificationPayload {
  const _NotificationPayload(this.entity, this.id);

  final String entity;
  final String id;

  static _NotificationPayload? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final parts = raw.split(':');
    if (parts.length < 2) return null;
    final entity = parts[0];
    if (entity != 'reminder' && entity != 'task' && entity != 'alarm') {
      return null;
    }
    if (parts[1].isEmpty) return null;
    return _NotificationPayload(entity, parts[1]);
  }
}

class NotificationService {
  NotificationService({FlutterLocalNotificationsPlugin? plugin})
      : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  bool _initialized = false;
  Future<void>? _initializeFuture;
  bool _notificationPermissionRequested = false;
  bool _exactAlarmPermissionRequested = false;
  bool _fullScreenPermissionRequested = false;
  bool _timezoneInitialized = false;
  Future<void> _permissionTail = Future<void>.value();

  static final FlutterLocalNotificationsPlugin backgroundPlugin =
      FlutterLocalNotificationsPlugin();

  Future<void> initialize({String? apiBaseUrl}) async {
    final existing = _initializeFuture;
    if (existing != null) return existing;
    final future = _initialize(apiBaseUrl: apiBaseUrl);
    _initializeFuture = future;
    try {
      await future;
    } catch (_) {
      if (identical(_initializeFuture, future)) {
        _initializeFuture = null;
      }
      rethrow;
    }
  }

  Future<void> _initialize({String? apiBaseUrl}) async {
    if (_initialized) return;
    await _initializeTimezones();
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const settings = InitializationSettings(android: android);
    await _plugin.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: (response) =>
          unawaited(handleBackgroundAction(response, plugin: _plugin)),
      onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
    );
    final androidImpl = _android;
    await androidImpl?.createNotificationChannel(_reminderChannel);
    await androidImpl?.createNotificationChannel(_taskChannel);
    await androidImpl?.createNotificationChannel(_alarmChannel);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefsBaseUrlKey,
      apiBaseUrl ?? AppConfig.apiBaseUrl,
    );
    _initialized = true;
  }

  Future<void> _ensureReady() async {
    if (!_initialized) {
      final pending = _initializeFuture;
      if (pending != null) {
        await pending;
      } else {
        await initialize();
      }
    }
    await _initializeTimezones();
  }

  Future<void> _initializeTimezones() async {
    if (_timezoneInitialized) return;
    tz.initializeTimeZones();
    try {
      final tzInfo = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(tzInfo.identifier));
    } catch (_) {
      tz.setLocalLocation(tz.UTC);
    }
    _timezoneInitialized = true;
  }

  Future<void> updateApiBaseUrl(String apiBaseUrl) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsBaseUrlKey, apiBaseUrl);
  }

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  Future<T> _serializePermission<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _permissionTail = _permissionTail.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<bool> requestPermission() {
    if (!Platform.isAndroid) return Future.value(true);
    return _serializePermission(() async {
      try {
        final enabled = await _android?.requestNotificationsPermission();
        return enabled ?? true;
      } catch (_) {
        return false;
      }
    });
  }

  Future<bool> areNotificationsEnabled() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _android?.areNotificationsEnabled() ?? true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> canScheduleExactAlarms() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _android?.canScheduleExactNotifications() ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestExactAlarmPermission() {
    if (!Platform.isAndroid) return Future.value(true);
    return _serializePermission(() async {
      try {
        return await _android?.requestExactAlarmsPermission() ?? false;
      } catch (_) {
        return false;
      }
    });
  }

  Future<bool> requestFullScreenIntentPermission() {
    if (!Platform.isAndroid) return Future.value(true);
    return _serializePermission(() async {
      try {
        return await _android?.requestFullScreenIntentPermission() ?? false;
      } catch (_) {
        return false;
      }
    });
  }

  Future<void> _ensureNotificationPermission() async {
    if (!Platform.isAndroid || _notificationPermissionRequested) return;
    _notificationPermissionRequested = true;
    try {
      if (await areNotificationsEnabled()) return;
      await requestPermission();
    } catch (_) {
      // Scheduling still falls back to best-effort if permission fails.
    }
  }

  Future<void> _ensureExactAlarmPermission() async {
    if (!Platform.isAndroid || _exactAlarmPermissionRequested) return;
    _exactAlarmPermissionRequested = true;
    try {
      if (await canScheduleExactAlarms()) return;
      await requestExactAlarmPermission();
    } catch (_) {
      // Scheduling falls back to inexact alarms when exact is unavailable.
    }
  }

  Future<void> _ensureFullScreenPermission() async {
    if (!Platform.isAndroid || _fullScreenPermissionRequested) return;
    _fullScreenPermissionRequested = true;
    try {
      await requestFullScreenIntentPermission();
    } catch (_) {
      // Full-screen alerts are optional and degrade to heads-up alerts.
    }
  }

  Future<void> showNow({
    required String title,
    required String body,
    String? payload,
  }) async {
    await _ensureReady();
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

  // ---------------------------------------------------------------------
  // Notification ids
  //
  // Stable FNV-1a hashes are used so a notification can be cancelled after an
  // app restart. Ranges are reserved per entity so tasks, reminders, alarms
  // and alarm snoozes can never overwrite each other.
  // ---------------------------------------------------------------------

  static int _stableHash(String value) {
    var hash = 0x811c9dc5;
    for (final code in value.codeUnits) {
      hash ^= code;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash & 0x7fffffff;
  }

  static int _scopedId(int start, int span, String key) =>
      start + (_stableHash(key) % span);

  static int _reminderSlotId(String reminderId, String slot) =>
      _scopedId(100000000, 250000000, 'reminder:$reminderId:$slot');

  static int reminderNotificationId(String reminderId) =>
      _reminderSlotId(reminderId, '0');

  static int _taskSlotId(String taskId, String slot) =>
      _scopedId(400000000, 250000000, 'task:$taskId:$slot');

  static int taskNotificationId(String taskId) => _taskSlotId(taskId, '15');

  static int _alarmSnoozeId(String alarmId) =>
      _scopedId(900000000, 90000000, 'alarm-snooze:$alarmId');

  Future<AndroidScheduleMode> _scheduleMode({bool alarm = false}) async {
    final exact = await canScheduleExactAlarms();
    if (exact) {
      return alarm
          ? AndroidScheduleMode.alarmClock
          : AndroidScheduleMode.exactAllowWhileIdle;
    }
    return AndroidScheduleMode.inexactAllowWhileIdle;
  }

  NotificationDetails _reminderDetails() {
    return NotificationDetails(
      android: AndroidNotificationDetails(
        _reminderChannelId,
        _reminderChannel.name,
        channelDescription: _reminderChannel.description,
        importance: Importance.high,
        priority: Priority.high,
        category: AndroidNotificationCategory.reminder,
        visibility: NotificationVisibility.private,
        actions: const [
          AndroidNotificationAction(
            _reminderActionDone,
            'Mark done',
            showsUserInterface: false,
          ),
        ],
      ),
    );
  }

  NotificationDetails _taskDetails() {
    const reminderAction = [
      AndroidNotificationAction(
        _reminderActionDone,
        'Mark done',
        showsUserInterface: false,
      ),
    ];
    return NotificationDetails(
      android: AndroidNotificationDetails(
        _taskChannelId,
        _taskChannel.name,
        channelDescription: _taskChannel.description,
        importance: Importance.high,
        priority: Priority.high,
        category: AndroidNotificationCategory.reminder,
        visibility: NotificationVisibility.private,
        // Task notifications share the reminder done handler which also
        // updates the local task cache when the task id is passed directly.
        actions: reminderAction,
      ),
    );
  }

  static NotificationDetails _alarmDetails() {
    return NotificationDetails(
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
          AndroidNotificationAction(
            _alarmActionDismiss,
            'Dismiss',
            showsUserInterface: false,
            cancelNotification: true,
          ),
          AndroidNotificationAction(
            _alarmActionSnooze,
            'Snooze 5 min',
            showsUserInterface: false,
            cancelNotification: true,
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Reminders: notify at reminder time, and 15 and 5 minutes before it.
  // ---------------------------------------------------------------------

  Future<void> scheduleReminder(
    ReminderItem reminder, {
    bool requestPermissions = false,
  }) async {
    await _ensureReady();
    if (requestPermissions) {
      await _ensureNotificationPermission();
      await _ensureExactAlarmPermission();
    }
    await cancelReminder(reminder.id);
    if (reminder.completed) return;
    final when = reminder.remindAt.toLocal();
    final now = DateTime.now();
    final type = reminder.recurrenceType;
    final interval = reminder.recurrenceInterval < 1
        ? 1
        : reminder.recurrenceInterval;

    final DateTime? next;
    if (type == 'none') {
      next = when.isAfter(now) ? when : null;
    } else {
      next = when.isAfter(now)
          ? when
          : _nextRecurrence(when, type, interval);
    }
    if (next == null) return;

    final mode = await _scheduleMode();
    if (type == 'none') {
      await _scheduleReminderOccurrence(
        reminder,
        next,
        mode: mode,
      );
      return;
    }

    if (_supportsMatchComponents(type, interval)) {
      final components = type == 'daily'
          ? DateTimeComponents.time
          : DateTimeComponents.dayOfWeekAndTime;
      await _scheduleReminderOffset(
        reminder,
        id: reminderNotificationId(reminder.id),
        payload: 'reminder:${reminder.id}',
        fireAt: next,
        offsetMinutes: 0,
        mode: mode,
        match: components,
      );
      for (final offset in const [15, 5]) {
        final fire = _firstFutureShiftedOccurrence(
          next,
          offset,
          type,
          interval,
          now,
        );
        if (fire == null) continue;
        await _scheduleReminderOffset(
          reminder,
          id: _reminderSlotId(reminder.id, '$offset'),
          payload: 'reminder:${reminder.id}:$offset',
          fireAt: fire,
          offsetMinutes: offset,
          mode: mode,
          match: components,
        );
      }
      return;
    }

    // Monthly reminders and multi-step recurrences are expanded into the next
    // 12 occurrences so each one can still notify 15 and 5 minutes early.
    final occurrences = _upcomingOccurrences(next, type, interval, 12);
    for (final occurrence in occurrences) {
      await _scheduleReminderOccurrence(
        reminder,
        occurrence,
        mode: mode,
        occurrenceKey: occurrence.microsecondsSinceEpoch.toString(),
      );
    }
  }

  Future<void> _scheduleReminderOccurrence(
    ReminderItem reminder,
    DateTime occurrence, {
    required AndroidScheduleMode mode,
    String? occurrenceKey,
  }) async {
    final now = DateTime.now();
    for (final offset in const [0, 15, 5]) {
      final fireAt = occurrence.subtract(Duration(minutes: offset));
      if (!fireAt.isAfter(now)) continue;
      final id = occurrenceKey == null
          ? (offset == 0
              ? reminderNotificationId(reminder.id)
              : _reminderSlotId(reminder.id, '$offset'))
          : _reminderSlotId(reminder.id, '$occurrenceKey:$offset');
      await _scheduleReminderOffset(
        reminder,
        id: id,
        payload: offset == 0
            ? 'reminder:${reminder.id}'
            : 'reminder:${reminder.id}:$offset',
        fireAt: fireAt,
        offsetMinutes: offset,
        mode: mode,
      );
    }
  }

  Future<void> _scheduleReminderOffset(
    ReminderItem reminder, {
    required int id,
    required String payload,
    required DateTime fireAt,
    required int offsetMinutes,
    required AndroidScheduleMode mode,
    DateTimeComponents? match,
  }) async {
    final title = reminder.title;
    final body = switch (offsetMinutes) {
      0 => reminder.notes.isEmpty ? 'Taskflow reminder' : reminder.notes,
      _ => reminder.notes.isEmpty
          ? 'Reminder in $offsetMinutes minutes'
          : '${reminder.notes} · in $offsetMinutes minutes',
    };
    await _plugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      scheduledDate: tz.TZDateTime.from(fireAt, tz.local),
      notificationDetails: _reminderDetails(),
      androidScheduleMode: mode,
      matchDateTimeComponents: match,
      payload: payload,
    );
  }

  Future<void> cancelReminder(String reminderId) async {
    await _ensureReady();
    await _plugin.cancel(id: reminderNotificationId(reminderId));
    await _plugin.cancel(id: _reminderSlotId(reminderId, '15'));
    await _plugin.cancel(id: _reminderSlotId(reminderId, '5'));
    // Clean up any legacy notification id and expanded recurring occurrences.
    final pending = await _plugin.pendingNotificationRequests();
    for (final request in pending) {
      final parsed = _NotificationPayload.tryParse(request.payload);
      if (parsed != null &&
          parsed.entity == 'reminder' &&
          parsed.id == reminderId) {
        await _plugin.cancel(id: request.id);
      }
    }
  }

  Future<void> syncReminders(List<ReminderItem> reminders) async {
    await _ensureReady();
    final pending = await _plugin.pendingNotificationRequests();
    for (final request in pending) {
      final parsed = _NotificationPayload.tryParse(request.payload);
      if (parsed != null && parsed.entity == 'reminder') {
        await _plugin.cancel(id: request.id);
      }
    }
    for (final reminder in reminders) {
      if (!reminder.completed) {
        try {
          await scheduleReminder(reminder);
        } catch (_) {
          // Keep the saved reminder even if a platform schedule call fails.
        }
      }
    }
  }

  // ---------------------------------------------------------------------
  // Tasks: notify 15 and 5 minutes before their due date/time.
  // ---------------------------------------------------------------------

  Future<void> scheduleTask(
    TaskItem task, {
    bool requestPermissions = false,
  }) async {
    await _ensureReady();
    if (requestPermissions) {
      await _ensureNotificationPermission();
      await _ensureExactAlarmPermission();
    }
    await cancelTask(task.id);
    if (task.isCompleted) return;
    final due = task.dueDateTime?.toLocal();
    if (due == null) return;
    final now = DateTime.now();
    final mode = await _scheduleMode();
    final offsets = <int, DateTime>{
      15: due.subtract(const Duration(minutes: 15)),
      5: due.subtract(const Duration(minutes: 5)),
    };
    for (final entry in offsets.entries) {
      final offset = entry.key;
      final fireAt = entry.value;
      if (!fireAt.isAfter(now)) continue;
      await _plugin.zonedSchedule(
        id: _taskSlotId(task.id, '$offset'),
        title: task.title,
        body: 'Task due in $offset minutes',
        scheduledDate: tz.TZDateTime.from(fireAt, tz.local),
        notificationDetails: _taskDetails(),
        androidScheduleMode: mode,
        payload: 'task:${task.id}:$offset',
      );
    }
  }

  Future<void> cancelTask(String taskId) async {
    await _ensureReady();
    await _plugin.cancel(id: _taskSlotId(taskId, '15'));
    await _plugin.cancel(id: _taskSlotId(taskId, '5'));
  }

  Future<void> syncTasks(List<TaskItem> tasks) async {
    await _ensureReady();
    final pending = await _plugin.pendingNotificationRequests();
    for (final request in pending) {
      final parsed = _NotificationPayload.tryParse(request.payload);
      if (parsed != null && parsed.entity == 'task') {
        await _plugin.cancel(id: request.id);
      }
    }
    for (final task in tasks) {
      if (!task.isCompleted) {
        try {
          await scheduleTask(task);
        } catch (_) {
          // Keep the saved task even if a platform schedule call fails.
        }
      }
    }
  }

  // ---------------------------------------------------------------------
  // Recurrence helpers
  // ---------------------------------------------------------------------

  static bool _supportsMatchComponents(String type, int interval) {
    if (interval != 1) return false;
    return type == 'daily' || type == 'weekly';
  }

  static DateTime? _firstFutureShiftedOccurrence(
    DateTime nextOccurrence,
    int offsetMinutes,
    String type,
    int interval,
    DateTime now,
  ) {
    var fire = nextOccurrence.subtract(Duration(minutes: offsetMinutes));
    final step = type == 'weekly'
        ? Duration(days: 7 * interval)
        : Duration(days: interval);
    for (var i = 0; i < 400 && !fire.isAfter(now); i++) {
      fire = fire.add(step);
    }
    return fire.isAfter(now) ? fire : null;
  }

  static List<DateTime> _upcomingOccurrences(
    DateTime first,
    String type,
    int interval,
    int count,
  ) {
    final result = <DateTime>[];
    var current = first;
    for (var i = 0; i < count; i++) {
      if (current.isAfter(DateTime.now())) result.add(current);
      final next = _advanceOccurrence(current, type, interval);
      if (next == null) break;
      current = next;
    }
    return result;
  }

  static DateTime? _advanceOccurrence(
    DateTime value,
    String type,
    int interval,
  ) {
    final step = interval < 1 ? 1 : interval;
    switch (type) {
      case 'daily':
        return value.add(Duration(days: step));
      case 'weekly':
        return value.add(Duration(days: 7 * step));
      case 'monthly':
        return _addMonths(value, step);
      default:
        return null;
    }
  }

  static DateTime _addMonths(DateTime value, int months) {
    final totalMonths = value.year * 12 + (value.month - 1) + months;
    final year = totalMonths ~/ 12;
    final month = totalMonths % 12 + 1;
    final lastDay = DateTime(year, month + 1, 0).day;
    final day = value.day > lastDay ? lastDay : value.day;
    return DateTime(
      year,
      month,
      day,
      value.hour,
      value.minute,
      value.second,
      value.millisecond,
      value.microsecond,
    );
  }

  static DateTime? _nextRecurrence(
    DateTime from,
    String type,
    int interval,
  ) {
    if (type == 'none') return null;
    var next = from;
    final now = DateTime.now();
    for (var i = 0; i < 400 && !next.isAfter(now); i++) {
      final advanced = _advanceOccurrence(next, type, interval);
      if (advanced == null) return null;
      next = advanced;
    }
    return next.isAfter(now) ? next : null;
  }

  // ---------------------------------------------------------------------
  // Alarms
  // ---------------------------------------------------------------------

  Future<List<AlarmItem>> loadAlarms() async {
    final prefs = await SharedPreferences.getInstance();
    return AlarmItem.decodeList(prefs.getString(_prefsAlarmsKey));
  }

  Future<void> saveAlarms(List<AlarmItem> alarms) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsAlarmsKey, AlarmItem.encodeList(alarms));
  }

  Future<void> scheduleAlarm(
    AlarmItem alarm, {
    bool requestPermissions = false,
  }) async {
    await _ensureReady();
    if (!alarm.enabled) {
      await cancelAlarm(alarm);
      return;
    }
    if (requestPermissions) {
      await _ensureNotificationPermission();
      await _ensureExactAlarmPermission();
      await _ensureFullScreenPermission();
    }
    await _initializeTimezones();
    final mode = await _scheduleMode(alarm: true);
    final details = _alarmDetails();
    final payload = 'alarm:${alarm.id}';
    final now = tz.TZDateTime.now(tz.local);

    Future<void> scheduleOne(
      int id,
      tz.TZDateTime when, {
      DateTimeComponents? match,
    }) async {
      await _plugin.zonedSchedule(
        id: id,
        title: alarm.label.isEmpty ? 'Alarm' : alarm.label,
        body: 'Taskflow alarm',
        scheduledDate: when,
        notificationDetails: details,
        androidScheduleMode: mode,
        matchDateTimeComponents: match,
        payload: payload,
      );
    }

    tz.TZDateTime nextTime(int hour, int minute) {
      var scheduled = tz.TZDateTime(
        tz.local,
        now.year,
        now.month,
        now.day,
        hour,
        minute,
      );
      if (!scheduled.isAfter(now)) {
        scheduled = tz.TZDateTime(
          tz.local,
          now.year,
          now.month,
          now.day + 1,
          hour,
          minute,
        );
      }
      return scheduled;
    }

    switch (alarm.repeat) {
      case AlarmRepeat.once:
        await scheduleOne(
          alarm.notificationId,
          nextTime(alarm.hour, alarm.minute),
        );
        break;
      case AlarmRepeat.daily:
        await scheduleOne(
          alarm.notificationId,
          nextTime(alarm.hour, alarm.minute),
          match: DateTimeComponents.time,
        );
        break;
      case AlarmRepeat.weekly:
        final weekday = (alarm.weekday ?? now.weekday).clamp(1, 7);
        var scheduled = tz.TZDateTime(
          tz.local,
          now.year,
          now.month,
          now.day,
          alarm.hour,
          alarm.minute,
        );
        var guard = 0;
        while ((scheduled.weekday != weekday || !scheduled.isAfter(now)) &&
            guard < 14) {
          scheduled = tz.TZDateTime(
            tz.local,
            scheduled.year,
            scheduled.month,
            scheduled.day + 1,
            alarm.hour,
            alarm.minute,
          );
          guard++;
        }
        await scheduleOne(
          alarm.notificationId,
          scheduled,
          match: DateTimeComponents.dayOfWeekAndTime,
        );
        break;
      case AlarmRepeat.weekdays:
        for (var day = DateTime.monday; day <= DateTime.friday; day++) {
          var scheduled = tz.TZDateTime(
            tz.local,
            now.year,
            now.month,
            now.day,
            alarm.hour,
            alarm.minute,
          );
          var guard = 0;
          while ((scheduled.weekday != day || !scheduled.isAfter(now)) &&
              guard < 14) {
            scheduled = tz.TZDateTime(
              tz.local,
              scheduled.year,
              scheduled.month,
              scheduled.day + 1,
              alarm.hour,
              alarm.minute,
            );
            guard++;
          }
          await scheduleOne(
            alarm.notificationId + day,
            scheduled,
            match: DateTimeComponents.dayOfWeekAndTime,
          );
        }
        break;
    }
  }

  Future<void> cancelAlarm(AlarmItem alarm) async {
    await _ensureReady();
    await _plugin.cancel(id: alarm.notificationId);
    await _plugin.cancel(id: _alarmSnoozeId(alarm.id));
    await _plugin.cancel(
      id: 900000000 + alarm.id.hashCode.abs().remainder(1000000),
    );
    if (alarm.repeat == AlarmRepeat.weekdays) {
      for (var day = DateTime.monday; day <= DateTime.friday; day++) {
        await _plugin.cancel(id: alarm.notificationId + day);
      }
    }
  }

  Future<void> rescheduleAllAlarms() async {
    final alarms = await loadAlarms();
    for (final alarm in alarms) {
      await cancelAlarm(alarm);
      if (alarm.enabled) {
        try {
          await scheduleAlarm(alarm);
        } catch (_) {
          // Keep the stored alarm even if rescheduling fails temporarily.
        }
      }
    }
  }

  // ---------------------------------------------------------------------
  // Notification actions / background handling
  // ---------------------------------------------------------------------

  static Future<void> handleBackgroundAction(
    NotificationResponse response, {
    FlutterLocalNotificationsPlugin? plugin,
  }) async {
    final action = response.actionId;
    final payload = _NotificationPayload.tryParse(response.payload);
    if (payload == null) return;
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
      await localPlugin.initialize(
        settings: const InitializationSettings(android: android),
      );
    }

    if (payload.entity == 'reminder') {
      if (action == _reminderActionDone) {
        final remoteDone = await _markReminderDone(payload.id);
        await _cancelReminderNotifications(localPlugin, payload.id);
        await _markReminderDoneLocally(payload.id, remoteDone: remoteDone);
      }
      return;
    }

    if (payload.entity == 'task') {
      if (action == _reminderActionDone) {
        await _markTaskDoneLocally(payload.id);
        await localPlugin.cancel(id: _taskSlotId(payload.id, '15'));
        await localPlugin.cancel(id: _taskSlotId(payload.id, '5'));
      }
      return;
    }

    if (payload.entity == 'alarm') {
      if (action == _alarmActionDismiss) {
        await _disableOneShotAlarm(payload.id);
      } else if (action == _alarmActionSnooze) {
        await _snoozeAlarm(payload.id, localPlugin);
      } else if (action == null) {
        await _disableOneShotAlarm(payload.id);
      }
    }
  }

  static Future<void> _cancelReminderNotifications(
    FlutterLocalNotificationsPlugin plugin,
    String reminderId,
  ) async {
    await plugin.cancel(id: reminderNotificationId(reminderId));
    await plugin.cancel(id: _reminderSlotId(reminderId, '15'));
    await plugin.cancel(id: _reminderSlotId(reminderId, '5'));
    final pending = await plugin.pendingNotificationRequests();
    for (final request in pending) {
      final parsed = _NotificationPayload.tryParse(request.payload);
      if (parsed != null &&
          parsed.entity == 'reminder' &&
          parsed.id == reminderId) {
        await plugin.cancel(id: request.id);
      }
    }
  }

  static Future<bool> _markReminderDone(String reminderId) async {
    if (reminderId.startsWith('local-')) return false;
    try {
      const storage = FlutterSecureStorage();
      final token = await storage.read(key: 'taskflow.mobile.session_token');
      final prefs = await SharedPreferences.getInstance();
      final baseUrl = prefs.getString(_prefsBaseUrlKey) ?? AppConfig.apiBaseUrl;
      if (token == null || token.isEmpty) return false;
      final uri = Uri.parse('$baseUrl/reminders/$reminderId');
      final response = await http
          .patch(
            uri,
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({'completed': true}),
          )
          .timeout(const Duration(seconds: 10));
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (_) {
      // Offline or unavailable; the local cache is updated below.
      return false;
    }
  }

  static Future<void> _markReminderDoneLocally(
    String reminderId, {
    required bool remoteDone,
  }) async {
    try {
      final store = OfflineStore();
      await store.update((data) {
        final section = offlineSection(data, 'reminders');
        final items = offlineSectionItems(section).toList();
        final index = items.indexWhere(
          (entry) => entry['id']?.toString() == reminderId,
        );
        if (index < 0) return;
        final current = items[index];
        final completedAt = DateTime.now().toUtc().toIso8601String();
        items[index] = {
          ...current,
          'completed': true,
          'completedAt': completedAt,
        };
        var queue = offlineSectionQueue(section).toList();
        final isLocal = reminderId.startsWith('local-');
        final wasSynced =
            current['syncStatus']?.toString() != 'pending' &&
            current['syncStatus']?.toString() != 'failed';
        final createIndex = queue.indexWhere(
          (entry) =>
              entry.entity == 'reminder' &&
              entry.operation == 'create' &&
              entry.localId == reminderId,
        );
        final updateIndex = queue.indexWhere(
          (entry) =>
              entry.entity == 'reminder' &&
              entry.operation == 'update' &&
              entry.localId == reminderId,
        );
        if (createIndex >= 0) {
          final merged =
              Map<String, dynamic>.from(queue[createIndex].payload)
                ..['completed'] = true;
          queue[createIndex] = queue[createIndex].copyWith(payload: merged);
        } else if (updateIndex >= 0) {
          final merged =
              Map<String, dynamic>.from(queue[updateIndex].payload)
                ..['completed'] = true;
          queue[updateIndex] = queue[updateIndex].copyWith(payload: merged);
        } else if (!remoteDone && !isLocal && wasSynced) {
          items[index] = {
            ...items[index],
            'syncStatus': OfflineSyncStatus.pending.storageValue,
          };
          queue.add(
            OfflineQueueEntry(
              id: 'local-queue-${DateTime.now().microsecondsSinceEpoch}',
              entity: 'reminder',
              operation: 'update',
              localId: reminderId,
              payload: const {'completed': true},
              createdAt: DateTime.now(),
            ),
          );
        }
        saveOfflineSection(data, 'reminders', items, queue);
      });
    } catch (_) {
      // The remote call (when online) is still authoritative on next load.
    }
  }

  static Future<void> _markTaskDoneLocally(String taskId) async {
    try {
      final store = OfflineStore();
      await store.update((data) {
        final section = offlineSection(data, 'tasks');
        final items = offlineSectionItems(section).toList();
        final index = items.indexWhere(
          (entry) => entry['id']?.toString() == taskId,
        );
        if (index < 0) return;
        final current = items[index];
        items[index] = <String, dynamic>{
          ...current,
          'status': TaskStatus.completed.apiValue,
          'updatedAt': DateTime.now().toUtc().toIso8601String(),
        };
        var queue = offlineSectionQueue(section).toList();
        final isLocal = taskId.startsWith('local-');
        final wasSynced =
            current['syncStatus']?.toString() != 'pending' &&
            current['syncStatus']?.toString() != 'failed';
        final createIndex = queue.indexWhere(
          (entry) =>
              entry.entity == 'task' &&
              entry.operation == 'create' &&
              entry.localId == taskId,
        );
        final updateIndex = queue.indexWhere(
          (entry) =>
              entry.entity == 'task' &&
              entry.operation == 'update' &&
              entry.localId == taskId,
        );
        if (createIndex >= 0) {
          final merged =
              Map<String, dynamic>.from(queue[createIndex].payload)
                ..['status'] = TaskStatus.completed.apiValue;
          queue[createIndex] = queue[createIndex].copyWith(payload: merged);
        } else if (updateIndex >= 0) {
          final merged =
              Map<String, dynamic>.from(queue[updateIndex].payload)
                ..['status'] = TaskStatus.completed.apiValue;
          queue[updateIndex] = queue[updateIndex].copyWith(payload: merged);
        } else if (!isLocal && wasSynced) {
          items[index] = {
            ...items[index],
            'syncStatus': OfflineSyncStatus.pending.storageValue,
          };
          queue.add(
            OfflineQueueEntry(
              id: 'local-queue-${DateTime.now().microsecondsSinceEpoch}',
              entity: 'task',
              operation: 'update',
              localId: taskId,
              payload: const {'status': 'Completed'},
              createdAt: DateTime.now(),
            ),
          );
        }
        saveOfflineSection(data, 'tasks', items, queue);
      });
    } catch (_) {
      // Keep notification action best-effort when storage is unavailable.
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
    if (changed) {
      await prefs.setString(_prefsAlarmsKey, AlarmItem.encodeList(updated));
    }
  }

  static Future<void> _snoozeAlarm(
    String alarmId,
    FlutterLocalNotificationsPlugin plugin,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final alarms = AlarmItem.decodeList(prefs.getString(_prefsAlarmsKey));
    AlarmItem? alarm;
    for (final item in alarms) {
      if (item.id == alarmId) {
        alarm = item;
        break;
      }
    }
    final label = alarm?.label == null || alarm!.label.isEmpty
        ? 'Alarm'
        : alarm.label;
    final when = tz.TZDateTime.now(tz.local).add(const Duration(minutes: 5));
    final details = _alarmDetails();
    final android = plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    bool exact = false;
    try {
      exact = await android?.canScheduleExactNotifications() ?? false;
    } catch (_) {
      exact = false;
    }
    await plugin.zonedSchedule(
      id: _alarmSnoozeId(alarmId),
      title: label,
      body: 'Snoozed alarm',
      scheduledDate: when,
      notificationDetails: details,
      androidScheduleMode: exact
          ? AndroidScheduleMode.alarmClock
          : AndroidScheduleMode.inexactAllowWhileIdle,
      payload: 'alarm:$alarmId',
    );
  }
}
