import 'local_llm.dart';

/// Handles unambiguous device commands without invoking the local LLM.
///
/// The LLM remains the fallback for everything else. These fast paths only
/// match narrow command shapes whose result is deterministic and already
/// validated later by the native device-action layer.
LocalLlmResponse? fastLocalIntent(String transcript) {
  var text = transcript.trim();
  if (text.isEmpty) return null;

  // Drop a leading wake phrase if the recognizer captured it.
  text = text.replaceFirst(
    RegExp(
      r'^(?:(?:hey|hi|ok|okay)\s+)?(?:jarvis|taskflow)[,!\s]+',
      caseSensitive: false,
    ),
    '',
  );
  text = text.trim();
  if (text.isEmpty) return null;

  // Call intent. This is the same intent correction the controller already
  // applies after the LLM, moved ahead of generation for latency.
  final callMatch = RegExp(
    r'^(?:(?:please|can you|could you|would you)\s+)*'
    r'(?:call|dial|ring|phone)\s+(?:up\s+)?(.+)$',
    caseSensitive: false,
  ).firstMatch(text);
  if (callMatch != null) {
    var name = callMatch
        .group(1)!
        .trim()
        .replaceFirst(RegExp(r'\s+(?:please|now)$', caseSensitive: false), '')
        .trim();
    name = name.replaceAll(RegExp(r'''^[\s"'.,!?]+|[\s"'.,!?]+$'''), '');
    if (name.isNotEmpty) {
      return LocalLlmResponse(
        reply: 'Calling $name.',
        action: 'initiate_call',
        arguments: {'contact_name': name},
      );
    }
  }

  // Contact lookup.
  final findMatch = RegExp(
    r'^(?:(?:please|can you|could you)\s+)*'
    r'(?:find|look\s+up|search\s+for)\s+'
    r'(?:(?:the\s+)?contact(?:\s+(?:named|called))?\s+)(.+)$',
    caseSensitive: false,
  ).firstMatch(text);
  if (findMatch != null) {
    final name = findMatch
        .group(1)!
        .trim()
        .replaceFirst(
          RegExp(r'\s+(?:please|now)$', caseSensitive: false),
          '',
        )
        .trim();
    if (name.isNotEmpty) {
      return LocalLlmResponse(
        reply: 'Looking up $name.',
        action: 'find_contact',
        arguments: {'contact_name': name},
      );
    }
  }

  // Open/launch a single app. Settings, possessive phrases, and long commands
  // stay on the LLM path so their phrasing is handled normally.
  final openMatch = RegExp(
    r'^(?:(?:please|can you|could you)\s+)*'
    r'(?:open|launch|start)\s+(?:the\s+)?(.+)$',
    caseSensitive: false,
  ).firstMatch(text);
  if (openMatch != null) {
    var appName = openMatch
        .group(1)!
        .trim()
        .replaceFirst(
          RegExp(r'\s+(?:app|application|for me)$', caseSensitive: false),
          '',
        )
        .trim();
    appName = appName.replaceAll(RegExp(r'''^[\s"'.,!?]+|[\s"'.,!?]+$'''), '');
    final lowered = appName.toLowerCase();
    final wordCount = appName.split(RegExp(r'\s+')).length;
    final looksLikeSettings = RegExp(
      r'\b(?:settings?|wi-?fi|bluetooth|location|battery|display|sound|'
      r'storage|notification|airplane|nfc|security|accessibility)\b',
    ).hasMatch(lowered);
    final looksLikeOtherIntent = RegExp(
      r'\b(?:my|our|your|task|tasks|reminder|reminders|alarm|alarms|'
      r'note|notes|contact|contacts)\b',
    ).hasMatch(lowered);
    if (appName.isNotEmpty &&
        wordCount <= 3 &&
        !looksLikeSettings &&
        !looksLikeOtherIntent) {
      return LocalLlmResponse(
        reply: 'Opening $appName.',
        action: 'open_application',
        arguments: {'app_name': appName},
      );
    }
  }

  return null;
}
