import 'canonical_words.dart';

/// Derives a legacy plan's resource-material selection without widening scope.
///
/// [packWordDomains] maps each candidate material in [languageCode] to every
/// legacy domain represented by its source words. Only materials that contain
/// at least one matching word are considered. If any candidate also contains a
/// word outside [legacyDomain], the result is empty so the plan must be
/// reselected instead of silently narrowing or widening its scope.
List<String> deriveLegacyPlanMaterialIds({
  required String languageCode,
  required String legacyDomain,
  required Map<String, Iterable<String>> packWordDomains,
}) {
  // Callers pass domains already filtered to [languageCode]. Keeping the
  // language in this contract makes the migration call site explicit and
  // prevents future callers from forgetting the scope they must provide.
  if (normalizeLanguageCode(languageCode).isEmpty) return const <String>[];
  final domain = normalizeIdentityText(legacyDomain);
  if (domain.isEmpty) return const <String>[];

  final candidates = <String>[];
  for (final entry in packWordDomains.entries) {
    final domains = entry.value
        .map(normalizeIdentityText)
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
    if (domains.contains(domain)) {
      candidates.add(entry.key);
    }
  }
  if (candidates.isEmpty) return const <String>[];

  for (final packId in candidates) {
    final domains = packWordDomains[packId]!
        .map(normalizeIdentityText)
        .toList(growable: false);
    if (domains.any((value) => value != domain)) {
      return const <String>[];
    }
  }
  return List<String>.unmodifiable(candidates);
}
