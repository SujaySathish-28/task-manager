import 'dart:math' as math;

import 'voice_platform.dart';

/// A contact ranked against the spoken query. Higher scores are better.
class ContactMatch {
  const ContactMatch({required this.contact, required this.score});

  final ContactCandidate contact;
  final double score;
}

/// Normalizes a name for comparison (case, accents, punctuation, spacing).
String normalizeContactName(String value) {
  final buffer = StringBuffer();
  for (final rune in value.toLowerCase().runes) {
    final char = String.fromCharCode(rune);
    final replacement = switch (char) {
      'à' || 'á' || 'â' || 'ã' || 'ä' || 'å' => 'a',
      'ç' => 'c',
      'è' || 'é' || 'ê' || 'ë' => 'e',
      'ì' || 'í' || 'î' || 'ï' => 'i',
      'ñ' => 'n',
      'ò' || 'ó' || 'ô' || 'õ' || 'ö' => 'o',
      'ù' || 'ú' || 'û' || 'ü' => 'u',
      'ý' || 'ÿ' => 'y',
      'ß' => 'ss',
      'æ' => 'ae',
      'ø' => 'o',
      'œ' => 'oe',
      _ => char,
    };
    buffer.write(replacement);
  }
  return buffer
      .toString()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');
}

/// Ranks on-device contacts for a spoken/transcribed name.
///
/// Exact text matches win, followed by token/prefix matches, phonetic
/// equivalents (for example Steven/Stephen), and close spelling variants.
/// Contacts below [minScore] are excluded so unrelated names are not offered.
List<ContactCandidate> rankContacts(
  String query,
  Iterable<ContactCandidate> contacts, {
  int limit = 12,
  double minScore = 0.78,
}) {
  final matches = rankContactMatches(
    query,
    contacts,
    limit: limit,
    minScore: minScore,
  );
  return matches.map((match) => match.contact).toList(growable: false);
}

/// Same as [rankContacts] but keeps the computed score for tests/ranking.
List<ContactMatch> rankContactMatches(
  String query,
  Iterable<ContactCandidate> contacts, {
  int limit = 12,
  double minScore = 0.78,
}) {
  final queryTokens = normalizeContactName(query).split(' ').where((t) {
    return t.isNotEmpty;
  }).toList(growable: false);
  final queryNormalized = normalizeContactName(query);
  if (queryTokens.isEmpty) return const [];

  final bestByKey = <String, ContactMatch>{};
  for (final contact in contacts) {
    if (contact.name.trim().isEmpty || contact.number.trim().isEmpty) {
      continue;
    }
    final score = _scoreContact(queryNormalized, queryTokens, contact.name);
    if (score < minScore) continue;
    final key =
        '${contact.contactId}|${contact.number.replaceAll(RegExp(r'\s+'), '')}';
    final previous = bestByKey[key];
    if (previous == null || score > previous.score) {
      bestByKey[key] = ContactMatch(contact: contact, score: score);
    }
  }

  final ranked = bestByKey.values.toList(growable: false)
    ..sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final byName = normalizeContactName(
        a.contact.name,
      ).compareTo(normalizeContactName(b.contact.name));
      if (byName != 0) return byName;
      return a.contact.number.compareTo(b.contact.number);
    });
  if (ranked.isEmpty) return ranked;
  // Prefer a clearly stronger match (for example an exact contact over a
  // weaker phonetic neighbor), while keeping ties and near-ties ambiguous.
  // The 0.05 margin keeps a full-name exact match (1.0) ahead of a phonetic
  // full-name variant (0.94), while still keeping exact/partial ties together.
  final topScore = ranked.first.score;
  final strong = ranked
      .where((match) => topScore - match.score <= 0.05)
      .toList(growable: false);
  return strong.length <= limit ? strong : strong.sublist(0, limit);
}

