import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/state/app_data_change.dart';
import '../../local_ai/application/local_ai_providers.dart';
import '../../local_ai/data/llm_provider_key_store.dart';
import 'config_transfer_cipher.dart';
import 'config_transfer_service.dart';
import 'local_learning_providers.dart';

/// Snapshot API-key envelope service.
final configTransferServiceProvider = Provider<ConfigTransferService>((ref) {
  return ConfigTransferService(
    aiSettings: AiSettingsTransferStore(
      profiles: ref.watch(llmProviderRepositoryProvider),
      llmKeys: ref.watch(llmProviderKeyStoreProvider),
      voiceKeys: ref.watch(mimoKeyStoreProvider),
      fishKeys: ref.watch(fishTtsKeyStoreProvider),
      cloudConfigs: ref.watch(cloudConfigRepositoryProvider),
      cloudCredentials: ref.watch(cloudCredentialStoreProvider),
    ),
    cipher: ConfigTransferCipher(),
  );
});

/// Refreshes cached state after any configuration restore.
final configTransferPostImportRefreshProvider =
    Provider<Future<void> Function()>((ref) {
      return () async {
        ref.notifyAppDataChanged();
        ref.invalidate(localAiBootstrapProvider);
        ref.invalidate(conversationRoleLibraryControllerProvider);
        ref.invalidate(llmSettingsControllerProvider);
        ref.invalidate(llmTextReadinessProvider);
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
      };
    });
