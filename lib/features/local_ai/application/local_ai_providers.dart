import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ai/cloud_config_repository.dart';
import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/ai/cloud_credential_store.dart';
import '../../../core/ai/cloud_engine_registry.dart';
import '../../../core/db/app_database_provider.dart';
import '../../../core/diagnostics/diagnostics_providers.dart';
import '../../../core/state/app_data_change.dart';
import '../data/context_summary_repository.dart';
import '../data/conversation_role_migration_service.dart';
import '../data/conversation_role_voice_migration_service.dart';
import 'conversation_role_audition_service.dart';
import 'conversation_role_editor_controller.dart';
import 'conversation_role_library_controller.dart';
import 'fish_tts_settings_controller.dart';
import 'fish_voice_library_controller.dart';
import 'fish_voice_preview_controller.dart';
import 'mimo_voice_audition_controller.dart';
import '../data/conversation_role_repository.dart';
import '../data/fish_tts_client.dart';
import '../data/fish_tts_key_store.dart';
import '../data/fish_tts_settings_repository.dart';
import '../data/fish_voice_repository.dart';
import '../data/local_ai_file_store.dart';
import '../data/legacy_local_space_migration.dart';
import '../data/local_session_repository.dart';
import '../data/local_voice_repository.dart';
import '../data/tts_usage_defaults_repository.dart';
import '../data/voice_asset_repository.dart';
import '../data/mimo_asr_client.dart';
import '../data/mimo_key_store.dart';
import '../data/mimo_tts_client.dart';
import '../data/voice_recorder.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import '../../local_learning/application/local_learning_providers.dart';
import 'audio_pipeline.dart';
import 'tts_gateway.dart' as gateway;
import 'context_summary_service.dart';
import 'local_ai_home_controller.dart';
import 'structured_chat_scene_designer.dart';
import 'llm_model_catalog_service.dart';
import 'local_chat_controller.dart';
import 'voice_library_controller.dart';
import 'voice_profile_editor_controller.dart';
import 'asr_recipient_consent_store.dart';
import 'voice_input_controller.dart';
import 'voice_key_controller.dart';
import 'local_ai_bootstrap.dart';
import 'local_ai_snapshot_repairer.dart';
import '../data/anthropic_messages_adapter.dart';
import '../data/llm_client.dart';
import '../data/llm_model_catalog.dart';
import '../data/llm_protocol_adapter.dart';
import '../data/llm_provider_key_store.dart';
import '../data/llm_provider_migration.dart';
import '../data/llm_provider_repository.dart';
import '../data/mimo_service_config.dart';
import '../data/openai_chat_completions_adapter.dart';
import '../data/openai_responses_adapter.dart';
import '../domain/llm_provider_models.dart';
import '../domain/structured_llm_models.dart';
import 'llm_settings_controller.dart';
import 'cloud_voice_settings_controller.dart';

final secureValueStoreProvider = Provider<SecureValueStore>(
  (ref) => FlutterSecureValueStore(),
);

final cloudConfigRepositoryProvider = Provider<CloudConfigRepository>(
  (ref) => CloudConfigRepository(ref.watch(appDatabaseProvider)),
);

final ttsUsageDefaultsRepositoryProvider = Provider<TtsUsageDefaultsRepository>(
  (ref) => TtsUsageDefaultsRepository(ref.watch(appDatabaseProvider)),
);

final cloudLlmSnapshotProvider =
    FutureProvider.family<CloudEngineSnapshot?, SpaceId>((ref, space) async {
      final config = await ref
          .watch(cloudConfigRepositoryProvider)
          .active(space, AiModality.llm);
      return config == null ? null : CloudEngineSnapshot.fromConfig(config);
    });

final cloudChatTtsConfigProvider =
    FutureProvider.family<CloudProviderConfig?, SpaceId>((ref, space) async {
      final repository = ref.watch(cloudConfigRepositoryProvider);
      await repository.ensureBuiltIns(space);
      final defaults = await ref
          .watch(ttsUsageDefaultsRepositoryProvider)
          .read(space);
      final adapter = defaults.chat;
      if (adapter == null) {
        return null;
      }
      return repository.find(
        CloudConfigRef(
          space: space,
          modality: AiModality.tts,
          id: CloudBuiltInConfigs.voiceProviderId(adapter),
        ),
      );
    });

