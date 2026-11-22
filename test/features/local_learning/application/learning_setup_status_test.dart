import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_preparation_service.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_language_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

final DateTime _now = DateTime.utc(2026, 10, 31, 8);

class _FlakyLearningPreparationService extends LearningPreparationService {
  _FlakyLearningPreparationService({
    required super.library,
    required super.languages,
    required super.study,
    required super.clock,
  });

  int calls = 0;

  @override
  Future<void> ensureBootstrap() async {
    calls++;
    if (calls == 1) {
      throw StateError('bootstrap failed');
    }
    await super.ensureBootstrap();
  }
}

LearningPackSummary _pack({int wordCount = 1}) {
  return LearningPackSummary(
    id: 'pack.en',
    title: 'English',
    languageCode: 'en',
    languageName: '英语',
    wordCount: wordCount,
    questionCount: wordCount,
    isBuiltin: false,
    contentHash: 'hash',
    createdAt: _now,
    updatedAt: _now,
  );
}

LearningPlan _plan({List<String> materialIds = const ['pack.en']}) {
  return LearningPlan(
    id: 'plan.en',
    languageCode: 'en',
    materialIds: materialIds,
    dailyNewCount: 10,
    createdAt: _now,
    updatedAt: _now,
  );
}

Future<LearningSetupStatus> _readStatus({
  List<LearningLanguage> languages = const [],
  List<LearningPackSummary> packs = const [],
  LearningPlan? plan,
}) async {
  final container = ProviderContainer(
    overrides: [
      learningCatalogLanguagesProvider.overrideWith(
        (ref) => Stream.value(languages),
      ),
      learningResourceMaterialsProvider.overrideWith(
        (ref) => Stream.value(packs),
      ),
      learningCurrentPlanProvider.overrideWith((ref) => Stream.value(plan)),
    ],
  );
  addTearDown(container.dispose);
  return _waitForSetupStatus(container, (_) => true);
}

Future<LearningSetupStatus> _waitForSetupStatus(
  ProviderContainer container,
  bool Function(LearningSetupStatus status) predicate,
) {
  final completer = Completer<LearningSetupStatus>();
  late final ProviderSubscription<AsyncValue<LearningSetupStatus>> subscription;
  subscription = container.listen(learningSetupStatusProvider, (_, next) {
    final status = next.asData?.value;
    if (status != null && predicate(status) && !completer.isCompleted) {
      completer.complete(status);
    }
  }, fireImmediately: true);
  return completer.future.whenComplete(subscription.close);
}

void main() {
  test('hasLanguage is false when catalog is empty', () async {
    final status = await _readStatus();

    expect(status.hasLanguage, isFalse);
    expect(status.hasContent, isFalse);
    expect(status.hasPlan, isFalse);
  });

  test('hasContent ignores packs with zero words', () async {
    final status = await _readStatus(
      languages: const [LearningLanguage(code: 'en', name: '英语')],
      packs: [_pack(wordCount: 0)],
    );

    expect(status.hasLanguage, isTrue);
    expect(status.hasContent, isFalse);
  });

  test('hasContent is true when any pack has words', () async {
    final status = await _readStatus(
      languages: const [LearningLanguage(code: 'en', name: '英语')],
      packs: [_pack(wordCount: 0), _pack(wordCount: 2)],
    );

    expect(status.hasContent, isTrue);
  });

  test('hasPlan reflects the current plan', () async {
    final status = await _readStatus(
      languages: const [LearningLanguage(code: 'en', name: '英语')],
      packs: [_pack()],
      plan: _plan(),
    );

    expect(status.hasLanguage, isTrue);
    expect(status.hasContent, isTrue);
    expect(status.hasPlan, isTrue);
  });

  test('a plan without materials still counts as a plan', () async {
    final status = await _readStatus(
      languages: const [LearningLanguage(code: 'en', name: '英语')],
      packs: [_pack()],
      plan: _plan(materialIds: const []),
    );

    expect(status.hasPlan, isTrue);
  });

  test('setup status follows prerequisite stream updates', () async {
    final languages = StreamController<List<LearningLanguage>>();
    final packs = StreamController<List<LearningPackSummary>>();
    final plans = StreamController<LearningPlan?>();
    addTearDown(languages.close);
    addTearDown(packs.close);
    addTearDown(plans.close);

    final container = ProviderContainer(
      overrides: [
        learningCatalogLanguagesProvider.overrideWith(
          (ref) => languages.stream,
        ),
        learningResourceMaterialsProvider.overrideWith((ref) => packs.stream),
        learningCurrentPlanProvider.overrideWith((ref) => plans.stream),
      ],
    );
    addTearDown(container.dispose);

    final initial = _waitForSetupStatus(
      container,
      (status) => !status.hasLanguage && status.hasContent && status.hasPlan,
    );
    languages.add(const []);
    packs.add([_pack()]);
    plans.add(_plan());

    expect((await initial).hasLanguage, isFalse);

    final updated = _waitForSetupStatus(
      container,
      (status) => status.hasLanguage,
    );
    languages.add(const [LearningLanguage(code: 'en', name: '英语')]);
    final status = await updated;

    expect(status.hasLanguage, isTrue);
    expect(status.hasContent, isTrue);
    expect(status.hasPlan, isTrue);
  });

  test('catalog bootstrap retry recovers after a failure', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db
        .into(db.learningPacks)
        .insert(
          LearningPacksCompanion.insert(
            id: 'pack.retry',
            version: 1,
            title: 'Retry pack',
            languageCode: 'en',
            languageName: 'English',
            contentHash: 'retry-hash',
            createdAt: _now,
            updatedAt: _now,
          ),
        );

    final clock = FixedLearningClock(_now);
    final library = LearningLibraryRepository(db, clock: clock);
    final service = _FlakyLearningPreparationService(
      library: library,
      languages: LearningLanguageRepository(db, clock: clock),
      study: StudyRepository(db, clock: clock, library: library),
      clock: clock,
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        learningClockProvider.overrideWithValue(clock),
        learningPreparationServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(container.dispose);
    final languagesSubscription = container.listen(
      learningCatalogLanguagesProvider,
      (_, __) {},
    );
    addTearDown(languagesSubscription.close);
    final summariesSubscription = container.listen(
      learningCatalogLanguageSummariesProvider,
      (_, __) {},
    );
    addTearDown(summariesSubscription.close);

    await expectLater(
      container.read(learningCatalogLanguagesProvider.future),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      container.read(learningCatalogLanguageSummariesProvider.future),
      throwsA(isA<StateError>()),
    );
    expect(service.calls, 1);

    container.read(learningCatalogBootstrapRetryProvider)();
    container.invalidate(learningCatalogLanguagesProvider);
    container.invalidate(learningCatalogLanguageSummariesProvider);

    final recovered = await container.read(
      learningCatalogLanguagesProvider.future,
    );
    final summaries = await container.read(
      learningCatalogLanguageSummariesProvider.future,
    );
    expect(recovered.map((language) => language.code), contains('en'));
    expect(summaries.single.language.code, 'en');
    expect(summaries.single.materialCount, 1);
    expect(service.calls, 2);
  });
}
