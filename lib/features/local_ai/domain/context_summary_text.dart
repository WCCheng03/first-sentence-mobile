String? normalizeContextSummaryText(String raw, {required int maxCodePoints}) {
  if (maxCodePoints <= 0) {
    throw ArgumentError.value(
      maxCodePoints,
      'maxCodePoints',
      'must be positive',
    );
  }
  final normalized = raw.trim();
  if (normalized.isEmpty ||
      normalized.contains('```') ||
      normalized.contains('[表演:') ||
      normalized.contains('<') ||
      normalized.contains('>') ||
      normalized.contains('&')) {
    return null;
  }
  final runes = normalized.runes;
  if (runes.length <= maxCodePoints) {
    return normalized;
  }
  return String.fromCharCodes(runes.take(maxCodePoints));
}
