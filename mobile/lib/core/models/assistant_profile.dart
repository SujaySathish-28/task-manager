import '../utils/wake_word_profiles.dart';

class NotificationPreferences {
  const NotificationPreferences({
    this.taskReminders = true,
    this.alarms = true,
    this.todoNudges = false,
    this.dailySummary = false,
  });

  final bool taskReminders;
  final bool alarms;
  final bool todoNudges;
  final bool dailySummary;

  factory NotificationPreferences.fromJson(Map<String, dynamic>? json) {
    final source = json ?? const <String, dynamic>{};
    return NotificationPreferences(
      taskReminders: source['taskReminders'] as bool? ?? true,
      alarms: source['alarms'] as bool? ?? true,
      todoNudges: source['todoNudges'] as bool? ?? false,
      dailySummary: source['dailySummary'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'taskReminders': taskReminders,
      'alarms': alarms,
      'todoNudges': todoNudges,
      'dailySummary': dailySummary,
    };
  }

  NotificationPreferences copyWith({
    bool? taskReminders,
    bool? alarms,
    bool? todoNudges,
    bool? dailySummary,
  }) {
    return NotificationPreferences(
      taskReminders: taskReminders ?? this.taskReminders,
      alarms: alarms ?? this.alarms,
      todoNudges: todoNudges ?? this.todoNudges,
      dailySummary: dailySummary ?? this.dailySummary,
    );
  }
}

class AssistantProfile {
  const AssistantProfile({
    required this.displayName,
    required this.wakeWordProfile,
    required this.supportedWakeWords,
    required this.voiceEnabled,
    required this.voiceRepliesEnabled,
    required this.voiceLanguage,
    required this.notificationPreferences,
    required this.onboardingCompleted,
  });

  final String displayName;
  final String wakeWordProfile;
  final List<String> supportedWakeWords;
  final bool voiceEnabled;
  final bool voiceRepliesEnabled;
  final String voiceLanguage;
  final NotificationPreferences notificationPreferences;
  final bool onboardingCompleted;

  factory AssistantProfile.fromJson(Map<String, dynamic> json) {
    final wakeWords =
        (json['supportedWakeWords'] as List<dynamic>?)
            ?.map((value) => value.toString())
            .toList(growable: false) ??
        const ['jarvis'];
    return AssistantProfile(
      displayName: json['displayName']?.toString() ?? 'Magnus',
      wakeWordProfile: normalizeWakeWordProfile(
        json['wakeWordProfile']?.toString(),
      ),
      supportedWakeWords: wakeWords,
      voiceEnabled: json['voiceEnabled'] as bool? ?? true,
      voiceRepliesEnabled: json['voiceRepliesEnabled'] as bool? ?? true,
      voiceLanguage: json['voiceLanguage']?.toString() ?? 'en',
      notificationPreferences: NotificationPreferences.fromJson(
        json['notificationPreferences'] as Map<String, dynamic>?,
      ),
      onboardingCompleted: json['onboardingCompleted'] as bool? ?? false,
    );
  }

  AssistantProfile copyWith({
    String? displayName,
    String? wakeWordProfile,
    List<String>? supportedWakeWords,
    bool? voiceEnabled,
    bool? voiceRepliesEnabled,
    String? voiceLanguage,
    NotificationPreferences? notificationPreferences,
    bool? onboardingCompleted,
  }) {
    return AssistantProfile(
      displayName: displayName ?? this.displayName,
      wakeWordProfile: wakeWordProfile ?? this.wakeWordProfile,
      supportedWakeWords: supportedWakeWords ?? this.supportedWakeWords,
      voiceEnabled: voiceEnabled ?? this.voiceEnabled,
      voiceRepliesEnabled: voiceRepliesEnabled ?? this.voiceRepliesEnabled,
      voiceLanguage: voiceLanguage ?? this.voiceLanguage,
      notificationPreferences:
          notificationPreferences ?? this.notificationPreferences,
      onboardingCompleted: onboardingCompleted ?? this.onboardingCompleted,
    );
  }
}
