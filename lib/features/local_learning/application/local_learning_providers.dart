import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/state/app_data_change.dart';
import '../../../core/db/app_database_provider.dart';
import '../../../core/diagnostics/diagnostics_providers.dart';
import '../../../core/diagnostics/performance_tracker.dart';
import '../../../core/io/device_file_gateway_provider.dart';
import '../data/bundled_learning_resources.dart';
import '../data/learning_activity_repository.dart';
import '../data/learning_backup_service.dart';
import '../data/learning_catalog_queries.dart';
import '../data/learning_library_repository.dart';
import '../data/learning_progress_queries.dart';
import '../data/learning_stats_repository.dart';
import '../data/learning_transfer_service.dart';
import '../data/learning_language_repository.dart';
import '../data/mastered_word_store.dart';
import '../data/study_repository.dart';
import '../domain/daily_learning_scheduler.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_models.dart';
import '../domain/learning_plan_context.dart';
import '../domain/learning_progress_models.dart';
import '../domain/study_schedule.dart';
import 'learning_read_models.dart';
export 'config_transfer_providers.dart' show configTransferServiceProvider;
export 'learning_read_models.dart';
import 'learning_backup_controller.dart';
import 'learning_library_controller.dart';
import 'learning_preparation_service.dart';
import 'learning_session_controller.dart';

/// Read-only readiness snapshot for the first learning setup.
class LearningSetupStatus {
  const LearningSetupStatus({
    required this.hasLanguage,
    required this.hasContent,
    required this.hasPlan,
    this.languageCount = 0,
    this.contentPackCount = 0,
  });

  final bool hasLanguage;
  final bool hasContent;
  final bool hasPlan;
  final int languageCount;
  final int contentPackCount;
}

final learningClockProvider = Provider<LearningClock>(
  (ref) => const SystemLearningClock(),
);

final libraryRepositoryProvider = Provider<LearningLibraryRepository>((ref) {
  return LearningLibraryRepository(
    ref.watch(appDatabaseProvider),
    clock: ref.watch(learningClockProvider),
  );
});

final studyRepositoryProvider = Provider<StudyRepository>((ref) {
  return StudyRepository(
    ref.watch(appDatabaseProvider),
    clock: ref.watch(learningClockProvider),
    library: ref.watch(libraryRepositoryProvider),
  );
});

final masteredWordStoreProvider = Provider<MasteredWordStore>((ref) {
  return MasteredWordStore(ref.watch(appDatabaseProvider));
});
final learningStatsRepositoryProvider = Provider<LearningStatsRepository>((
  ref,
) {
  return LearningStatsRepository(
    ref.watch(appDatabaseProvider),
    clock: ref.watch(learningClockProvider),
    library: ref.watch(libraryRepositoryProvider),
  );
});

/// Scoped progress reads shared by the statistics, detail and settlement
/// screens.
final learningProgressQueriesProvider = Provider<LearningProgressQueries>((
  ref,
) {
  return LearningProgressQueries(
    database: ref.watch(appDatabaseProvider),
    library: ref.watch(libraryRepositoryProvider),
    study: ref.watch(studyRepositoryProvider),
    stats: ref.watch(learningStatsRepositoryProvider),
    mastered: ref.watch(masteredWordStoreProvider),
    clock: ref.watch(learningClockProvider),
  );
});

final learningActivityRepositoryProvider = Provider<LearningActivityRepository>(
  (ref) {
    return LearningActivityRepository(
      ref.watch(appDatabaseProvider),
      library: ref.watch(libraryRepositoryProvider),
      clock: ref.watch(learningClockProvider),
    );
  },
);

/// Monthly activity for the home card and the records screen.
final learningActivityProvider = StreamProvider.autoDispose
    .family<LearningActivityData?, DateTime>((ref, month) async* {
      ref.watch(appResumeRevisionProvider);
      final context = await ref.watch(learningPlanContextProvider.future);
      if (context == null) {
        yield null;
        return;
      }
      yield* ref
          .watch(learningActivityRepositoryProvider)
          .watchMonth(context.plan, month);
    });