final cloudChatTtsSnapshotProvider =
    FutureProvider.family<CloudEngineSnapshot?, SpaceId>((ref, space) async {
      final config = await ref.watch(cloudChatTtsConfigProvider(space).future);
      return config == null ? null : CloudEngineSnapshot.fromConfig(config);
    });

final cloudPronunciationTtsSnapshotProvider =
    FutureProvider.family<CloudEngineSnapshot?, SpaceId>((ref, space) async {
      final repository = ref.watch(cloudConfigRepositoryProvider);
      await repository.ensureBuiltIns(space);
      final defaults = await ref
          .watch(ttsUsageDefaultsRepositoryProvider)
          .read(space);
      final adapter = defaults.pronunciation;
      if (adapter == null) {
        return null;
      }
      final config = await repository.find(
        CloudConfigRef(
          space: space,
          modality: AiModality.tts,
          id: CloudBuiltInConfigs.voiceProviderId(adapter),
        ),
      );
      return config == null ? null : CloudEngineSnapshot.fromConfig(config);
    });

final cloudTtsSnapshotProvider = cloudChatTtsSnapshotProvider;

final cloudCredentialStoreProvider = Provider<CloudCredentialStore>((ref) {
  return CloudCredentialStore(
    ref.watch(appDatabaseProvider),
    secureStore: ref.watch(secureValueStoreProvider),
    repository: () => ref.read(cloudConfigRepositoryProvider),
  );
});

final cloudVoiceDioProvider = Provider<Dio>((ref) {
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      sendTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(minutes: 2),
      followRedirects: false,
    ),
  );
  ref.onDispose(() => dio.close(force: true));
  return dio;
});

final mimoKeyStoreProvider = Provider<MimoKeyStore>(
  (ref) => MimoKeyStore(ref.watch(secureValueStoreProvider)),
);

final fishTtsKeyStoreProvider = Provider<FishTtsKeyStore>(
  (ref) => FishTtsKeyStore(ref.watch(secureValueStoreProvider)),
);

final mimoVoiceKeyControllerProvider = StateNotifierProvider.autoDispose
    .family<VoiceKeyController, VoiceKeyState, SpaceId>((ref, space) {
      final credentials = ref.watch(cloudCredentialStoreProvider);
      final fallback = CloudBuiltInConfigs.mimoTts(space);
      Future<CloudProviderConfig> config() async {
        await credentials.ensureBuiltIns(space);
        return await credentials.findBuiltIn(
              space,
              AiModality.tts,
              CloudBuiltInConfigs.mimoTtsId,
            ) ??
            fallback;
      }

      Future<String?> read() async {
        final value = await credentials.readFor(
          CloudEngineSnapshot.fromConfig(await config()),
        );
        final trimmed = value?.trim();
        return trimmed == null || trimmed.isEmpty ? null : trimmed;
      }

      return VoiceKeyController(
        hasKey: () async => await read() != null,
        readKey: read,
        writeKey: (key) async => credentials.write(await config(), key),
        clearKey: () async => credentials.clear(fallback.ref),
      );
    });

final fishVoiceKeyControllerProvider = StateNotifierProvider.autoDispose
    .family<VoiceKeyController, VoiceKeyState, SpaceId>((ref, space) {
      final credentials = ref.watch(cloudCredentialStoreProvider);
      final fallback = CloudBuiltInConfigs.fishTts(space);
      Future<CloudProviderConfig> config() async {
        await credentials.ensureBuiltIns(space);
        return await credentials.findBuiltIn(
              space,
              AiModality.tts,
              CloudBuiltInConfigs.fishTtsId,
            ) ??
            fallback;
      }

      Future<String?> read() async {
        final value = await credentials.readFor(
          CloudEngineSnapshot.fromConfig(await config()),
        );
        final trimmed = value?.trim();
        return trimmed == null || trimmed.isEmpty ? null : trimmed;
      }

      return VoiceKeyController(
        hasKey: () async => await read() != null,
        readKey: read,
        writeKey: (key) async => credentials.write(await config(), key),
        clearKey: () async => credentials.clear(fallback.ref),
      );
    });

