class WakeWordProfileOption {
  const WakeWordProfileOption({required this.id, required this.label});

  final String id;
  final String label;
}

/// Wake-word profiles supported by the app.
///
/// openWakeWord ships a pre-trained "Hey Jarvis" model, so Jarvis is the only
/// wake word available for now. The model is bundled with the app and runs
/// entirely on-device without an access key or download.
const List<WakeWordProfileOption> wakeWordProfiles = [
  WakeWordProfileOption(id: 'jarvis', label: 'Hey Jarvis'),
];

const String defaultWakeWordProfile = 'jarvis';

const List<String> suggestedAssistantNames = [
  'Magnus',
  'Jarvis',
  'Nova',
  'Friday',
  'Athena',
];

String normalizeWakeWordProfile(String? id) {
  final normalized = (id ?? '').trim().toLowerCase();
  return isSupportedWakeWord(normalized) ? normalized : defaultWakeWordProfile;
}

String wakeWordLabel(String id) {
  final normalized = normalizeWakeWordProfile(id);
  for (final profile in wakeWordProfiles) {
    if (profile.id == normalized) return profile.label;
  }
  return 'Hey Jarvis';
}

bool isSuggestedAssistantName(String name) {
  final normalized = name.trim().toLowerCase();
  return suggestedAssistantNames.any(
    (suggestion) => suggestion.toLowerCase() == normalized,
  );
}

bool isSupportedWakeWord(String id) {
  return wakeWordProfiles.any((profile) => profile.id == id);
}

/// Whether the profile has a wake-word model bundled with the app.
bool hasBuiltInWakeWordModel(String id) => isSupportedWakeWord(id);
