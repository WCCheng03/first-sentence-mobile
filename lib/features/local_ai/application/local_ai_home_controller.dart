import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/ai/cloud_engine_registry.dart';

import '../../local_learning/data/learning_library_repository.dart';
import '../../local_learning/domain/learning_models.dart';
import '../data/conversation_role_repository.dart';
import '../data/fish_voice_repository.dart';
import '../data/local_session_repository.dart';
import '../data/local_voice_repository.dart';
import '../data/voice_asset_repository.dart';
import '../domain/conversation_role.dart';
import '../domain/fish_voice.dart';
import '../domain/llm_provider_models.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import '../domain/structured_chat.dart';
import '../domain/tts_provider.dart';
import 'structured_chat_scene_designer.dart';

/// Values chosen in the structured chat form before session creation.
class StructuredChatDraft {
  const StructuredChatDraft({
    required this.languageCode,
    required this.languageName,
    required this.level,
    required this.topic,
  });

  final String languageCode;
  final String languageName;
  final String level;
  final String topic;
}

/// A recoverable failure while starting a structured chat. The message is
/// user-facing and safe to show on a retry button.
class StructuredChatStartException implements Exception {
  const StructuredChatStartException(this.message);

  final String message;

  @override
  String toString() => message;
}

class LocalAiHomeState {
  const LocalAiHomeState({
    this.loading = true,
    this.designingScene = false,
    this.sessions = const [],
    this.errorMessage,
  });

  final bool loading;

  /// True while the LLM scene designer is running before session creation.
  final bool designingScene;
  final List<LocalSession> sessions;
  final String? errorMessage;

  LocalAiHomeState copyWith({
    bool? loading,
    bool? designingScene,
    List<LocalSession>? sessions,
    String? errorMessage,
  }) {
    return LocalAiHomeState(
      loading: loading ?? this.loading,
      designingScene: designingScene ?? this.designingScene,
      sessions: sessions ?? this.sessions,
      errorMessage: errorMessage,
    );
  }
}

class LocalAiHomeController extends StateNotifier<LocalAiHomeState> {
  LocalAiHomeController({
    required this.space,
    required this._sessions,
    required this._roles,
    required this._voices,
    required this._fishVoices,
    required this._assets,
    this._learning,
    this._sceneDesigner,
    Future<CloudEngineSnapshot?> Function()? captureLlmSnapshot,
    this._captureTtsSnapshot,
    this._engines,
  }) : _captureSnapshot = captureLlmSnapshot,
       super(const LocalAiHomeState());
  static const _levels = {'A1', 'A2', 'B1', 'B2', 'C1'};
  static const _optionMismatch = '选项已更新，请重新选择';
  static const _roleVoiceMismatch = '所选角色或声音已更新，请重新选择';
  static const _fishVoiceMismatch = '所选 Fish 声音已更新，请重新选择';
  static const _missingRole = '请选择一个对话角色';
  static const _missingTextModel = '请先在 AI 服务设置中选择并配置文本模型';
  static const _designFailed = '场景生成失败，请重试';
  static const _createFailed = '创建对话失败，请重试';

  final SpaceId space;
  final LocalSessionRepository _sessions;
  final ConversationRoleRepository _roles;
  final LocalVoiceRepository _voices;
  final FishVoiceRepository _fishVoices;
  final VoiceAssetRepository _assets;
  final LearningLibraryRepository? _learning;
  final StructuredChatSceneDesigner? _sceneDesigner;
  final Future<CloudEngineSnapshot?> Function()? _captureSnapshot;
  final Future<CloudEngineSnapshot?> Function()? _captureTtsSnapshot;
  final CloudEngineRegistry? _engines;

  Future<void> load() async {
    state = state.copyWith(loading: true, errorMessage: null);
    try {
      final sessions = await _sessions.listSessions(space);
      state = state.copyWith(loading: false, sessions: sessions);
    } catch (_) {
      state = state.copyWith(loading: false, errorMessage: '读取本地对话失败，请重试');
    }
  }