final mimoDioProvider = Provider<Dio>((ref) {
  return Dio(
    BaseOptions(
      baseUrl: mimoServiceBaseUrl,
      connectTimeout: const Duration(seconds: 20),
      sendTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 60),
      followRedirects: false,
    ),
  );
});

final mimoTtsClientProvider = Provider<MimoTtsSynthesizer>(
  (ref) => MimoTtsClient(ref.watch(mimoDioProvider)),
);

final fishTtsDioProvider = Provider<Dio>((ref) {
  final dio = Dio(
    BaseOptions(
      baseUrl: FishTtsClient.baseUrl,
      connectTimeout: const Duration(seconds: 20),
      sendTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 60),
      followRedirects: false,
    ),
  );
  ref.onDispose(() => dio.close(force: true));
  return dio;
});

final fishTtsClientProvider = Provider<FishTtsClient>(
  (ref) => FishTtsClient(ref.watch(fishTtsDioProvider)),
);

final fishTtsSettingsRepositoryProvider = Provider<FishTtsSettingsRepository>(
  (ref) => FishTtsSettingsRepository(ref.watch(appDatabaseProvider)),
);

final fishVoiceRepositoryProvider = Provider<FishVoiceRepository>(
  (ref) => FishVoiceRepository(ref.watch(appDatabaseProvider)),
);

final fishTtsSettingsControllerProvider = StateNotifierProvider.autoDispose
    .family<FishTtsSettingsController, FishTtsSettingsState, SpaceId>((
      ref,
      space,
    ) {
      return FishTtsSettingsController(
        repository: ref.watch(fishTtsSettingsRepositoryProvider),
        voices: ref.watch(fishVoiceRepositoryProvider),
        space: space,
      );
    });

final fishVoiceLibraryControllerProvider = StateNotifierProvider.autoDispose
    .family<FishVoiceLibraryController, FishVoiceLibraryState, SpaceId>((
      ref,
      space,
    ) {
      return FishVoiceLibraryController(
        space: space,
        repository: ref.watch(fishVoiceRepositoryProvider),
        bus: ref.watch(appDataChangeBusProvider),
      );
    });

final fishVoicePreviewControllerProvider = StateNotifierProvider.autoDispose
    .family<FishVoicePreviewController, FishVoicePreviewState, SpaceId>((
      ref,
      space,
    ) {
      return FishVoicePreviewController(
        space: space,
        settings: ref.watch(fishTtsSettingsRepositoryProvider),
        keyStore: ref.watch(fishTtsKeyStoreProvider),
        client: ref.watch(fishTtsClientProvider),
        audioOutput: ref.watch(audioOutputProvider),
        cloudTts: ref.watch(ttsGatewayProvider(space)),
        resolveSnapshot: () async {
          final config = await ref.read(
            cloudChatTtsConfigProvider(space).future,
          );
          return config == null ? null : CloudEngineSnapshot.fromConfig(config);
        },
      );
    });
final ttsGatewayProvider = Provider.family<gateway.TtsSynthesizer, SpaceId>((
  ref,
  space,
) {
  return gateway.TtsGateway(
    space: space,
    mimoTts: ref.watch(mimoTtsClientProvider),
    fishTts: ref.watch(fishTtsClientProvider),
    mimoKeys: ref.watch(mimoKeyStoreProvider),
    fishKeys: ref.watch(fishTtsKeyStoreProvider),
    cloudEngines: ref.watch(cloudEngineRegistryProvider),
    allowFishCueRetry: false,
  );
});

final mimoAsrClientProvider = Provider<SpeechTranscriber>(
  (ref) => MimoAsrClient(ref.watch(mimoDioProvider)),
);

