class WakeWordProfileOption {
  const WakeWordProfileOption({required this.id, required this.label});

  final String id;
  final String label;
}

/// Wake-word profiles that can be provisioned in Phase 3.
///
/// A display name is only a label. The actual spoken keyword must have a
/// matching detection model; this list is the source of truth for both the
/// backend and the app until custom keyword training is available.
const List<WakeWordProfileOption> wakeWordProfiles = [
  WakeWordProfileOption(id: 'magnus', label: 'Magnus'),
  WakeWordProfileOption(id: 'jarvis', label: 'Jarvis'),
  WakeWordProfileOption(id: 'nova', label: 'Nova'),
  WakeWordProfileOption(id: 'friday', label: 'Friday'),
  WakeWordProfileOption(id: 'athena', label: 'Athena'),
];

const String defaultWakeWordProfile = 'magnus';

const List<String> suggestedAssistantNames = [
  'Magnus',
  'Jarvis',
  'Nova',
  'Friday',
  'Athena',
];

String wakeWordLabel(String id) {
  for (final profile in wakeWordProfiles) {
    if (profile.id == id) return profile.label;
  }
  return id.isEmpty ? 'Magnus' : id;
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

/// Whether the profile can use a Porcupine keyword that ships with the SDK.
///
/// `jarvis` needs no training. The other profiles need a custom `.ppn` model,
/// provisioned once and then detected fully offline.
bool hasBuiltInWakeWordModel(String id) => id == 'jarvis';
