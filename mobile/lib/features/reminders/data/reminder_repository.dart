import '../../../core/models/reminder_item.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/response_data.dart';

abstract interface class ReminderRepository {
  Future<List<ReminderItem>> fetchReminders({bool? completed, bool upcoming = false});
  Future<ReminderItem> createReminder(ReminderDraft draft);
  Future<ReminderItem> updateReminder(String id, Map<String, dynamic> changes);
  Future<void> deleteReminder(String id);
}

class HttpReminderRepository implements ReminderRepository {
  HttpReminderRepository(this._api);
  final ApiClient _api;

  @override
  Future<List<ReminderItem>> fetchReminders({bool? completed, bool upcoming = false}) async {
    final query = <String, String>{'limit': '100'};
    if (completed != null) query['completed'] = '$completed';
    if (upcoming) query['upcoming'] = 'true';
    final payload = await _api.get('/reminders', query: query);
    final data = responseData(payload);
    final raw = data['reminders'];
    return raw is List
        ? raw.whereType<Map>().map((e) => ReminderItem.fromJson(Map<String, dynamic>.from(e))).toList(growable: false)
        : const [];
  }

  @override
  Future<ReminderItem> createReminder(ReminderDraft draft) async {
    final payload = await _api.post('/reminders', body: draft.toJson());
    return _from(payload);
  }

  @override
  Future<ReminderItem> updateReminder(String id, Map<String, dynamic> changes) async {
    final payload = await _api.patch('/reminders/$id', body: changes);
    return _from(payload);
  }

  @override
  Future<void> deleteReminder(String id) async {
    await _api.delete('/reminders/$id');
  }

  ReminderItem _from(Map<String, dynamic> payload) {
    final raw = responseData(payload)['reminder'];
    if (raw is! Map) throw const FormatException('Reminder was missing from the response.');
    return ReminderItem.fromJson(Map<String, dynamic>.from(raw));
  }
}