/// One-shot home summary. The home stays mounted offstage, so it must not hold
/// a month stream open while other learning flows are running.
final learningActivitySnapshotProvider = FutureProvider.autoDispose
    .family<LearningActivityData?, DateTime>((ref, month) async {
      ref.watch(appResumeRevisionProvider);
      final context = await ref.watch(learningPlanContextProvider.future);
      if (context == null) return null;
      return ref
          .watch(learningActivityRepositoryProvider)
          .loadMonth(context.plan, month);
    });

final learningStatsProvider = StreamProvider.autoDispose<LearningStatsData?>((
  ref,
) {
  ref.watch(appResumeRevisionProvider);
  return _watchStatsAfterContext(
    ref.watch(learningPlanContextProvider.future),
    ref.watch(learningProgressQueriesProvider),
  );
});

final learningWordDetailProvider = StreamProvider.autoDispose
    .family<LearningWordDetailData?, (String, String)>((ref, key) {
      final (planId, wordId) = key;
      return ref
          .watch(learningProgressQueriesProvider)
          .watchWordDetail(planId: planId, wordId: wordId);
    });

final learningSettlementProvider =
    StreamProvider.autoDispose<LearningSettlementData?>((ref) {
      ref.watch(appResumeRevisionProvider);
      return _watchSettlementAfterContext(
        ref.watch(learningPlanContextProvider.future),
        ref.watch(learningClockProvider),
        ref.watch(learningProgressQueriesProvider),
      );
    });

Stream<LearningStatsData?> _watchStatsAfterContext(
  Future<LearningPlanContext?> contextFuture,
  LearningProgressQueries queries,
) async* {
  final context = await contextFuture;
  if (context == null) {
    yield null;
    return;
  }
  yield* queries.watchStats(context.plan);
}

Stream<LearningSettlementData?> _watchSettlementAfterContext(
  Future<LearningPlanContext?> contextFuture,
  LearningClock clock,
  LearningProgressQueries queries,
) async* {
  final context = await contextFuture;
  if (context == null) {
    yield null;
    return;
  }
  final key = LearningPreparationKey.fromPlan(
    context.plan,
    clock,
    clock.nowUtc(),
  );
  yield* queries.watchSettlement(plan: context.plan, localDate: key.localDate);
}

final learningTransferServiceProvider = Provider<LearningTransferService>((
  ref,
) {
  return LearningTransferService(
    gateway: ref.watch(deviceFileGatewayProvider),
    contentGateway: ref.watch(learningContentFileGatewayProvider),
    currentDatabaseSchemaVersion: ref.watch(appDatabaseProvider).schemaVersion,
  );
});

final learningBackupServiceProvider = Provider<LearningBackupService>((ref) {
  return LearningBackupService(
    database: ref.watch(appDatabaseProvider),
    gateway: ref.watch(deviceFileGatewayProvider),
    studyRepository: ref.watch(studyRepositoryProvider),
    clock: ref.watch(learningClockProvider),
  );
});

/// The language catalog repository.
final learningLanguageRepositoryProvider = Provider<LearningLanguageRepository>(
  (ref) {
    return LearningLanguageRepository(
      ref.watch(appDatabaseProvider),
      clock: ref.watch(learningClockProvider),
    );
  },
);

/// Scoped catalog reads driven by Drift table updates.
final learningCatalogQueriesProvider = Provider<LearningCatalogQueries>((ref) {
  return LearningCatalogQueries(
    ref.watch(appDatabaseProvider),
    ref.watch(libraryRepositoryProvider),
    ref.watch(learningLanguageRepositoryProvider),
  );
});

final bundledLearningResourcesServiceProvider =
    Provider<BundledLearningResourcesService>((ref) {
      return BundledLearningResourcesService(
        bundle: rootBundle,
        library: ref.watch(libraryRepositoryProvider),
        currentDatabaseSchemaVersion: ref
            .watch(appDatabaseProvider)
            .schemaVersion,
      );
    });