final voiceRecorderProvider = Provider.autoDispose<VoiceRecorder>((ref) {
  final recorder = DeviceVoiceRecorder();
  ref.onDispose(() {
    unawaited(recorder.dispose());
  });
  return recorder;
});
final localVoiceRepositoryProvider = Provider<LocalVoiceRepository>(
  (ref) => LocalVoiceRepository(ref.watch(appDatabaseProvider)),
);
final voiceLibraryControllerProvider = StateNotifierProvider.autoDispose
    .family<VoiceLibraryController, VoiceLibraryState, SpaceId>((ref, space) {
      return VoiceLibraryController(
        space: space,
        repository: ref.watch(localVoiceRepositoryProvider),
        assets: ref.watch(voiceAssetRepositoryProvider),
        bus: ref.watch(appDataChangeBusProvider),
      );
    });
final voiceProfileEditorControllerProvider = StateNotifierProvider.autoDispose
    .family<VoiceProfileEditorController, VoiceProfileEditorState, SpaceId>((
      ref,
      space,
    ) {
      return VoiceProfileEditorController(
        space: space,
        repository: ref.watch(localVoiceRepositoryProvider),
        assets: ref.watch(voiceAssetRepositoryProvider),
        tts: ref.watch(ttsGatewayProvider(space)),
        audioOutput: ref.watch(audioOutputProvider),
        bus: ref.watch(appDataChangeBusProvider),
      );
    });
final mimoVoiceAuditionControllerProvider = StateNotifierProvider.autoDispose
    .family<MimoVoiceAuditionController, MimoVoiceAuditionState, SpaceId>((
      ref,
      space,
    ) {
      return MimoVoiceAuditionController(
        space: space,
        repository: ref.watch(localVoiceRepositoryProvider),
        assets: ref.watch(voiceAssetRepositoryProvider),
        tts: ref.watch(ttsGatewayProvider(space)),
        audioOutput: ref.watch(audioOutputProvider),
        resolveSnapshot: () async {
          final config = await ref.read(
            cloudChatTtsConfigProvider(space).future,
          );
          return config == null ? null : CloudEngineSnapshot.fromConfig(config);
        },
      );
    });
final conversationRoleRepositoryProvider = Provider<ConversationRoleRepository>(
  (ref) => ConversationRoleRepository(
    ref.watch(appDatabaseProvider),
    bus: ref.watch(appDataChangeBusProvider),
  ),
);
final localAiSnapshotRepairerProvider = Provider<LocalAiSnapshotRepairer>((
  ref,
) {
  return LocalAiSnapshotRepairer(
    voices: ref.watch(localVoiceRepositoryProvider),
    roles: ref.watch(conversationRoleRepositoryProvider),
    fishVoices: ref.watch(fishVoiceRepositoryProvider),
    fishSettings: ref.watch(fishTtsSettingsRepositoryProvider),
  );
});
final conversationRoleMigrationServiceProvider =
    Provider<ConversationRoleMigrationService>((ref) {
      final database = ref.watch(appDatabaseProvider);
      return ConversationRoleMigrationService(
        database: database,
        roles: ref.watch(conversationRoleRepositoryProvider),
      );
    });
final conversationRoleVoiceMigrationServiceProvider =
    Provider<ConversationRoleVoiceMigrationService>((ref) {
      return ConversationRoleVoiceMigrationService(
        database: ref.watch(appDatabaseProvider),
        files: ref.watch(localAiFileStoreProvider),
        onError: (error, stackTrace, source) => ref
            .read(appDiagnosticsProvider)
            .record(error, stackTrace, source: source),
      );
    });
final localAiFileStoreProvider = Provider<LocalAiFileStore>(
  (ref) => LocalAiFileStore.forAppSupport(),
);

final voiceAssetRepositoryProvider = Provider<VoiceAssetRepository>(
  (ref) => VoiceAssetRepository(
    ref.watch(appDatabaseProvider),
    ref.watch(localAiFileStoreProvider),
  ),
);
final audioOutputProvider = Provider<AudioOutput>((ref) {
  final output = JustAudioOutput();
  ref.onDispose(output.dispose);
  return output;
});

final audioPlaybackQueueProvider =
    StateNotifierProvider.autoDispose<AudioPlaybackQueue, AudioPlaybackState>((
      ref,
    ) {
      return AudioPlaybackQueue(ref.watch(audioOutputProvider));
    });

