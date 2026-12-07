int estimateContextTokens(String text, {String? languageCode}) {
  if (text.isEmpty) {
    return 0;
  }
  final characters = text.runes.length;
  final charactersPerToken = switch (languageCode) {
    'zh' => 1,
    'en' => 4,
    _ => 3,
  };
  return (characters + charactersPerToken - 1) ~/ charactersPerToken;
}