final dismissedBundledResourceIdsProvider = FutureProvider<Set<String>>((ref) {
  return ref.watch(libraryRepositoryProvider).dismissedBundledResourceIds();
});

final learningPreparationServiceProvider = Provider<LearningPreparationService>(
  (ref) {
    final bundledResources = ref.watch(bundledLearningResourcesServiceProvider);
    return LearningPreparationService(
      library: ref.watch(libraryRepositoryProvider),
      languages: ref.watch(learningLanguageRepositoryProvider),
      study: ref.watch(studyRepositoryProvider),
      clock: ref.watch(learningClockProvider),
      seedBundledResources: bundledResources.ensureInstalled,
    );
  },
);

/// Seeds the language catalog once for all catalog-dependent reads.
final learningBootstrapProvider = FutureProvider<void>((ref) {
  return ref.watch(learningPreparationServiceProvider).ensureBootstrap();
});

/// The current plan together with the material metadata used by the home.
final learningPlanContextProvider =
    StreamProvider.autoDispose<LearningPlanContext?>((ref) {
      return _watchCatalogAfterBootstrap(
        ref,
        (queries) => queries.watchCurrentPlanContext(),
      );
    });

/// Prepares one semantic plan/day key at most once while it stays cached.
final learningDayPreparationProvider =
    FutureProvider.family<void, LearningPreparationKey>((ref, key) async {
      final clock = ref.watch(learningClockProvider);
      final study = ref.watch(studyRepositoryProvider);
      final now = clock.nowUtc();
      final plan = _planForPreparationKey(key, now);
      final prepared = await study.loadPreparedDay(
        plan: plan,
        localDate: key.localDate,
      );
      if (prepared != null) {
        return;
      }
      await ref
          .watch(learningPreparationServiceProvider)
          .prepareCurrentDay(plan, now: now);
    });

/// Watches the frozen day after its preparation command has completed.
final learningStudyDayProvider =
    StreamProvider.family<StudyDay?, LearningPreparationKey>((ref, key) {
      final preparation = ref.watch(learningDayPreparationProvider(key).future);
      final study = ref.watch(studyRepositoryProvider);
      final clock = ref.watch(learningClockProvider);
      final plan = _planForPreparationKey(key, clock.nowUtc());
      return (() async* {
        await preparation;
        yield* study.watchDay(plan: plan, localDate: key.localDate);
      })();
    });

/// SQL-backed progress counters for one plan.
final learningOverviewProvider = StreamProvider.autoDispose
    .family<LearningOverview, LearningPlan>((ref, plan) {
      return ref.watch(learningStatsRepositoryProvider).watchOverview(plan);
    });

/// Combines plan metadata, the prepared day and aggregate progress.
final learningHomeProvider = Provider<AsyncValue<LearningHomeData?>>((ref) {
  final context = ref.watch(learningPlanContextProvider);
  if (context.hasError) {
    return AsyncValue.error(
      context.error!,
      context.stackTrace ?? StackTrace.current,
    );
  }
  if (context.isLoading && !context.hasValue) {
    return const AsyncValue.loading();
  }
  final planContext = context.value;
  if (planContext == null) {
    return const AsyncValue.data(null);
  }

  ref.watch(appResumeRevisionProvider);
  final plan = planContext.plan;
  final clock = ref.watch(learningClockProvider);
  final now = clock.nowUtc();
  final overview = ref.watch(learningOverviewProvider(plan));
  final materials = planContext.hasValidMaterials
      ? planContext.materials
      : const <ResourceMaterialSummary>[];
  final AsyncValue<StudyDay?> day;
  if (planContext.hasValidMaterials) {
    final key = LearningPreparationKey.fromPlan(plan, clock, now);
    day = ref.watch(learningStudyDayProvider(key));
  } else {
    day = AsyncValue.data(
      StudyDay(
        planId: plan.id,
        localDate: clock.localDate(now),
        newItems: const [],
        reviewItems: const [],
      ),
    );
  }

  if (overview.hasError) {
    return AsyncValue.error(
      overview.error!,
      overview.stackTrace ?? StackTrace.current,
    );
  }
  if (day.hasError) {
    return AsyncValue.error(day.error!, day.stackTrace ?? StackTrace.current);
  }
  if ((overview.isLoading && !overview.hasValue) ||
      (day.isLoading && !day.hasValue)) {
    return const AsyncValue.loading();
  }
  final today = day.value;
  if (today == null) {
    return AsyncValue.error(
      StateError('Prepared day was not available for ${plan.id}.'),
      StackTrace.current,
    );
  }
  return AsyncValue.data(
    LearningHomeData(
      plan: plan,
      materials: materials,
      overview: overview.value!,
      today: today,
    ),
  );
});