final incrementalPlaybackQueueProvider =
    StateNotifierProvider.autoDispose<
      IncrementalPlaybackQueue,
      AudioPlaybackState
    >((ref) {
      return IncrementalPlaybackQueue(ref.watch(audioOutputProvider));
    });

typedef LocalChatArgs = ({SpaceId space, String sessionId});

final localChatControllerProvider = StateNotifierProvider.autoDispose
    .family<LocalChatController, LocalChatState, LocalChatArgs>((ref, args) {
      return LocalChatController(
        space: args.space,
        sessionId: args.sessionId,
        sessions: ref.watch(localSessionRepositoryProvider),
        llm: ref.watch(llmClientProvider),
        audioService: ref.watch(segmentAudioServiceProvider(args.space)),
        files: ref.watch(localAiFileStoreProvider),
        incrementalPlayback: ref.watch(
          incrementalPlaybackQueueProvider.notifier,
        ),
        playbackQueue: ref.watch(audioPlaybackQueueProvider.notifier),
        summaries: ref.watch(contextSummaryRepositoryProvider),
        summaryService: ref.watch(contextSummaryServiceProvider),
        engines: ref.watch(cloudEngineRegistryProvider),
        captureLlmSnapshot: () =>
            ref.read(cloudLlmSnapshotProvider(args.space).future),
        onTrace: (name, context) => ref
            .read(performanceTrackerProvider)
            .startTrace(name, context: context),
      );
    });
typedef VoiceInputArgs = ({SpaceId space, String? languageCode});

final asrRecipientConsentStoreProvider = Provider<AsrRecipientConsentStore>(
  (ref) => AsrRecipientConsentStore(ref.watch(secureValueStoreProvider)),
);

final voiceInputControllerProvider = StateNotifierProvider.autoDispose
    .family<VoiceInputController, VoiceInputState, VoiceInputArgs>((ref, args) {
      return VoiceInputController(
        space: args.space,
        languageCode: args.languageCode,
        resolver: ActiveCloudAsrSessionResolver(
          space: args.space,
          configs: ref.watch(cloudConfigRepositoryProvider),
          engines: ref.watch(cloudEngineRegistryProvider),
        ),
        recorder: ref.watch(voiceRecorderProvider),
        consentStore: ref.watch(asrRecipientConsentStoreProvider),
        onTrace: (name, context) => ref
            .read(performanceTrackerProvider)
            .startTrace(name, context: context),
      );
    });
final segmentAudioServiceProvider =
    Provider.family<SegmentAudioService, SpaceId>(
      (ref, space) => SegmentAudioService(
        space: space,
        tts: ref.watch(ttsGatewayProvider(space)),
        assets: ref.watch(voiceAssetRepositoryProvider),
        files: ref.watch(localAiFileStoreProvider),
        allowForegroundRetry: false,
      ),
    );
final localSessionRepositoryProvider = Provider<LocalSessionRepository>(
  (ref) => LocalSessionRepository(
    ref.watch(appDatabaseProvider),
    ref.watch(localAiFileStoreProvider),
    ref.watch(voiceAssetRepositoryProvider),
    localDate: ref.watch(learningClockProvider).localDate,
  ),
);

final contextSummaryRepositoryProvider = Provider<ContextSummaryRepository>(
  (ref) => ContextSummaryRepository(ref.watch(appDatabaseProvider)),
);

final contextSummaryServiceProvider = Provider<LocalAiContextSummaryService>(
  (ref) => LocalAiContextSummaryService(
    sessions: ref.watch(localSessionRepositoryProvider),
    summaries: ref.watch(contextSummaryRepositoryProvider),
    llm: ref.watch(llmClientProvider),
    llmForSession: (session) {
      final snapshot = session.llmSnapshot;
      if (snapshot == null) {
        throw StateError('legacy session requires confirmed llm binding');
      }
      return ref.read(cloudEngineRegistryProvider).llm(snapshot);
    },
    onTrace: (event, context) {
      ref
          .read(performanceTrackerProvider)
          .startTrace(event, context: context)
          .finish();
    },
  ),
);

