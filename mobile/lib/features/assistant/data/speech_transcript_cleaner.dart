/// Cleans obvious Whisper repetition/looping artifacts without changing the
/// meaning of normal commands.
String cleanSpeechTranscript(String raw) {
  var text = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.isEmpty) return text;

  // Collapse repeated adjacent sentences: "Open YouTube. Open YouTube."
  text = _collapseRepeatedSentences(text);

  // Collapse repeated adjacent token blocks. Only blocks of two or more words
  // are collapsed at two repetitions; a single word needs three repetitions
  // so normal phrases such as "no no" or "very very good" are preserved.
  text = _collapseRepeatedTokenBlocks(text);
  return text.trim();
}

String _collapseRepeatedSentences(String text) {
  final sentence = RegExp(r'[^.!?]+[.!?]+|[^.!?]+$');
  final parts = sentence
      .allMatches(text)
      .map((match) => match.group(0)!.trim())
      .where((part) => part.isNotEmpty)
      .toList(growable: false);
  if (parts.length < 2) return text;

  final kept = <String>[];
  String? previousKey;
  for (final part in parts) {
    final key = part.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    if (key.isNotEmpty && key == previousKey) continue;
    kept.add(part);
    previousKey = key;
  }
  if (kept.length == parts.length) return text;
  return kept.join(' ');
}

String _collapseRepeatedTokenBlocks(String text) {
  final tokens = text.split(' ').where((token) => token.isNotEmpty).toList();
  if (tokens.length < 3) return text;

  var changed = true;
  while (changed) {
    changed = false;
    final keys = tokens
        .map((token) => token.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ''))
        .toList(growable: false);
    for (var blockSize = 1; blockSize <= 8 && !changed; blockSize++) {
      if (tokens.length < blockSize * 2) break;
      var index = 0;
      while (index + blockSize * 2 <= tokens.length) {
        final first = keys.sublist(index, index + blockSize);
        if (first.any((key) => key.isEmpty)) {
          index++;
          continue;
        }
        var repetitions = 1;
        while (index + blockSize * (repetitions + 1) <= keys.length) {
          final nextStart = index + blockSize * repetitions;
          final next = keys.sublist(nextStart, nextStart + blockSize);
          if (!_sameTokens(first, next)) break;
          repetitions++;
        }
        final required = blockSize == 1 ? 3 : 2;
        if (repetitions >= required) {
          final removeCount = blockSize * (repetitions - 1);
          tokens.removeRange(index + blockSize, index + blockSize + removeCount);
          changed = true;
          break;
        }
        index++;
      }
    }
  }
  return tokens.join(' ');
}

bool _sameTokens(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