double _scoreContact(
  String queryNormalized,
  List<String> queryTokens,
  String contactName,
) {
  final nameNormalized = normalizeContactName(contactName);
  if (nameNormalized.isEmpty) return 0;
  if (nameNormalized == queryNormalized) return 1.0;

  final nameTokens = nameNormalized
      .split(' ')
      .where((token) => token.isNotEmpty)
      .toList(growable: false);
  if (nameTokens.isEmpty) return 0;
  // Apostrophes become spaces above, so also compare the compact spelling
  // ("O'Connor" / "oconnor").
  if (nameTokens.join() == queryTokens.join()) return 1.0;

  // Full-name phrase match (for example "steven jones" inside a longer name).
  if (nameNormalized.contains(queryNormalized) &&
      queryNormalized.length >= 3) {
    return 0.96;
  }
  if (queryNormalized.contains(nameNormalized) && nameNormalized.length >= 3) {
    return 0.94;
  }

  var total = 0.0;
  for (final queryToken in queryTokens) {
    var tokenBest = 0.0;
    for (final nameToken in nameTokens) {
      final score = _scoreToken(queryToken, nameToken);
      if (score > tokenBest) tokenBest = score;
    }
    if (tokenBest <= 0) {
      // Every spoken token must correspond to part of the contact name.
      return 0;
    }
    total += tokenBest;
  }
  return total / queryTokens.length;
}

double _scoreToken(String query, String candidate) {
  if (query == candidate) return 1.0;
  if (query.length >= 3 &&
      candidate.length >= 3 &&
      (candidate.startsWith(query) || query.startsWith(candidate))) {
    return 0.9;
  }
  if (query.length >= 3 &&
      candidate.length >= 3 &&
      _soundex(query) == _soundex(candidate)) {
    return 0.88;
  }
  final distance = _levenshtein(query, candidate);
  final longest = math.max(query.length, candidate.length);
  if (longest == 0) return 0;
  final similarity = 1.0 - distance / longest;
  // Close spelling variants rank below exact/prefix/phonetic matches but stay
  // above the default acceptance threshold (for example Catherine/Katherine).
  if (longest >= 3 && similarity >= 0.75) {
    return 0.80 + (similarity - 0.75) * 0.25;
  }
  return 0;
}

/// Classic American Soundex, which treats Steven and Stephen as equivalent.
String _soundex(String input) {
  final letters = input
      .toUpperCase()
      .replaceAll(RegExp(r'[^A-Z]'), '')
      .split('');
  if (letters.isEmpty) return '0000';

  String code(String letter) {
    return switch (letter) {
      'B' || 'F' || 'P' || 'V' => '1',
      'C' || 'G' || 'J' || 'K' || 'Q' || 'S' || 'X' || 'Z' => '2',
      'D' || 'T' => '3',
      'L' => '4',
      'M' || 'N' => '5',
      'R' => '6',
      _ => '',
    };
  }

  final result = StringBuffer(letters.first);
  var previousCode = code(letters.first);
  for (var i = 1; i < letters.length && result.length < 4; i++) {
    final letter = letters[i];
    final currentCode = code(letter);
    final isHOrW = letter == 'H' || letter == 'W';
    if (currentCode.isEmpty) {
      if (!isHOrW) previousCode = '';
      continue;
    }
    if (currentCode != previousCode) {
      result.write(currentCode);
    }
    previousCode = currentCode;
  }
  while (result.length < 4) {
    result.write('0');
  }
  return result.toString().substring(0, 4);
}

int _levenshtein(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;

  var previous = List<int>.generate(b.length + 1, (i) => i);
  var current = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    current[0] = i;
    final aChar = a.codeUnitAt(i - 1);
    for (var j = 1; j <= b.length; j++) {
      final cost = aChar == b.codeUnitAt(j - 1) ? 0 : 1;
      current[j] = math.min(
        math.min(current[j - 1] + 1, previous[j] + 1),
        previous[j - 1] + cost,
      );
    }
    final swap = previous;
    previous = current;
    current = swap;
  }
  return previous[b.length];
}
