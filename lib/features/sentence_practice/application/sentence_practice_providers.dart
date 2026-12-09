import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/app_database_provider.dart';
import '../../local_ai/application/local_ai_providers.dart';
import '../../local_learning/application/local_learning_providers.dart';
import '../../local_learning/domain/learning_models.dart';
import '../data/sentence_practice_content_repository.dart';
import '../data/sentence_practice_device_preferences.dart';
import '../data/sentence_practice_evaluator.dart';
import '../data/sentence_practice_generator.dart';
import '../data/sentence_practice_repository.dart';
import '../data/sentence_practice_settings_store.dart';
import '../domain/sentence_practice_content_resolver.dart';
import '../domain/sentence_practice_models.dart';
import 'sentence_practice_config_controller.dart';
import 'sentence_practice_session_controller.dart';
import 'sentence_practice_start_service.dart';

/// Persists only the reusable practice shape, never the per-visit language.
final sentencePracticeSettingsStoreProvider =
    Provider<SentencePracticeSettingsStore>((ref) {
      return SentencePracticeSettingsStore(ref.watch(appDatabaseProvider));
    });

/// Device-only privacy acknowledgement, backed by secure storage.
final sentencePracticeDevicePreferencesProvider =
    Provider<SentencePracticeDevicePreferences>((ref) {
      return SentencePracticeDevicePreferences(
        ref.watch(secureValueStoreProvider),
      );
    });

final sentencePracticeConfigPersistenceProvider =
    Provider<SentencePracticeConfigPersistence>((ref) {
      return StoreSentencePracticeConfigPersistence(
        settings: ref.watch(sentencePracticeSettingsStoreProvider),
        preferences: ref.watch(sentencePracticeDevicePreferencesProvider),
      );
    });

/// Reads local candidate words from the current plan or selected language.
final sentencePracticeCandidateReaderProvider =
    Provider<DatabaseSentencePracticeCandidateReader>((ref) {
      return DatabaseSentencePracticeCandidateReader(
        ref.watch(appDatabaseProvider),
        library: ref.watch(libraryRepositoryProvider),
        study: ref.watch(studyRepositoryProvider),
        mastered: ref.watch(masteredWordStoreProvider),
        clock: ref.watch(learningClockProvider),
      );
    });

final sentencePracticeContentResolverProvider =
    Provider<SentencePracticeContentResolver>((ref) {
      return SentencePracticeContentResolver(
        ref.watch(sentencePracticeCandidateReaderProvider),
      );
    });

final sentencePracticeGeneratorProvider = Provider<SentencePracticeGenerator>((
  ref,
) {
  return SentencePracticeGenerator(llm: ref.watch(structuredLlmClientProvider));
});

final sentencePracticeEvaluatorProvider = Provider<SentencePracticeEvaluator>((
  ref,
) {
  return SentencePracticeEvaluator(llm: ref.watch(structuredLlmClientProvider));
});

final sentencePracticeRepositoryProvider = Provider<SentencePracticeRepository>(
  (ref) {
    final clock = ref.watch(learningClockProvider);
    return SentencePracticeRepository(
      ref.watch(appDatabaseProvider),
      clock: () => clock.nowUtc(),
    );
  },
);

/// Newest-first factual session list for the history screen.
final sentencePracticeHistoryProvider =
    StreamProvider.autoDispose<List<SentencePracticeSessionSummary>>((ref) {
      return ref.watch(sentencePracticeRepositoryProvider).watchSummaries().map(
        (summaries) {
          final sorted = List<SentencePracticeSessionSummary>.of(summaries)
            ..sort((left, right) {
              final compared = right.createdAt.compareTo(left.createdAt);
              return compared != 0
                  ? compared
                  : right.sessionId.compareTo(left.sessionId);
            });
          return List<SentencePracticeSessionSummary>.unmodifiable(sorted);
        },
      );
    });