/// Awaits the current reactive home snapshot for startup tracing and callers
/// that need a future rather than an [AsyncValue].
final _learningHomeReadyTraceProvider = Provider<_LearningHomeReadyTrace>((
  ref,
) {
  final trace = _LearningHomeReadyTrace();
  ref.onDispose(trace.cancel);
  return trace;
});

final learningHomeReadyProvider = FutureProvider<LearningHomeData?>((
  ref,
) async {
  final trace = ref.watch(_learningHomeReadyTraceProvider);
  trace.start(ref.read(performanceTrackerProvider));
  try {
    final data = await _awaitLearningHome(ref, trace);
    trace.finish(
      context: {
        'wordCountBucket': bucketQuantity(data?.overview.totalCount ?? 0),
      },
    );
    return data;
  } on Object {
    trace.cancel();
    rethrow;
  }
});

Future<LearningHomeData?> _awaitLearningHome(
  Ref ref,
  _LearningHomeReadyTrace trace,
) {
  final initial = ref.read(learningHomeProvider);
  Completer<LearningHomeData?>? pending;
  if (initial.isLoading) {
    pending = Completer<LearningHomeData?>();
  }

  ref.listen<AsyncValue<LearningHomeData?>>(learningHomeProvider, (_, next) {
    final waiting = pending;
    if (waiting != null && !waiting.isCompleted && !next.isLoading) {
      trace.record(next);
      if (next.hasError) {
        waiting.completeError(
          next.error!,
          next.stackTrace ?? StackTrace.current,
        );
      } else {
        waiting.complete(next.value);
      }
      return;
    }

    // The ready future already settled: invalidate it only when the reactive
    // home actually changed, so a repeated equivalent snapshot cannot loop.
    final changed = !next.isLoading ? trace.record(next) : false;
    if (changed) {
      ref.invalidateSelf();
    }
  });

  if (!initial.isLoading) {
    trace.record(initial);
    if (initial.hasError) {
      Error.throwWithStackTrace(
        initial.error!,
        initial.stackTrace ?? StackTrace.current,
      );
    }
    return Future<LearningHomeData?>.value(initial.value);
  }
  return pending!.future;
}

class _LearningHomeReadyTrace {
  PerformanceTraceHandle? _handle;
  bool _finished = false;
  Object? _snapshotFingerprint;

  bool record(AsyncValue<LearningHomeData?> value) {
    final fingerprint = value.hasError
        ? Object.hash('error', value.error.runtimeType, value.error.toString())
        : _homeFingerprint(value.value);
    final changed = fingerprint != _snapshotFingerprint;
    _snapshotFingerprint = fingerprint;
    return changed;
  }

