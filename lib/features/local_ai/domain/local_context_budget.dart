int estimateContextTokens(String text, {String? languageCode}) {
  if (text.isEmpty) {
    return 0;
  }
  var cjkCharacters = 0;
  var otherCharacters = 0;
  for (final rune in text.runes) {
    if (_isCjk(rune)) {
      cjkCharacters++;
    } else {
      otherCharacters++;
    }
  }
  final charactersPerToken = languageCode == 'en' ? 4 : 3;
  final otherTokens =
      (otherCharacters + charactersPerToken - 1) ~/ charactersPerToken;
  return cjkCharacters + otherTokens;
}

bool _isCjk(int rune) {
  return (rune >= 0x3400 && rune <= 0x4DBF) ||
      (rune >= 0x4E00 && rune <= 0x9FFF) ||
      (rune >= 0xF900 && rune <= 0xFAFF) ||
      (rune >= 0x3040 && rune <= 0x30FF) ||
      (rune >= 0xAC00 && rune <= 0xD7AF) ||
      (rune >= 0x20000 && rune <= 0x2FA1F);
}