final localAiBootstrapProvider = FutureProvider<LocalRecoveryReport>((
  ref,
) async {
  final database = ref.watch(appDatabaseProvider);
  final files = ref.watch(localAiFileStoreProvider);

  // Migration is best effort: a damaged legacy source must never prevent the
  // already usable guest library from opening.
  try {
    await LegacyLocalSpaceMigration(db: database, files: files).run();
  } catch (error, stackTrace) {
    // Recovery and normal guest reads continue below.
    ref
        .read(appDiagnosticsProvider)
        .record(error, stackTrace, source: 'legacy-space-migration');
  }

  // The legacy MiMo key becomes a provider profile plus a separate voice key.
  // Also best effort: a secure storage failure must not keep local AI closed,
  // and the next start retries the same migration.
  try {
    await LlmProviderMigration(
      db: database,
      repository: ref.watch(llmProviderRepositoryProvider),
      llmKeys: ref.watch(llmProviderKeyStoreProvider),
      voiceKeys: ref.watch(mimoKeyStoreProvider),
      secure: ref.watch(secureValueStoreProvider),
    ).run(ref.watch(spaceIdProvider));
  } catch (error, stackTrace) {
    // Local AI opens without the migrated profile.
    ref
        .read(appDiagnosticsProvider)
        .record(error, stackTrace, source: 'llm-provider-migration');
  }

  // Voice credentials depend on the legacy MiMo migration above. Each slot
  // records its own claim/completion so a retry can never restore a cleared key.
  try {
    await ref
        .read(cloudCredentialStoreProvider)
        .migrateLegacyVoiceCredentials(ref.read(spaceIdProvider));
  } catch (error, stackTrace) {
    ref
        .read(appDiagnosticsProvider)
        .record(error, stackTrace, source: 'cloud-credential-migration');
  }

  final bootstrap = LocalAiBootstrap(
    database: database,
    sessions: ref.watch(localSessionRepositoryProvider),
    files: files,
    migration: ref.watch(conversationRoleMigrationServiceProvider),
    voiceMigration: ref.watch(conversationRoleVoiceMigrationServiceProvider),
    onError: (error, stackTrace, source) => ref
        .read(appDiagnosticsProvider)
        .record(error, stackTrace, source: source),
  );
  try {
    return await bootstrap.run();
  } catch (error, stackTrace) {
    ref
        .read(appDiagnosticsProvider)
        .record(error, stackTrace, source: 'local-ai-bootstrap');
    rethrow;
  }
});

/// Runs Local AI recovery after the learning home has settled.
///
/// Recovery is not required to render the learning home. Deferring it keeps a
/// large local library from competing with the startup aggregate queries. A
/// failed learning read must not strand recovery, so that branch is best effort.
final localAiStartupRecoveryProvider = FutureProvider<LocalRecoveryReport>((
  ref,
) async {
  try {
    // This is a one-shot ordering barrier, not a dependency on every later
    // home refresh.
    await ref.read(learningHomeReadyProvider.future);
  } on Object {
    // Recovery still runs when the learning home cannot load.
  }
  return ref.watch(localAiBootstrapProvider.future);
});

final conversationRoleAuditionServiceProvider =
    Provider.family<ConversationRoleAuditionService, SpaceId>((ref, space) {
      return ConversationRoleAuditionService(llm: ref.watch(llmClientProvider));
    });

final conversationRoleLibraryControllerProvider = StateNotifierProvider
    .autoDispose
    .family<
      ConversationRoleLibraryController,
      ConversationRoleLibraryState,
      SpaceId
    >((ref, space) {
      return ConversationRoleLibraryController(
        space: space,
        roles: ref.watch(conversationRoleRepositoryProvider),
      );
    });

final conversationRoleEditorControllerProvider = StateNotifierProvider
    .autoDispose
    .family<
      ConversationRoleEditorController,
      ConversationRoleEditorState,
      SpaceId
    >((ref, space) {
      return ConversationRoleEditorController(
        space: space,
        repository: ref.watch(conversationRoleRepositoryProvider),
        auditionService: ref.watch(
          conversationRoleAuditionServiceProvider(space),
        ),
      );
    });