  Object _homeFingerprint(LearningHomeData? data) {
    if (data == null) {
      return Object.hash('no-plan', 0);
    }
    return Object.hash(
      data.plan.id,
      data.plan.languageCode,
      Object.hashAll(data.plan.materialIds),
      data.overview.totalCount,
      data.overview.learnedCount,
      data.overview.masteredCount,
      data.overview.dueCount,
      data.overview.completedDayCount,
      data.today.localDate,
      data.today.completedCount,
      Object.hashAll(
        data.today.items.map(
          (item) => Object.hash(
            item.wordKey,
            item.item.status,
            item.item.learningStage,
            item.item.learningCorrectCount,
            item.item.learningWrongStreak,
            item.item.learningRelearnCount,
            item.item.reviewDictationQuestionKey,
            item.item.reviewOtherQuestionKey,
            item.item.reviewDictationPassedAt,
            item.item.reviewOtherPassedAt,
            item.item.reviewWrongCount,
          ),
        ),
      ),
    );
  }

  void start(PerformanceTracker tracker) {
    if (_finished || _handle != null) {
      return;
    }
    _handle = tracker.startTrace('learningHomeLoad');
  }

  void finish({required Map<String, Object?> context}) {
    if (_finished) {
      return;
    }
    _finished = true;
    _handle?.finish(context: context);
    _handle = null;
  }

  void cancel() {
    if (_finished) {
      return;
    }
    _finished = true;
    _handle?.cancel();
    _handle = null;
  }
}

LearningPlan _planForPreparationKey(LearningPreparationKey key, DateTime now) {
  final instant = now.toUtc();
  return LearningPlan(
    id: key.planId,
    languageCode: key.languageCode,
    materialIds: key.materialIds,
    dailyNewCount: key.dailyNewCount,
    createdAt: instant,
    updatedAt: instant,
  );
}

/// Clears the cached seed result so catalog error retries can run it again.
final learningCatalogBootstrapRetryProvider = Provider<void Function()>((ref) {
  return () => ref.invalidate(learningBootstrapProvider);
});

Stream<T> _watchCatalogAfterBootstrap<T>(
  Ref ref,
  Stream<T> Function(LearningCatalogQueries queries) watch,
) {
  final bootstrap = ref.watch(learningBootstrapProvider.future);
  final changes = watch(ref.watch(learningCatalogQueriesProvider));
  return _watchAfterBootstrap(bootstrap, changes);
}

Stream<T> _watchAfterBootstrap<T>(
  Future<void> bootstrap,
  Stream<T> changes,
) async* {
  await bootstrap;
  yield* changes;
}

/// Resource materials of one language, ordered for the plan editor.
final learningMaterialsForLanguageProvider = StreamProvider.autoDispose
    .family<List<ResourceMaterialSummary>, String>((ref, languageCode) {
      return _watchCatalogAfterBootstrap(
        ref,
        (queries) => queries.watchResourceMaterials(languageCode: languageCode),
      );
    });

/// Every installed resource material, ordered for management and export.
final learningResourceMaterialsProvider =
    StreamProvider<List<ResourceMaterialSummary>>((ref) {
      return _watchCatalogAfterBootstrap(
        ref,
        (queries) => queries.watchResourceMaterials(),
      );
    });

/// Catalog summaries for the language management tiles.
final learningCatalogLanguageSummariesProvider =
    StreamProvider.autoDispose<List<LearningLanguageSummary>>((ref) {
      return _watchCatalogAfterBootstrap(
        ref,
        (queries) => queries.watchLanguageSummaries(),
      );
    });

/// The one current plan.
final learningCurrentPlanProvider = StreamProvider<LearningPlan?>((ref) {
  return _watchCatalogAfterBootstrap(
    ref,
    (queries) => queries.watchCurrentPlan(),
  );
});

/// Catalog languages with display names.
final learningCatalogLanguagesProvider =
    StreamProvider.autoDispose<List<LearningLanguage>>((ref) {
      return _watchCatalogAfterBootstrap(
        ref,
        (queries) => queries.watchLanguages(),
      );
    });

