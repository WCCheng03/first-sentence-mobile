// ignore_for_file: prefer_initializing_formals

import '../data/learning_language_repository.dart';
import '../data/learning_library_repository.dart';
import '../data/study_repository.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_models.dart';

/// Executes explicit learning preparation commands.
///
/// Bootstrap applies one-time canonical definition backfills, then refreshes
/// the language catalog. Day preparation delegates to [StudyRepository].
class LearningPreparationService {
  LearningPreparationService({
    required LearningLibraryRepository library,
    required LearningLanguageRepository languages,
    required StudyRepository study,
    required LearningClock clock,
    Future<void> Function()? seedBundledResources,
  }) : library = library,
       _languages = languages,
       _study = study,
       _clock = clock,
       _seedBundledResources = seedBundledResources;

  /// The library facade used by learning preparation entry points.
  final LearningLibraryRepository library;
  final LearningLanguageRepository _languages;
  final StudyRepository _study;
  final LearningClock _clock;
  final Future<void> Function()? _seedBundledResources;

  Future<void> ensureBootstrap() async {
    await library.backfillCanonicalDefinitions();
    await _seedBundledResources?.call();
    await _languages.seedFromLibrary();
  }

  Future<void> prepareCurrentDay(
    LearningPlan plan, {
    required DateTime now,
  }) async {
    await _study.loadOrCreateDay(plan: plan, clock: _CommandClock(_clock, now));
  }
}

/// Presents the explicit command instant while retaining the injected clock's
/// time-zone and calendar behavior.
class _CommandClock extends LearningClock {
  _CommandClock(this._source, DateTime now) : _now = now.toUtc();

  final LearningClock _source;
  final DateTime _now;

  @override
  Duration get localOffset => _source.localOffset;

  @override
  DateTime nowUtc() => _now;

  @override
  String localDate(DateTime instant) => _source.localDate(instant);

  @override
  DateTime startOfLocalDay(String localDate) =>
      _source.startOfLocalDay(localDate);
}
