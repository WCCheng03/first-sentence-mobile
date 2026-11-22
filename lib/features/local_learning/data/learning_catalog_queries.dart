import '../../../core/async/watch_latest_snapshot.dart';
import '../../../core/db/app_database.dart';
import '../domain/canonical_words.dart';
import '../domain/learning_models.dart';
import '../domain/learning_plan_context.dart';
import 'learning_language_repository.dart';
import 'learning_library_repository.dart';

const Set<String> _currentPlanTables = <String>{
  'learning_plans',
  'learning_plan_materials',
  'learning_packs',
};

const Set<String> _planContextTables = <String>{
  ..._currentPlanTables,
  'learning_languages',
};

const Set<String> _resourceMaterialTables = <String>{'learning_packs'};

const Set<String> _languageTables = <String>{'learning_languages'};

const Set<String> _languageSummaryTables = <String>{
  'learning_languages',
  'learning_packs',
  'canonical_words',
  'canonical_word_sources',
};

/// Read-only catalog snapshots scoped to the tables each query depends on.
class LearningCatalogQueries {
  LearningCatalogQueries(this._database, this._library, this._languages);

  final AppDatabase _database;
  final LearningLibraryRepository _library;
  final LearningLanguageRepository _languages;

  Stream<LearningPlan?> watchCurrentPlan() {
    return watchLatestSnapshot(
      changes: _database.tableChanges(_currentPlanTables),
      load: _library.currentPlan,
    );
  }

  Stream<LearningPlanContext?> watchCurrentPlanContext() {
    return watchLatestSnapshot(
      changes: _database.tableChanges(_planContextTables),
      load: () async {
        final plan = await _library.currentPlan();
        if (plan == null) return null;

        final materials = await _library.listResourceMaterialsFor(
          plan.materialIds,
        );
        final hasValidMaterials = _hasValidMaterials(plan, materials);
        return LearningPlanContext(
          plan: plan,
          materials: materials,
          hasValidMaterials: hasValidMaterials,
        );
      },
    );
  }

  Stream<List<ResourceMaterialSummary>> watchResourceMaterials({
    String? languageCode,
  }) {
    final normalizedLanguage = languageCode == null
        ? null
        : normalizeLanguageCode(languageCode);

    return watchLatestSnapshot(
      changes: _database.tableChanges(_resourceMaterialTables),
      load: () async {
        final materials = await _library.listResourceMaterials();
        if (normalizedLanguage == null) return materials;
        return [
          for (final material in materials)
            if (normalizeLanguageCode(material.languageCode) ==
                normalizedLanguage)
              material,
        ];
      },
    );
  }

  Stream<List<LearningLanguage>> watchLanguages() {
    return watchLatestSnapshot(
      changes: _database.tableChanges(_languageTables),
      load: _languages.listLanguages,
    );
  }

  Stream<List<LearningLanguageSummary>> watchLanguageSummaries() {
    return watchLatestSnapshot(
      changes: _database.tableChanges(_languageSummaryTables),
      load: _languages.listLanguageSummaries,
    );
  }

  bool _hasValidMaterials(
    LearningPlan plan,
    List<ResourceMaterialSummary> materials,
  ) {
    final materialIds = plan.materialIds.toSet();
    if (materialIds.isEmpty || materials.length != materialIds.length) {
      return false;
    }
    final languageCode = normalizeLanguageCode(plan.languageCode);
    return materials.every(
      (material) =>
          materialIds.contains(material.id) &&
          normalizeLanguageCode(material.languageCode) == languageCode,
    );
  }
}