/// Aggregates the three first-run prerequisites without persisting anything.
final learningSetupStatusProvider = Provider<AsyncValue<LearningSetupStatus>>((
  ref,
) {
  final languages = ref.watch(learningCatalogLanguagesProvider);
  final packs = ref.watch(learningResourceMaterialsProvider);
  final plan = ref.watch(learningCurrentPlanProvider);

  if (languages.hasError) {
    return AsyncValue.error(
      languages.error!,
      languages.stackTrace ?? StackTrace.current,
    );
  }
  if (packs.hasError) {
    return AsyncValue.error(
      packs.error!,
      packs.stackTrace ?? StackTrace.current,
    );
  }
  if (plan.hasError) {
    return AsyncValue.error(plan.error!, plan.stackTrace ?? StackTrace.current);
  }
  if ((languages.isLoading && !languages.hasValue) ||
      (packs.isLoading && !packs.hasValue) ||
      (plan.isLoading && !plan.hasValue)) {
    return const AsyncValue.loading();
  }

  final nonEmptyPacks = packs.value!
      .where((pack) => pack.wordCount > 0)
      .toList(growable: false);
  return AsyncValue.data(
    LearningSetupStatus(
      hasLanguage: languages.value!.isNotEmpty,
      hasContent: nonEmptyPacks.isNotEmpty,
      hasPlan: plan.value != null,
      languageCount: languages.value!.length,
      contentPackCount: nonEmptyPacks.length,
    ),
  );
});

/// Languages usable by the structured chat form, from the unified catalog.
final learningStructuredChatLanguagesProvider =
    StreamProvider.autoDispose<List<LearningLanguage>>((ref) {
      return _watchCatalogAfterBootstrap(
        ref,
        (queries) => queries.watchLanguages(),
      );
    });

/// Editable state for the current plan. The repository keeps the plan ID.
final learningPlanEditorProvider = StateNotifierProvider.autoDispose
    .family<
      LearningPlanEditorController,
      LearningPlanEditorState,
      LearningPlan?
    >((ref, initialPlan) {
      return LearningPlanEditorController(
        library: ref.watch(libraryRepositoryProvider),
        initialPlan: initialPlan,
        onPlanSaved: (plan) {
          final preparation = ref.read(learningPreparationServiceProvider);
          final now = ref.read(learningClockProvider).nowUtc();
          return preparation.prepareCurrentDay(plan, now: now);
        },
      );
    });

/// Matching and due counts for the filters currently shown in the editor.
///
/// The stream follows the stats repository's scoped table set, so catalog
/// imports and restores refresh the preview without a global revision signal.
final learningPlanScopeProvider = StreamProvider.autoDispose
    .family<LearningOverview, LearningPlan>((ref, plan) {
      return ref.watch(learningStatsRepositoryProvider).watchOverview(plan);
    });

final learningSessionProvider =
    StateNotifierProvider<LearningSessionController, LearningSessionState>((
      ref,
    ) {
      return LearningSessionController(
        library: ref.watch(libraryRepositoryProvider),
        study: ref.watch(studyRepositoryProvider),
        mastered: ref.watch(masteredWordStoreProvider),
        clock: ref.watch(learningClockProvider),
        scheduler: DailyLearningScheduler(),
        onTrace: (name, context) => ref
            .read(performanceTrackerProvider)
            .startTrace(name, context: context),
      );
    });

final contentImportProvider =
    StateNotifierProvider<ContentImportController, ContentImportState>((ref) {
      return ContentImportController(
        library: ref.watch(libraryRepositoryProvider),
        transfer: ref.watch(learningTransferServiceProvider),
        clock: ref.watch(learningClockProvider),
        onTrace: (name, context) => ref
            .read(performanceTrackerProvider)
            .startTrace(name, context: context),
      );
    });

final backupRestoreProvider =
    StateNotifierProvider<BackupRestoreController, BackupRestoreState>((ref) {
      return BackupRestoreController(
        backupService: ref.watch(learningBackupServiceProvider),
        clock: ref.watch(learningClockProvider),
      );
    });