  /// Reconciles cached home state after role/session data changed elsewhere.
  ///
  /// Unlike [load], this never enters the full-screen loading state: the AI
  /// home tab stays alive inside an [IndexedStack], so returning from the role
  /// library must not replace the page with a spinner.
  Future<void> refreshFromDataChange() async {
    if (!mounted || state.loading) {
      return;
    }
    try {
      final sessions = await _sessions.listSessions(space);
      if (!mounted) {
        return;
      }
      state = state.copyWith(sessions: sessions, errorMessage: null);
    } catch (_) {
      // Keep the last good state; pull-to-refresh can retry a failed read.
    }
  }

  Future<String> createGeneralChat({
    required TtsExecutionContext ttsContext,
    required String roleId,
    VoiceSelection? voiceSelection,
    String? fishVoiceId,
  }) async {
    final effectiveTtsContext = await _withTtsSnapshot(ttsContext);
    final role = await _resolveRole(roleId);
    final voice = await _resolveVoice(effectiveTtsContext, voiceSelection);
    final fishVoice = await _resolveFishVoice(effectiveTtsContext, fishVoiceId);
    final llmSnapshot = await _captureSnapshot?.call();
    final session = await _sessions.createSession(
      space: space,
      mode: LocalChatMode.general,
      ttsContext: effectiveTtsContext,
      role: role,
      voice: voice,
      fishVoice: fishVoice,
      llmSnapshot: llmSnapshot,
      autoPlay: true,
    );
    await load();
    return session.id;
  }

  /// Creates a structured session only after the draft is re-validated
  /// against the current learning library and the LLM designs a scene. Any
  /// failure leaves zero session rows behind.
  Future<String> createStructuredChat(
    StructuredChatDraft draft, {
    required TtsExecutionContext ttsContext,
    required String roleId,
    VoiceSelection? voiceSelection,
    String? fishVoiceId,
  }) async {
    final learning = _learning;
    if (learning == null) {
      throw ArgumentError(_optionMismatch);
    }
    final languages = await learning.structuredChatLanguages();
    LearningLanguage? language;
    for (final candidate in languages) {
      if (candidate.code == draft.languageCode) {
        language = candidate;
        break;
      }
    }
    if (language == null) {
      throw ArgumentError(_optionMismatch);
    }
    if (!_levels.contains(draft.level)) {
      throw ArgumentError(_optionMismatch);
    }
    final llmSnapshot = await _captureSnapshot?.call();
    final designer = llmSnapshot != null && _engines != null
        ? StructuredChatSceneDesigner(llm: _engines.llm(llmSnapshot))
        : _sceneDesigner;
    if (designer == null) {
      // Production always supplies the designer; tests that skip the scene
      // flow never reach structured creation.
      throw const StructuredChatStartException(_designFailed);
    }
    final effectiveTtsContext = await _withTtsSnapshot(ttsContext);
    final role = await _resolveRole(roleId);
    final voice = await _resolveVoice(effectiveTtsContext, voiceSelection);
    final fishVoice = await _resolveFishVoice(ttsContext, fishVoiceId);
    final topic = draft.topic.trim();
    state = state.copyWith(designingScene: true);
    try {
      StructuredChatScene scene;
      try {
        scene = await designer.design(
          space: space,
          role: role.snapshot,
          languageCode: language.code,
          // Prefer the freshly queried canonical display name over a stale
          // draft value.
          languageName: language.name,
          level: draft.level,
          topic: topic.isEmpty ? null : topic,
        );
      } on LlmException catch (error) {
        // A missing configuration is the only case that names the settings
        // destination. Every other provider failure keeps its own safe,
        // kind-specific copy from llmSafeMessageForKind, so the retry button
        // can say whether the key, the address, the model, the quota or the
        // network is at fault instead of one generic sentence.
        throw StructuredChatStartException(
          error.kind == LlmFailureKind.configuration
              ? _missingTextModel
              : error.safeMessage,
        );
      } on StructuredChatSceneDesignException {
        throw const StructuredChatStartException(_designFailed);
      }
      final session = await _sessions.createSession(
        space: space,
        mode: LocalChatMode.structured,
        ttsContext: effectiveTtsContext,
        role: role,
        voice: voice,
        fishVoice: fishVoice,
        scene: scene,
        languageCode: language.code,
        languageName: language.name,
        level: draft.level,
        topic: topic.isEmpty ? null : topic,
        llmSnapshot: llmSnapshot,
        autoPlay: true,
      );
      state = state.copyWith(designingScene: false);
      await load();
      return session.id;
    } on StructuredChatStartException {
      state = state.copyWith(designingScene: false);
      rethrow;
    } catch (_) {
      state = state.copyWith(designingScene: false);
      throw const StructuredChatStartException(_createFailed);
    }
  }

