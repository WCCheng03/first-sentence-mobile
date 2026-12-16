import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ai/cloud_config_repository.dart';
import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/db/app_database_provider.dart';
import '../../../core/state/app_data_change.dart';
import '../../local_ai/domain/space_id.dart';
import '../../local_ai/application/tts_gateway.dart';
import '../../local_ai/domain/tts_exception.dart';
import '../../local_ai/domain/tts_provider.dart';
import '../../local_ai/domain/local_ai_models.dart';
import '../../local_ai/domain/tts_usage_defaults.dart';
import '../../local_ai/data/tts_usage_defaults_repository.dart';
import '../data/pronunciation_audio_file_store.dart';
import '../data/pronunciation_audio_repository.dart';
import '../domain/pronunciation_audio.dart';
import 'mimo_word_pronouncer.dart';

enum WordPronunciationStatus {
  played,
  missingKey,
  notConfigured,
  failed,
  superseded,
}

class PronunciationSelection {
  const PronunciationSelection({
    required this.context,
    required this.voice,
    required this.voiceId,
    required this.snapshot,
    this.space,
  });

  final TtsExecutionContext context;
  final VoiceSnapshot voice;
  final String voiceId;
  final CloudEngineSnapshot? snapshot;
  final SpaceId? space;
}

typedef PronunciationSelectionResolver =
    Future<PronunciationSelection?> Function(String? languageCode);

class WordPronunciationResult {
  const WordPronunciationResult({required this.status, this.message});

  final WordPronunciationStatus status;
  final String? message;
}

/// Word playback contract for the learning session.
///
/// Implementations must never throw: pronunciation is an enhancement and a
/// missing or broken engine must not interrupt studying.
abstract interface class WordPronouncer {
  Future<WordPronunciationResult> speak(String text, {String? languageCode});

  Future<WordPronunciationResult> regenerate(
    String text, {
    String? languageCode,
  });

  Future<void> stop();

  /// Generates and stores audio for [text] without playing it, so the next
  /// study step can play from cache. Must never throw.
  Future<void> prefetch(String text, {String? languageCode});
}

final pronunciationFileRootProvider = Provider<Directory>((ref) {
  throw UnimplementedError(
    'pronunciationFileRootProvider must be overridden by the app shell',
  );
});

final pronunciationCloudConfigsProvider = Provider<CloudConfigRepository>((
  ref,
) {
  return CloudConfigRepository(ref.watch(appDatabaseProvider));
});

final pronunciationTtsDefaultsProvider = Provider<TtsUsageDefaultsRepository>(
  (ref) => TtsUsageDefaultsRepository(ref.watch(appDatabaseProvider)),
);

final pronunciationSpaceProvider = Provider<SpaceId>((ref) => SpaceId.guest());

Future<PronunciationSelection?> _resolvePronunciationSelection(
  Ref ref,
  SpaceId space,
) async {
  final configs = ref.read(pronunciationCloudConfigsProvider);
  await configs.ensureBuiltIns(space);
  final defaults = await ref.read(pronunciationTtsDefaultsProvider).read(space);
  final adapter = defaults.forUsage(CloudTtsUsage.pronunciation);
  if (adapter == null) {
    return null;
  }
  final config = await configs.find(
    CloudConfigRef(
      space: space,
      modality: AiModality.tts,
      id: CloudBuiltInConfigs.voiceProviderId(adapter),
    ),
  );
  if (config == null) {
    return null;
  }
  final snapshot = CloudEngineSnapshot.fromConfig(config);
  switch (snapshot.adapterType) {
    case CloudAdapterType.mimoTts:
      return PronunciationSelection(
        context: TtsExecutionContext.mimo().copyWith(engineSnapshot: snapshot),
        voice: VoiceSnapshot(
          profileName: '单词发音',
          sourceKind: VoiceSourceKind.presetCopy,
          presetVoiceId: pronunciationVoiceIdFor(null),
          style: pronunciationVoiceStyle,
        ),
        voiceId: pronunciationVoiceIdFor(null),
        snapshot: snapshot,
        space: space,
      );
    case CloudAdapterType.fishTts:
      final referenceId = snapshot.extraParams['defaultVoiceId'];
      if (referenceId is! String || referenceId.trim().isEmpty) {
        throw const TtsException(
          TtsFailureKind.notConfigured,
          message: '当前 Fish Audio 配置尚未选择默认发音音色',
        );
      }
      final normalizedReference = referenceId.trim();
      return PronunciationSelection(
        context: TtsExecutionContext.fish(
          model:
              FishTtsModel.tryParse(snapshot.modelName) ?? FishTtsModel.s3Pro,
          referenceId: normalizedReference,
        ).copyWith(engineSnapshot: snapshot),
        voice: VoiceSnapshot.fishAudioCompatibility(
          normalizedReference,
          profileName: snapshot.displayName,
        ),
        voiceId: normalizedReference,
        snapshot: snapshot,
        space: space,
      );
    case CloudAdapterType.mimoAsr:
    case CloudAdapterType.fishAsr:
    case CloudAdapterType.openAiTranscription:
    case CloudAdapterType.openAiChatCompletions:
    case CloudAdapterType.openAiResponses:
    case CloudAdapterType.anthropicMessages:
      throw const TtsException(
        TtsFailureKind.notConfigured,
        message: '当前默认语音服务不是语音合成服务，请重新选择单词发音服务',
      );
  }
}

