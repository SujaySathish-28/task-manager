import 'dart:convert';

enum AlarmRepeat { once, daily, weekdays, weekly }

class AlarmItem {
  const AlarmItem({
    required this.id,
    required this.label,
    required this.hour,
    required this.minute,
    required this.enabled,
    required this.repeat,
    required this.notificationId,
    this.weekday,
  });

  final String id;
  final String label;
  final int hour;
  final int minute;
  final bool enabled;
  final AlarmRepeat repeat;
  final int notificationId;
  final int? weekday; // 1=Mon ... 7=Sun for weekly

  AlarmItem copyWith({String? label, int? hour, int? minute, bool? enabled, AlarmRepeat? repeat, int? weekday}) => AlarmItem(
        id: id,
        label: label ?? this.label,
        hour: hour ?? this.hour,
        minute: minute ?? this.minute,
        enabled: enabled ?? this.enabled,
        repeat: repeat ?? this.repeat,
        notificationId: notificationId,
        weekday: weekday ?? this.weekday,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'hour': hour,
        'minute': minute,
        'enabled': enabled,
        'repeat': repeat.name,
        'notificationId': notificationId,
        'weekday': weekday,
      };

  factory AlarmItem.fromJson(Map<String, dynamic> json) => AlarmItem(
        id: json['id']?.toString() ?? '',
        label: json['label']?.toString() ?? 'Alarm',
        hour: (json['hour'] as num?)?.toInt() ?? 7,
        minute: (json['minute'] as num?)?.toInt() ?? 0,
        enabled: json['enabled'] as bool? ?? true,
        repeat: AlarmRepeat.values.firstWhere((r) => r.name == json['repeat'], orElse: () => AlarmRepeat.once),
        notificationId: (json['notificationId'] as num?)?.toInt() ?? 0,
        weekday: (json['weekday'] as num?)?.toInt(),
      );

  static String encodeList(List<AlarmItem> items) => jsonEncode(items.map((e) => e.toJson()).toList());
  static List<AlarmItem> decodeList(String? raw) {
    if (raw == null || raw.isEmpty) return [];
    final decoded = jsonDecode(raw);
    if (decoded is! List) return [];
    return decoded.whereType<Map>().map((e) => AlarmItem.fromJson(Map<String, dynamic>.from(e))).toList();
  }
}