/// Local AI always uses the single guest space, regardless of old auth data.
final spaceIdProvider = Provider<SpaceId>((ref) => SpaceId.guest());

final localAiHomeControllerProvider = StateNotifierProvider.autoDispose
    .family<LocalAiHomeController, LocalAiHomeState, SpaceId>((ref, space) {
      return LocalAiHomeController(
        space: space,
        sessions: ref.watch(localSessionRepositoryProvider),
        roles: ref.watch(conversationRoleRepositoryProvider),
        voices: ref.watch(localVoiceRepositoryProvider),
        fishVoices: ref.watch(fishVoiceRepositoryProvider),
        assets: ref.watch(voiceAssetRepositoryProvider),
        learning: ref.watch(libraryRepositoryProvider),
        sceneDesigner: StructuredChatSceneDesigner(
          llm: ref.watch(llmClientProvider),
        ),
        captureLlmSnapshot: () =>
            ref.read(cloudLlmSnapshotProvider(space).future),
        captureTtsSnapshot: () =>
            ref.read(cloudTtsSnapshotProvider(space).future),
        engines: ref.watch(cloudEngineRegistryProvider),
      );
    });
final llmProviderRepositoryProvider = Provider<LlmProviderRepository>(
  (ref) => LlmProviderRepository(ref.watch(appDatabaseProvider)),
);

final llmProviderKeyStoreProvider = Provider<LlmProviderKeyStore>(
  (ref) => LlmProviderKeyStore(ref.watch(secureValueStoreProvider)),
);

enum LlmTextReadiness { loading, ready, missingProfile, missingKey, unreadable }

/// Read-only preflight for text chat; never reads or exposes the key value.
final llmTextReadinessProvider = FutureProvider.autoDispose
    .family<LlmTextReadiness, SpaceId>((ref, space) async {
      final profile = await ref
          .watch(llmProviderRepositoryProvider)
          .activeProfile(space);
      if (profile == null) {
        return LlmTextReadiness.missingProfile;
      }
      try {
        final hasKey = await ref
            .watch(llmProviderKeyStoreProvider)
            .hasKey(space, profile.id);
        return hasKey ? LlmTextReadiness.ready : LlmTextReadiness.missingKey;
      } catch (_) {
        return LlmTextReadiness.unreadable;
      }
    });

/// Text model transport.
///
/// Long streamed replies need a long receive window, and nothing is retried
/// automatically: a retry could duplicate a paid or half-consumed stream. The
/// base URL comes from the active profile, so this client never pins a vendor.
final llmDioProvider = Provider<Dio>((ref) {
  return Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      sendTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(minutes: 10),
      // Custom authentication headers such as x-api-key are not covered by
      // HttpClient's cross-origin redirect stripping rules. Never let a
      // provider redirect carry credentials to another origin.
      followRedirects: false,
    ),
  );
});

final openAiChatCompletionsAdapterProvider = Provider<LlmProtocolAdapter>(
  (ref) => OpenAiChatCompletionsAdapter(ref.watch(llmDioProvider)),
);

final anthropicMessagesAdapterProvider = Provider<LlmProtocolAdapter>(
  (ref) => AnthropicMessagesAdapter(ref.watch(llmDioProvider)),
);

final openAiResponsesAdapterProvider = Provider<LlmProtocolAdapter>(
  (ref) => OpenAiResponsesAdapter(ref.watch(llmDioProvider)),
);

/// One adapter per wire protocol; an unknown protocol is a configuration
/// error instead of a silent fallback to another protocol.
final llmProtocolAdaptersProvider =
    Provider<Map<LlmProtocol, LlmProtocolAdapter>>((ref) {
      return {
        LlmProtocol.openAiChatCompletions: ref.watch(
          openAiChatCompletionsAdapterProvider,
        ),
        LlmProtocol.anthropicMessages: ref.watch(
          anthropicMessagesAdapterProvider,
        ),
        LlmProtocol.openAiResponses: ref.watch(
          openAiResponsesAdapterProvider,
        ),
      };
    });

