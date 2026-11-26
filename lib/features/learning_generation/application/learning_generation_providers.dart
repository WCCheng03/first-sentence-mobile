import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/state/app_data_change.dart';

import 'package:uuid/uuid.dart';

import '../../../core/io/learning_material_file_gateway.dart';
import '../../../core/db/app_database_provider.dart';
import '../../../core/diagnostics/diagnostics_providers.dart';
import '../../local_ai/application/local_ai_providers.dart';
import '../../local_ai/data/mimo_key_store.dart';
import '../../local_ai/domain/llm_provider_models.dart';
import '../../local_ai/domain/space_id.dart';
import '../../local_ai/domain/structured_llm_models.dart';
import '../../local_learning/application/local_learning_providers.dart';
import '../background/generated_draft_store.dart';
import '../background/learning_generation_task_store.dart';
import '../data/generation_preferences_repository.dart';
import '../data/learning_generation_service.dart';
import '../data/learning_material_generator.dart';
import '../data/learning_material_reader.dart';
import '../domain/chunk_draft_decoder.dart';
import '../domain/generated_pack_merger.dart';
import '../domain/learning_material_chunker.dart';
import '../domain/learning_material_prompts.dart';
import 'generation_source_matcher.dart';
import 'learning_generation_controller.dart';
import 'word_re_review_service.dart';
import 'learning_generation_task_providers.dart';
import 'learning_generation_preflight.dart';

/// Device file gateway used to pick learning-material sources.
final learningMaterialFileGatewayProvider =
    Provider<LearningMaterialFileGateway>(
      (ref) => PluginLearningMaterialFileGateway(),
    );

final learningMaterialReaderProvider = Provider<LearningMaterialReader>(
  (ref) => DefaultLearningMaterialReader(),
);

final learningMaterialChunkerProvider = Provider<LearningMaterialChunker>(
  (ref) => const LearningMaterialChunker(),
);

final learningGenerationPreflightProvider =
    Provider<LearningGenerationPreflight>(
      (ref) => LearningGenerationPreflight(
        reader: ref.watch(learningMaterialReaderProvider),
        chunker: ref.watch(learningMaterialChunkerProvider),
      ),
    );

final generationSourceMatcherProvider = Provider<GenerationSourceMatcher>(
  (ref) =>
      GenerationSourceMatcher(library: ref.watch(libraryRepositoryProvider)),
);

final generationPreferencesRepositoryProvider =
    Provider<GenerationPreferencesRepository>(
      (ref) => GenerationPreferencesRepository(ref.watch(appDatabaseProvider)),
    );

final learningMaterialPromptsProvider = Provider<LearningMaterialPrompts>(
  (ref) => const LearningMaterialPrompts(),
);

/// Task-scoped structured-output cache shared by the foreground generator and
/// the persisted generation task snapshot.
final learningGenerationOutputModesProvider =
    Provider<StructuredOutputModeCache>((ref) => StructuredOutputModeCache());

final learningMaterialGeneratorProvider = Provider<LearningMaterialGenerator>(
  (ref) => LearningMaterialGenerator(
    llm: ref.watch(structuredLlmClientProvider),
    space: SpaceId.guest(),
    prompts: ref.watch(learningMaterialPromptsProvider),
    decoder: const ChunkDraftDecoder(),
    outputModes: ref.watch(learningGenerationOutputModesProvider),
  ),
);

final learningGenerationServiceProvider = Provider<LearningGenerationService>(
  (ref) => LearningGenerationService(
    reader: ref.watch(learningMaterialReaderProvider),
    chunker: ref.watch(learningMaterialChunkerProvider),
    generator: ref.watch(learningMaterialGeneratorProvider),
    merger: GeneratedPackMerger(library: ref.watch(libraryRepositoryProvider)),
    uuid: const Uuid(),
    clock: ref.watch(learningClockProvider),
  ),
);

/// Component-pipeline service used by explicit manual word re-review.
final wordReReviewServiceProvider = Provider<WordReReviewService>(
  (ref) => WordReReviewService(
    generator: ref.watch(learningMaterialGeneratorProvider),
  ),
);

/// Encrypted debounced work-draft store. The task snapshot remains separate.
final learningGenerationDraftStoreProvider = Provider<GeneratedDraftStore>((
  ref,
) {
  return EncryptedGeneratedDraftStore(
    files: FileGeneratedDraftFileStore(),
    cipher: AesGcmLearningGenerationTaskCipher(
      keys: SecureLearningGenerationTaskKeyStore(FlutterSecureValueStore()),
    ),
  );
});
final StateNotifierProvider<
  LearningGenerationController,
  LearningGenerationState
>
learningGenerationControllerProvider =
    StateNotifierProvider<
      LearningGenerationController,
      LearningGenerationState
    >((ref) {
      return LearningGenerationController(
        service: ref.watch(learningGenerationServiceProvider),
        reReviewService: ref.watch(wordReReviewServiceProvider),
        library: ref.watch(libraryRepositoryProvider),
        taskStore: ref.watch(learningGenerationTaskStoreProvider),
        flushDraftBeforeDiscard: () => ref
            .read(learningGenerationTaskControllerProvider.notifier)
            .flushDraft(),
        prepareImportPersistence: () async {
          final taskController = ref.read(
            learningGenerationTaskControllerProvider.notifier,
          );
          if (!taskController.hasPendingImportPersistence) {
            return true;
          }
          return taskController.prepareImportPersistence();
        },
        onTrace: (name, context) => ref
            .read(performanceTrackerProvider)
            .startTrace(name, context: context),
        cleanupImportedTask: () async {
          // Runs when the user leaves the success screen.
          await ref
              .read(learningGenerationTaskControllerProvider.notifier)
              .completeImportedTask();
        },
        onLibraryChanged: () async {
          // The generated pack import is reactive; prepare the current day
          // explicitly when a plan already exists.
          final plan = await ref.read(libraryRepositoryProvider).currentPlan();
          if (plan == null) {
            return;
          }
          await ref
              .read(learningPreparationServiceProvider)
              .prepareCurrentDay(
                plan,
                now: ref.read(learningClockProvider).nowUtc(),
              );
        },
      );
    });

/// Active text-model profile of the guest space, or null when unset.
final learningGuestLlmProfileProvider = FutureProvider.autoDispose<LlmProfile?>(
  (ref) {
    ref.watchAppDataRevision();
    final repository = ref.watch(llmProviderRepositoryProvider);
    return repository.activeProfile(SpaceId.guest());
  },
);