final pronunciationTtsProvider = Provider<TtsSynthesizer>((ref) {
  throw UnimplementedError(
    'pronunciationTtsProvider must be overridden by the app shell',
  );
});

final pronunciationAudioFileStoreProvider =
    Provider<PronunciationAudioFileStore>(
      (ref) =>
          PronunciationAudioFileStore(ref.watch(pronunciationFileRootProvider)),
    );

final pronunciationAudioRepositoryProvider =
    Provider<PronunciationAudioRepository>(
      (ref) => PronunciationAudioRepository(
        database: ref.watch(appDatabaseProvider),
        files: ref.watch(pronunciationAudioFileStoreProvider),
      ),
    );

final wordAudioPlayerProvider = Provider<WordAudioPlayer>((ref) {
  final player = JustAudioWordPlayer();
  ref.onDispose(() {
    unawaited(player.dispose());
  });
  return player;
});

/// Default pronunciation TTS selection, resolved once per session and reused
/// for every word in the session.
final pronunciationSelectionProvider = FutureProvider<PronunciationSelection?>((
  ref,
) async {
  final space = ref.watch(pronunciationSpaceProvider);
  ref.watch(appDataRevisionProvider);
  return _resolvePronunciationSelection(ref, space);
});

final wordPronouncerProvider = Provider<WordPronouncer>((ref) {
  final selection = ref.watch(pronunciationSelectionProvider.future);
  return MimoWordPronouncer(
    tts: ref.watch(pronunciationTtsProvider),
    repository: ref.watch(pronunciationAudioRepositoryProvider),
    files: ref.watch(pronunciationAudioFileStoreProvider),
    player: ref.watch(wordAudioPlayerProvider),
    clock: DateTime.now,
    resolveSelection: (languageCode) async {
      final selected = await selection;
      if (selected == null) {
        return null;
      }
      return _withLanguageVoice(selected, languageCode);
    },
    allowForegroundRetry: true,
  );
});

PronunciationSelection? _withLanguageVoice(
  PronunciationSelection selection,
  String? languageCode,
) {
  if (selection.snapshot == null ||
      selection.snapshot!.adapterType != CloudAdapterType.mimoTts) {
    return selection;
  }
  if (selection.voice.presetVoiceId == pronunciationVoiceIdFor(languageCode)) {
    return selection;
  }
  final voiceId = pronunciationVoiceIdFor(languageCode);
  return PronunciationSelection(
    context: selection.context,
    voice: VoiceSnapshot(
      profileName: '单词发音',
      sourceKind: VoiceSourceKind.presetCopy,
      presetVoiceId: voiceId,
      style: pronunciationVoiceStyle,
    ),
    voiceId: voiceId,
    snapshot: selection.snapshot,
    space: selection.space,
  );
}