  Future<ConversationRoleResolution> _resolveRole(String roleId) async {
    final id = roleId.trim();
    if (id.isEmpty) {
      throw ArgumentError.value(roleId, 'roleId', _missingRole);
    }
    final resolution = await _roles.resolveRole(space, id);
    if (resolution == null) {
      throw ArgumentError.value(id, 'roleId', _roleVoiceMismatch);
    }
    return resolution;
  }

  Future<VoiceSnapshot?> _resolveVoice(
    TtsExecutionContext ttsContext,
    VoiceSelection? voiceSelection,
  ) async {
    if (ttsContext.provider == TtsProviderKind.fish) {
      return null;
    }
    final selection = voiceSelection ?? await _voices.getSelection(space);
    try {
      return await _voices.resolveSelection(space, selection);
    } on ArgumentError {
      throw ArgumentError.value(
        selection,
        'voiceSelection',
        _roleVoiceMismatch,
      );
    }
  }

  Future<FishVoice?> _resolveFishVoice(
    TtsExecutionContext ttsContext,
    String? fishVoiceId,
  ) async {
    if (ttsContext.provider != TtsProviderKind.fish) {
      return null;
    }
    final id = fishVoiceId?.trim();
    if (id == null || id.isEmpty) {
      throw ArgumentError(_fishVoiceMismatch);
    }
    final selected = await _fishVoices.getVoice(space, id);
    final referenceId = ttsContext.fishReferenceId?.trim();
    if (selected == null ||
        referenceId == null ||
        selected.referenceId != referenceId) {
      throw ArgumentError(_fishVoiceMismatch);
    }
    return selected;
  }

  Future<void> renameSession(String sessionId, String title) async {
    await _sessions.renameSession(
      space: space,
      sessionId: sessionId,
      title: title,
    );
    await load();
  }

  Future<void> deleteSession(String sessionId) async {
    final deletion = await _sessions.deleteSession(space, sessionId);
    final assetId = deletion.orphanedSampleAssetId;
    if (assetId != null) {
      await _assets.deleteIfUnreferenced(space, assetId);
    }
    await load();
  }

  /// Deletes the selected sessions in one repository operation, then reloads
  /// the cached history once.
  Future<void> deleteSessions(Iterable<String> sessionIds) async {
    await _sessions.deleteSessions(space, sessionIds);
    await load();
  }

  Future<TtsExecutionContext> _withTtsSnapshot(
    TtsExecutionContext context,
  ) async {
    if (context.engineSnapshot != null) {
      return context;
    }
    final capture = _captureTtsSnapshot;
    if (capture == null) {
      return context;
    }
    final snapshot = await capture();
    if (snapshot == null) {
      return context;
    }
    final matches = switch (context.provider) {
      TtsProviderKind.mimo => snapshot.adapterType == CloudAdapterType.mimoTts,
      TtsProviderKind.fish =>
        snapshot.adapterType == CloudAdapterType.fishTts &&
            snapshot.modelName == context.fishModel?.wireId,
    };
    return matches ? context.copyWith(engineSnapshot: snapshot) : context;
  }
}