final cloudEngineRegistryProvider = Provider<CloudEngineRegistry>((ref) {
  return CloudEngineRegistry(
    credentials: ref.watch(cloudCredentialStoreProvider),
    llmAdapters: ref.watch(llmProtocolAdaptersProvider),
    llmDio: ref.watch(llmDioProvider),
    asrDio: ref.watch(cloudVoiceDioProvider),
    ttsDio: ref.watch(cloudVoiceDioProvider),
  );
});

final llmClientProvider = Provider<LlmClient>(
  (ref) => DefaultLlmClient(
    ref.watch(llmProviderRepositoryProvider),
    ref.watch(llmProviderKeyStoreProvider),
    ref.watch(llmProtocolAdaptersProvider),
  ),
);

/// Structured capability projected from the existing text client provider.
///
/// The source provider intentionally remains typed as [LlmClient] so existing
/// text-only overrides keep working. Overrides that do not implement
/// [StructuredLlmClient] fail explicitly here instead of at the call site.
final structuredLlmClientProvider = Provider<StructuredLlmClient>((ref) {
  final client = ref.watch(llmClientProvider);
  if (client is StructuredLlmClient) {
    return client as StructuredLlmClient;
  }
  throw StateError('llmClientProvider does not support structured completions');
});

final llmModelCatalogProvider = Provider<LlmModelCatalog>(
  (ref) => HttpLlmModelCatalog(ref.watch(llmDioProvider)),
);

final llmModelCatalogServiceProvider = Provider<LlmModelCatalogService>(
  (ref) => LlmModelCatalogService(
    catalog: ref.watch(llmModelCatalogProvider),
    keyStore: ref.watch(llmProviderKeyStoreProvider),
    profiles: ref.watch(llmProviderRepositoryProvider),
  ),
);

final cloudTtsConfigsProvider =
    FutureProvider.family<List<CloudProviderConfig>, SpaceId>((
      ref,
      space,
    ) async {
      return ref
          .watch(cloudConfigRepositoryProvider)
          .list(space, AiModality.tts);
    });

final cloudVoiceSettingsControllerProvider = StateNotifierProvider.autoDispose
    .family<
      CloudVoiceSettingsController,
      CloudVoiceSettingsState,
      (SpaceId, AiModality)
    >((ref, args) {
      final (space, modality) = args;
      return CloudVoiceSettingsController(
        repository: ref.watch(cloudConfigRepositoryProvider),
        credentials: ref.watch(cloudCredentialStoreProvider),
        ttsDefaults: ref.watch(ttsUsageDefaultsRepositoryProvider),
        space: space,
        modality: modality,
        onDataChanged: () {
          ref.notifyAppDataChanged();
          ref.invalidate(cloudLlmSnapshotProvider);
          ref.invalidate(cloudChatTtsConfigProvider);
          ref.invalidate(cloudChatTtsSnapshotProvider);
          ref.invalidate(cloudPronunciationTtsSnapshotProvider);
          ref.invalidate(cloudTtsSnapshotProvider);
        },
      );
    });

final llmSettingsControllerProvider = StateNotifierProvider.autoDispose
    .family<LlmSettingsController, LlmSettingsState, SpaceId>((ref, space) {
      return LlmSettingsController(
        repository: ref.watch(llmProviderRepositoryProvider),
        keyStore: ref.watch(llmProviderKeyStoreProvider),
        space: space,
        onDataChanged: () {
          ref.notifyAppDataChanged();
          ref.invalidate(llmTextReadinessProvider);
        },
      );
    });

class ActiveCloudAsrSessionResolver implements VoiceAsrSessionResolver {
  const ActiveCloudAsrSessionResolver({
    required this.space,
    required this.configs,
    required this.engines,
  });

  final SpaceId space;
  final CloudConfigRepository configs;
  final CloudEngineRegistry engines;

  @override
  Future<VoiceAsrSession?> resolve() async {
    final config = await configs.active(space, AiModality.asr);
    if (config == null) {
      return null;
    }
    final snapshot = CloudEngineSnapshot.fromConfig(config);
    return VoiceAsrSession(snapshot: snapshot, engine: engines.asr(snapshot));
  }
}