/// Counts unfinished sessions without affecting daily learning state.
final sentencePracticeInProgressCountProvider = StreamProvider.autoDispose<int>(
  (ref) {
    return ref
        .watch(sentencePracticeRepositoryProvider)
        .watchSummaries()
        .map(
          (summaries) => summaries
              .where(
                (summary) =>
                    summary.status == SentencePracticeSessionStatus.inProgress,
              )
              .length,
        );
  },
);

/// One complete snapshot used by the read-only summary screen.
final sentencePracticeSessionSummaryProvider = FutureProvider.autoDispose
    .family<SentencePracticeSessionSnapshot?, String>((ref, sessionId) {
      return ref
          .watch(sentencePracticeRepositoryProvider)
          .loadSession(sessionId);
    });

final sentencePracticeSessionControllerProvider = StateNotifierProvider
    .autoDispose
    .family<
      SentencePracticeSessionController,
      SentencePracticeSessionState,
      String
    >((ref, sessionId) {
      final controller = SentencePracticeSessionController(
        repository: ref.watch(sentencePracticeRepositoryProvider),
        generator: ref.watch(sentencePracticeGeneratorProvider),
        evaluator: ref.watch(sentencePracticeEvaluatorProvider),
        resolver: ref.watch(sentencePracticeContentResolverProvider),
        space: ref.watch(spaceIdProvider),
        engines: ref.watch(cloudEngineRegistryProvider),
        captureLlmSnapshot: () => ref.read(
          cloudLlmSnapshotProvider(ref.read(spaceIdProvider)).future,
        ),
      );
      unawaited(controller.load(sessionId));
      return controller;
    });

/// The production orchestrator shared by setup, repeat-practice and history.
final sentencePracticeStartServiceProvider =
    Provider<SentencePracticeStartService>((ref) {
      return SentencePracticeStartService(
        space: ref.watch(spaceIdProvider),
        library: ref.watch(libraryRepositoryProvider),
        resolver: ref.watch(sentencePracticeContentResolverProvider),
        generator: ref.watch(sentencePracticeGeneratorProvider),
        repository: ref.watch(sentencePracticeRepositoryProvider),
        settingsStore: ref.watch(sentencePracticeSettingsStoreProvider),
        cloudConfigs: ref.watch(cloudConfigRepositoryProvider),
        engines: ref.watch(cloudEngineRegistryProvider),
      );
    });

final sentencePracticeStartCallbackProvider =
    Provider<SentencePracticeStartCallback>((ref) {
      final service = ref.watch(sentencePracticeStartServiceProvider);
      return ({required config, cancelToken}) =>
          service.start(config: config, cancelToken: cancelToken);
    });

/// Setup state stays stable while its catalog and plan dependencies update.
final sentencePracticeConfigControllerProvider =
    StateNotifierProvider.autoDispose<
      SentencePracticeConfigController,
      SentencePracticeConfigState
    >((ref) {
      final initialLanguages =
          ref.read(learningCatalogLanguagesProvider).valueOrNull ??
          const <LearningLanguage>[];
      final initialPlanLanguageCode = ref
          .read(learningCurrentPlanProvider)
          .valueOrNull
          ?.languageCode;
      final controller = SentencePracticeConfigController(
        installedLanguages: initialLanguages,
        planLanguageCode: initialPlanLanguageCode,
        persistence: ref.watch(sentencePracticeConfigPersistenceProvider),
        startSession: ref.watch(sentencePracticeStartCallbackProvider),
      );
      unawaited(controller.load());

      ref.listen<AsyncValue<List<LearningLanguage>>>(
        learningCatalogLanguagesProvider,
        (previous, next) {
          final languages = next.valueOrNull;
          if (languages != null) {
            controller.reconcileLanguages(languages);
          }
        },
        fireImmediately: true,
      );
      ref.listen<AsyncValue<LearningPlan?>>(learningCurrentPlanProvider, (
        previous,
        next,
      ) {
        if (next.hasValue) {
          controller.reconcilePlanLanguage(next.valueOrNull?.languageCode);
        }
      }, fireImmediately: true);
      return controller;
    });
