import 'dart:async';

import 'package:dio/dio.dart';

import '../../../core/diagnostics/performance_tracker.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/ai/cloud_engine_registry.dart';

import '../data/context_summary_repository.dart';
import '../data/local_ai_file_store.dart';
import '../data/local_session_repository.dart';
import '../data/llm_client.dart';
import '../domain/local_ai_failure_code.dart';
import '../domain/llm_provider_models.dart';
import '../domain/local_ai_context_policy.dart';
import '../domain/local_ai_models.dart';
import '../domain/local_ai_scope_guard.dart';
import '../domain/structured_chat.dart';
import '../domain/local_ai_prompt_builder.dart';
import '../domain/space_id.dart';
import '../domain/tts_exception.dart';
import '../domain/tts_provider.dart';
import 'audio_pipeline.dart';
import 'local_chat_speech_coordinator.dart';
import 'context_summary_service.dart';

const Object _unset = Object();

class LocalChatState {
  const LocalChatState({
    this.session,
    this.messages = const [],
    this.audioByMessage = const {},
    this.loading = true,
    this.loadFailed = false,
    this.loadErrorMessage,
    this.generating = false,
    this.playbackPaused = false,
    this.playbackProgress,
    this.errorCode,
    this.errorMessage,
    this.missingRecordingIds = const {},
    this.unplayableRecordingIds = const {},
    this.retryingAudioMessageIds = const {},
  });

  final LocalSession? session;
  final List<LocalMessage> messages;
  final Map<String, List<LocalAudioSegment>> audioByMessage;
  final bool loading;

  /// True when the conversation itself could not be read. The chat page must
  /// leave the spinner and offer a retry instead of treating this as a failed
  /// reply turn.
  final bool loadFailed;
  final String? loadErrorMessage;
  final bool generating;
  final bool playbackPaused;
  final double? playbackProgress;
  final String? errorCode;
  final String? errorMessage;

  /// Voice messages whose stored recording file could not be found on disk.
  /// The bubble uses this to show a disabled error affordance instead of a
  /// dead play button.
  final Set<String> missingRecordingIds;

  /// Voice messages whose recording file exists but failed to play back
  /// (e.g. a corrupted file). Tracked per message so only that bubble shows
  /// the play-error affordance while other recordings keep working.
  final Set<String> unplayableRecordingIds;

  /// Messages with an in-flight manual TTS operation. Retry and replay share
  /// this marker so they cannot overlap or trigger duplicate provider billing.
  final Set<String> retryingAudioMessageIds;

  LocalChatState copyWith({
    LocalSession? session,
    List<LocalMessage>? messages,
    Map<String, List<LocalAudioSegment>>? audioByMessage,
    bool? loading,
    bool? loadFailed,
    Object? loadErrorMessage = _unset,
    bool? generating,
    bool? playbackPaused,
    double? playbackProgress,
    Object? errorCode = _unset,
    Object? errorMessage = _unset,
    Set<String>? missingRecordingIds,
    Set<String>? unplayableRecordingIds,
    Set<String>? retryingAudioMessageIds,
  }) {
    return LocalChatState(
      session: session ?? this.session,
      messages: messages ?? this.messages,
      audioByMessage: audioByMessage ?? this.audioByMessage,
      loading: loading ?? this.loading,
      loadFailed: loadFailed ?? this.loadFailed,
      loadErrorMessage: identical(loadErrorMessage, _unset)
          ? this.loadErrorMessage
          : loadErrorMessage as String?,
      generating: generating ?? this.generating,
      playbackPaused: playbackPaused ?? this.playbackPaused,
      playbackProgress: playbackProgress ?? this.playbackProgress,
      errorCode: identical(errorCode, _unset)
          ? this.errorCode
          : errorCode as String?,
      errorMessage: identical(errorMessage, _unset)
          ? this.errorMessage
          : errorMessage as String?,
      missingRecordingIds: missingRecordingIds ?? this.missingRecordingIds,
      unplayableRecordingIds:
          unplayableRecordingIds ?? this.unplayableRecordingIds,
      retryingAudioMessageIds:
          retryingAudioMessageIds ?? this.retryingAudioMessageIds,
    );
  }

  /// Whether the user may send new text right now. General sessions and
  /// legacy structured sessions without a scene always compose; structured
  /// scenes additionally require a stored confirmation plus a completed AI
  /// opening when the scene asks the assistant to speak first.
  bool get canCompose {
    final session = this.session;
    if (session == null || loading || generating) {
      return false;
    }
    final scene = session.scene;
    if (scene == null) {
      return true;
    }
    if (session.sceneConfirmedAt == null) {
      return false;
    }
    if (scene.openingParty != StructuredChatOpeningParty.assistant) {
      return true;
    }
    final openingId = session.sceneOpeningMessageId;
    if (openingId == null) {
      return false;
    }
    for (final message in messages) {
      if (message.id == openingId) {
        return message.status == LocalMessageStatus.complete;
      }
    }
    return false;
  }
}

class LocalChatController extends StateNotifier<LocalChatState> {
  LocalChatController({
    required this.space,
    required this.sessionId,
    required this._sessions,
    required this._llm,
    required this._audioService,
    required this._files,
    required this._incrementalPlayback,
    required this._playbackQueue,
    this._summaries,
    this._summaryService,
    this._engines,
    this._captureLlmSnapshot,
    LocalAiPromptBuilder? promptBuilder,
    AsyncTaskLimiter? ttsLimiter,
    this.writeInterval = const Duration(milliseconds: 250),
    this.writeCharacterThreshold = 500,
    this._onTrace,
  }) : _promptBuilder = promptBuilder ?? LocalAiPromptBuilder(),
       _ttsLimiter = ttsLimiter ?? AsyncTaskLimiter(2),
       super(const LocalChatState());

  final SpaceId space;
  final String sessionId;
  final LocalSessionRepository _sessions;
  final LlmClient _llm;
  final SegmentAudioService _audioService;
  final LocalAiFileStore _files;
  final IncrementalPlaybackQueue _incrementalPlayback;
  final AudioPlaybackQueue _playbackQueue;
  final ContextSummaryRepository? _summaries;
  final LocalAiContextSummaryService? _summaryService;
  final CloudEngineRegistry? _engines;
  final Future<CloudEngineSnapshot?> Function()? _captureLlmSnapshot;
  Future<bool> Function(CloudEngineSnapshot snapshot)? _confirmLegacyLlmBinding;
  final LocalAiPromptBuilder _promptBuilder;
  final AsyncTaskLimiter _ttsLimiter;
  final Duration writeInterval;
  final int writeCharacterThreshold;
  final PerformanceTraceStarter? _onTrace;

  CancelToken? _cancelToken;
  int _operation = 0;
  bool _disposed = false;
  bool _loadInFlight = false;

  /// TTS/streaming coordination. It owns the per-reply stream state but never
  /// the operation token: every async step receives this operation number and
  /// re-checks liveness through [_isCurrent] before writing state or the DB.
  late final _speech = LocalChatSpeechCoordinator(
    space: space,
    sessionId: sessionId,
    sessions: _sessions,
    files: _files,
    audioService: _audioService,
    incrementalPlayback: _incrementalPlayback,
    ttsLimiter: _ttsLimiter,
    writeInterval: writeInterval,
    writeCharacterThreshold: writeCharacterThreshold,
    isCurrent: _isCurrent,
    cancelToken: () => _cancelToken,
    session: () => state.session,
    replaceStateAudio: _replaceStateAudio,
    replaceStateMessage: _replaceStateMessage,
    applySession: (updated) => state = state.copyWith(session: updated),
  );

  Future<void> load() async {
    if (_disposed || _loadInFlight) {
      return;
    }
    _loadInFlight = true;
    final trace = _onTrace?.call('chatLoad', const {});
    state = state.copyWith(
      loading: true,
      loadFailed: false,
      loadErrorMessage: null,
    );
    try {
      final session = await _sessions.getSession(space, sessionId);
      if (_disposed) {
        trace?.cancel();
        return;
      }
      if (session == null) {
        trace?.finish(context: {'messageCountBucket': bucketQuantity(0)});
        state = state.copyWith(
          loading: false,
          errorCode: LocalAiFailureCode.sessionNotFound.name,
          errorMessage: '会话不存在或不属于当前空间',
        );
        return;
      }
      final messages = await _sessions.listMessages(space, sessionId);
      if (_disposed) {
        trace?.cancel();
        return;
      }
      final audioByMessage = await _sessions.listAudioSegmentsByMessage(
        space,
        messages.map((message) => message.id),
      );
      if (_disposed) {
        trace?.cancel();
        return;
      }
      final missingRecordings = <String>{};
      await Future.wait([
        for (final message in messages)
          if (message.inputMode == LocalMessageInputMode.voice)
            () async {
              final segments =
                  audioByMessage[message.id] ?? const <LocalAudioSegment>[];
              if (await _recordingFileMissingSafely(segments)) {
                missingRecordings.add(message.id);
              }
            }(),
      ]);
      if (_disposed) {
        trace?.cancel();
        return;
      }
      state = state.copyWith(
        session: session,
        messages: messages,
        audioByMessage: audioByMessage,
        missingRecordingIds: missingRecordings,
        loading: false,
        loadFailed: false,
        loadErrorMessage: null,
        errorCode: null,
        errorMessage: null,
      );
      trace?.finish(
        context: {'messageCountBucket': bucketQuantity(messages.length)},
      );
    } catch (_) {
      if (_disposed) {
        return;
      }
      // Loading is a local read, but it can still fail on a malformed legacy
      // row, a locked database or an unavailable files directory. Surface a
      // retryable page state instead of leaving the spinner running forever.
      state = state.copyWith(
        loading: false,
        loadFailed: true,
        loadErrorMessage: '对话加载失败，请重试',
        errorCode: null,
        errorMessage: null,
      );
      trace?.cancel();
    } finally {
      _loadInFlight = false;
    }
  }

  Future<void> send(String text) => _send(text, appendUser: true);

  Future<void> _send(String rawText, {required bool appendUser}) async {
    if (_disposed ||
        state.generating ||
        state.loading ||
        state.session == null) {
      return;
    }
    final text = rawText.trim();
    if (text.isEmpty || (!appendUser && state.messages.isEmpty)) {
      state = state.copyWith(
        errorCode: LocalAiFailureCode.emptyMessage.name,
        errorMessage: '请输入内容',
      );
      return;
    }
    if (text.length > LocalAiContextPolicy.maxCurrentInputChars) {
      state = state.copyWith(
        errorCode: LocalAiFailureCode.inputTooLong.name,
        errorMessage:
            '一次最多输入 '
            '${LocalAiContextPolicy.maxCurrentInputChars} 个字符，请缩短后再发送。',
      );
      return;
    }

    if (!state.canCompose) {
      return;
    }

    final trace = _onTrace?.call('chatSend', const {});
    final refusal = LocalAiScopeGuard.refusalFor(text);
    if (refusal != null) {
      try {
        await _sendScopeRefusal(text, refusal, appendUser: appendUser);
        trace?.finish();
      } on Object {
        trace?.cancel();
        rethrow;
      }
      return;
    }

    final operation = ++_operation;
    _resetStreamState();
    _cancelToken = CancelToken();
    state = state.copyWith(
      generating: true,
      errorCode: null,
      errorMessage: null,
    );

    try {
      LocalMessage? currentUser;
      if (appendUser) {
        currentUser = await _sessions.appendUserMessage(space, sessionId, text);
        _appendStateMessage(currentUser);
      } else {
        for (final message in state.messages.reversed) {
          if (message.role == 'user') {
            currentUser = message;
            break;
          }
        }
      }
      if (currentUser == null || !_isCurrent(operation)) {
        return;
      }
      await _startAssistantReply(
        userMessage: currentUser,
        operation: operation,
      );
    } on LlmException catch (error) {
      trace?.cancel();
      if (_isCurrent(operation)) {
        await _handleFailure(
          LocalAiFailureCode.fromLlmFailureKind(error.kind).name,
          _llmFailureMessage(error),
        );
      }
    } catch (error) {
      trace?.cancel();
      if (_isCurrent(operation)) {
        await _handleFailure(LocalAiFailureCode.unknown.name, '生成失败，请稍后重试');
      }
    } finally {
      if (operation == _operation) {
        _cancelToken = null;
        state = state.copyWith(generating: false);
      }
      trace?.finish(
        context: {'messageCountBucket': bucketQuantity(state.messages.length)},
      );
    }
  }

  /// Sends one user voice turn: the transcript plus original recording are
  /// persisted by the repository, then the same assistant streaming/TTS
  /// pipeline used by text messages runs exactly once.
  Future<void> sendVoice({
    required String transcript,
    required Uint8List audioBytes,
    required String mimeType,
    required int duration,
  }) async {
    if (_disposed ||
        state.generating ||
        state.loading ||
        state.session == null) {
      return;
    }
    final text = transcript.trim();
    if (text.isEmpty) {
      state = state.copyWith(
        errorCode: LocalAiFailureCode.emptyMessage.name,
        errorMessage: '请输入内容',
      );
      return;
    }
    if (text.length > LocalAiContextPolicy.maxCurrentInputChars) {
      state = state.copyWith(
        errorCode: LocalAiFailureCode.inputTooLong.name,
        errorMessage:
            '一次最多输入 '
            '${LocalAiContextPolicy.maxCurrentInputChars} 个字符，请缩短后再发送。',
      );
      return;
    }
    if (!state.canCompose) {
      return;
    }
    final trace = _onTrace?.call('chatSend', const {});
    final refusal = LocalAiScopeGuard.refusalFor(text);

    final operation = ++_operation;
    _resetStreamState();
    _cancelToken = CancelToken();
    state = state.copyWith(
      generating: true,
      errorCode: null,
      errorMessage: null,
    );
    try {
      LocalMessage user;
      try {
        user = await _sessions.appendVoiceUserMessage(
          space: space,
          sessionId: sessionId,
          transcript: text,
          audioBytes: audioBytes,
          mimeType: mimeType,
          duration: duration,
        );
      } catch (_) {
        // The persistence failure must not leave the turn "generating":
        // returning through the finally below restores composing so the
        // user can retry immediately.
        trace?.cancel();
        if (_isCurrent(operation)) {
          state = state.copyWith(
            errorCode: LocalAiFailureCode.voiceSaveFailed.name,
            errorMessage: '语音保存失败，请重试',
          );
        }
        return;
      }
      _appendStateMessage(user);
      if (!_isCurrent(operation)) {
        return;
      }
      if (refusal != null) {
        await _completeScopeRefusal(refusal, operation: operation);
        return;
      }
      await _startAssistantReply(userMessage: user, operation: operation);
    } on LlmException catch (error) {
      trace?.cancel();
      if (_isCurrent(operation)) {
        await _handleFailure(
          LocalAiFailureCode.fromLlmFailureKind(error.kind).name,
          _llmFailureMessage(error),
        );
      }
    } catch (error) {
      trace?.cancel();
      if (_isCurrent(operation)) {
        await _handleFailure(LocalAiFailureCode.unknown.name, '生成失败，请稍后重试');
      }
    } finally {
      if (operation == _operation) {
        _cancelToken = null;
        state = state.copyWith(generating: false);
      }
      trace?.finish(
        context: {'messageCountBucket': bucketQuantity(state.messages.length)},
      );
    }
  }

  /// Shared assistant reply pipeline used by text and voice sends: loads
  /// context, opens one assistant row, then streams the reply with TTS.
  Future<void> _startAssistantReply({
    required LocalMessage userMessage,
    required int operation,
  }) async {
    final session = state.session!;
    final summary = await _summaries?.get(space, sessionId);
    final recent = await _sessions.loadContext(
      space,
      sessionId,
      excludeMessageId: userMessage.id,
    );
    final assistant = await _sessions.startAssistantMessage(space, sessionId);
    final prompt = _promptBuilder.build(
      session: session,
      recent: recent,
      currentUserText: userMessage.text,
      summary: summary,
    );
    await _completeIntoAssistant(
      session: session,
      prompt: prompt,
      assistant: assistant,
      operation: operation,
    );
  }

  /// Plays or stops the original user recording of a voice bubble. Only
  /// `audioKind=recording` rows are considered, so this never synthesizes
  /// user audio with TTS and assistant replay stays untouched.
  Future<void> toggleUserRecording(String messageId) async {
    if (_disposed || state.session == null) {
      return;
    }
    final current = _playbackQueue.state;
    if (current.playing && current.messageId == messageId) {
      if (current.paused) {
        await _playbackQueue.resume();
        if (!_disposed) {
          state = state.copyWith(playbackPaused: false);
        }
      } else {
        await _playbackQueue.stop();
      }
      return;
    }
    // Starting a user replay always stops the other playback source first.
    await _incrementalPlayback.stop();
    await _playbackQueue.stop();
    final segments = await _sessions.listAudioSegments(space, messageId);
    final recording = segments
        .where((segment) => segment.kind == LocalAudioKind.recording)
        .firstOrNull;
    final file = recording?.relativePath == null
        ? null
        : await _files.resolveRelative(recording!.relativePath!);
    if (file == null) {
      // Missing recordings keep the bubble text/duration and surface a
      // non-fatal error instead of touching TTS.
      _setMissingRecording(messageId);
      return;
    }
    if (_disposed) {
      return;
    }
    state = state.copyWith(
      playbackPaused: false,
      errorCode: null,
      errorMessage: null,
    );
    Object? playbackFailure;
    await _playbackQueue.playInOrder([
      PlayableAudio(
        messageId: messageId,
        segmentSeq: recording!.seq,
        path: file.path,
        playbackRate: 1.0,
      ),
    ], onSegmentError: (audio, error) => playbackFailure = error);
    if (playbackFailure != null && !_disposed) {
      // A corrupted-but-existing recording must become visibly unplayable
      // for exactly this bubble instead of silently doing nothing.
      _setUnplayableRecording(messageId);
    }
  }

  /// Adds one message to the missing-recording set. `messages` is untouched,
  /// so the list identity stays stable while the single bubble updates.
  void _setMissingRecording(String messageId) {
    final missing = Set<String>.of(state.missingRecordingIds)..add(messageId);
    state = state.copyWith(
      missingRecordingIds: missing,
      errorCode: LocalAiFailureCode.recordingMissing.name,
      errorMessage: '录音文件不存在，无法播放',
    );
  }

  /// Adds one message to the unplayable-recording set without replacing the
  /// immutable message list.
  void _setUnplayableRecording(String messageId) {
    final unplayable = Set<String>.of(state.unplayableRecordingIds)
      ..add(messageId);
    state = state.copyWith(
      unplayableRecordingIds: unplayable,
      errorCode: LocalAiFailureCode.recordingUnplayable.name,
      errorMessage: '录音文件已损坏，无法播放',
    );
  }

  void setLegacyLlmConfirmationHandler(
    Future<bool> Function(CloudEngineSnapshot snapshot) handler,
  ) {
    _confirmLegacyLlmBinding = handler;
  }

  @visibleForTesting
  void debugMarkRecordingMissing(String messageId) =>
      _setMissingRecording(messageId);

  @visibleForTesting
  void debugMarkRecordingUnplayable(String messageId) =>
      _setUnplayableRecording(messageId);

  /// True when a voice message has no resolvable recording file on disk.
  Future<bool> _recordingFileMissing(List<LocalAudioSegment> segments) async {
    final recording = segments
        .where((segment) => segment.kind == LocalAudioKind.recording)
        .firstOrNull;
    if (recording == null || recording.relativePath == null) {
      return true;
    }
    return await _files.resolveRelative(recording.relativePath!) == null;
  }

  /// A missing or unreadable recording only affects that voice bubble. It must
  /// never prevent the rest of the conversation from opening.
  Future<bool> _recordingFileMissingSafely(
    List<LocalAudioSegment> segments,
  ) async {
    try {
      return await _recordingFileMissing(segments);
    } catch (_) {
      return true;
    }
  }

  Future<LocalSession?> _ensureBoundLlm(LocalSession session) async {
    if (session.llmSnapshot != null) {
      return session;
    }
    final capture = _captureLlmSnapshot;
    if (capture == null) {
      return session;
    }
    final confirm = _confirmLegacyLlmBinding;
    if (confirm == null) {
      return null;
    }
    final captured = await capture();
    if (captured == null) {
      return session;
    }
    if (!await confirm(captured)) {
      return null;
    }
    await _sessions.bindLlmIfAbsent(space, session.id, captured);
    return await _sessions.getSession(space, session.id) ?? session;
  }

  LlmClient _llmFor(LocalSession session) {
    final snapshot = session.llmSnapshot;
    final engines = _engines;
    return snapshot != null && engines != null ? engines.llm(snapshot) : _llm;
  }

  void _resetStreamState() {
    _speech.reset();
  }

  /// Requests one complete reply, then hands that reply to the bubble and
  /// speech pipeline. Shared by regular replies and the assistant-only opening.
  Future<void> _completeIntoAssistant({
    required LocalSession session,
    required List<LlmMessage> prompt,
    required LocalMessage assistant,
    required int operation,
  }) async {
    final boundSession = await _ensureBoundLlm(session);
    if (boundSession == null) {
      if (operation == _operation) {
        state = state.copyWith(
          generating: false,
          errorCode: LocalAiFailureCode.configuration.name,
          errorMessage: '请先确认当前文本模型后再继续此会话',
        );
      }
      return;
    }
    _speech.beginMessage(
      assistantId: assistant.id,
      coalesceSpeech:
          session.ttsContext.provider == TtsProviderKind.mimo &&
          session.voiceSnapshot.sourceKind == VoiceSourceKind.design,
    );
    final alreadyListed = state.messages.any(
      (message) => message.id == assistant.id,
    );
    if (!alreadyListed) {
      _appendStateMessage(assistant);
    }
    await _incrementalPlayback.beginMessage(assistant.id);
    final reply = await _llmFor(
      boundSession,
    ).completeReply(space: space, messages: prompt, cancelToken: _cancelToken);

    try {
      await _speech.appendReply(reply, operation);
      if (!_isCurrent(operation)) {
        return;
      }
      _speech.trimCurrentText();
      if (_speech.coalesceSpeech) {
        await _speech.scheduleCoalescedSpeech(operation);
      }
      await _speech.persistStreaming(force: true);
      await _speech.waitForSpeech();
      if (!_isCurrent(operation)) {
        return;
      }
      _speech.revealAllText();
      await _sessions.updateAssistantMessage(
        space: space,
        messageId: assistant.id,
        text: _speech.currentText,
        status: LocalMessageStatus.complete,
      );
      _replaceStateMessage(assistant.id, status: LocalMessageStatus.complete);
      state = state.copyWith(generating: false);
      await _incrementalPlayback.markSynthesisComplete(assistant.id);
      final summaryService = _summaryService;
      if (summaryService != null) {
        unawaited(
          summaryService.maybeSummarize(space: space, session: session),
        );
      }
    } on LlmException catch (error) {
      if (_isCurrent(operation)) {
        await _handleFailure(
          LocalAiFailureCode.fromLlmFailureKind(error.kind).name,
          _llmFailureMessage(error),
        );
      }
    } catch (error) {
      if (_isCurrent(operation)) {
        await _handleFailure(LocalAiFailureCode.unknown.name, '生成失败，请稍后重试');
      }
    } finally {
      if (operation == _operation) {
        _cancelToken = null;
        state = state.copyWith(generating: false);
      }
    }
  }

  /// Confirms the session's structured scene and, when the scene asks the
  /// assistant to open, generates the single opening message. Idempotent:
  /// an already-confirmed scene or an in-flight confirmation never triggers
  /// a second LLM call, and user-first scenes enable composing without any
  /// assistant message.
  Future<void> confirmSceneAndStart() async {
    if (_disposed ||
        state.generating ||
        state.loading ||
        state.session == null) {
      return;
    }
    final session = state.session!;
    final scene = session.scene;
    if (scene == null || session.sceneConfirmedAt != null) {
      return;
    }
    final operation = ++_operation;
    _resetStreamState();
    _cancelToken = CancelToken();
    state = state.copyWith(
      generating: true,
      errorCode: null,
      errorMessage: null,
    );
    try {
      await _sessions.confirmScene(
        space: space,
        sessionId: sessionId,
        confirmedAt: DateTime.now().toUtc(),
      );
      if (!_isCurrent(operation)) {
        return;
      }
      final reloaded = await _sessions.getSession(space, sessionId);
      if (!_isCurrent(operation) ||
          reloaded == null ||
          reloaded.sceneConfirmedAt == null) {
        return;
      }
      state = state.copyWith(session: reloaded);
      if (reloaded.scene!.openingParty !=
          StructuredChatOpeningParty.assistant) {
        return;
      }
      await _runAssistantOpening(operation: operation);
    } on LlmException catch (error) {
      if (_isCurrent(operation)) {
        await _handleFailure(
          LocalAiFailureCode.fromLlmFailureKind(error.kind).name,
          _llmFailureMessage(error),
        );
      }
    } catch (error) {
      if (_isCurrent(operation)) {
        await _handleFailure(LocalAiFailureCode.unknown.name, '生成失败，请稍后重试');
      }
    } finally {
      if (operation == _operation) {
        _cancelToken = null;
        state = state.copyWith(generating: false);
      }
    }
  }

  /// Retries the assistant-only opening of a confirmed scene. Reuses the
  /// in-progress or interrupted opening message instead of appending a
  /// second one; a no-op when the opening is already complete.
  Future<void> retryAssistantOpening() async {
    if (_disposed ||
        state.generating ||
        state.loading ||
        state.session == null) {
      return;
    }
    final session = state.session!;
    final scene = session.scene;
    if (scene == null ||
        session.sceneConfirmedAt == null ||
        scene.openingParty != StructuredChatOpeningParty.assistant) {
      return;
    }
    final openingId = session.sceneOpeningMessageId;
    if (openingId != null) {
      for (final message in state.messages) {
        if (message.id == openingId) {
          // A live streaming opening belongs to another controller and a
          // complete opening needs no retry; only interrupted or failed
          // rows may be taken over.
          if (message.status == LocalMessageStatus.complete ||
              message.status == LocalMessageStatus.streaming) {
            return;
          }
          break;
        }
      }
    }
    final operation = ++_operation;
    _resetStreamState();
    _cancelToken = CancelToken();
    state = state.copyWith(
      generating: true,
      errorCode: null,
      errorMessage: null,
    );
    try {
      await _runAssistantOpening(operation: operation);
    } on LlmException catch (error) {
      if (_isCurrent(operation)) {
        await _handleFailure(
          LocalAiFailureCode.fromLlmFailureKind(error.kind).name,
          _llmFailureMessage(error),
        );
      }
    } catch (error) {
      if (_isCurrent(operation)) {
        await _handleFailure(LocalAiFailureCode.unknown.name, '生成失败，请稍后重试');
      }
    } finally {
      if (operation == _operation) {
        _cancelToken = null;
        state = state.copyWith(generating: false);
      }
    }
  }

  Future<void> _runAssistantOpening({required int operation}) async {
    final session = state.session;
    final scene = session?.scene;
    if (!_isCurrent(operation) ||
        session == null ||
        scene == null ||
        session.sceneConfirmedAt == null) {
      return;
    }
    if (session.sceneOpeningMessageId != null) {
      // Refresh against the store so an opening completed by another
      // controller is honored instead of being generated again.
      final stored = await _sessions.listMessages(space, sessionId);
      if (!_isCurrent(operation)) {
        return;
      }
      state = state.copyWith(messages: stored);
    }
    final claimedId = session.sceneOpeningMessageId;
    LocalMessage? existing;
    if (claimedId != null) {
      for (final message in state.messages) {
        if (message.id == claimedId) {
          existing = message;
          break;
        }
      }
      if (existing != null &&
          (existing.status == LocalMessageStatus.complete ||
              existing.status == LocalMessageStatus.streaming)) {
        // Complete openings need no retry; a live streaming opening belongs
        // to another controller and must never be taken over.
        return;
      }
    }
    final summary = await _summaries?.get(space, sessionId);
    if (!_isCurrent(operation)) {
      return;
    }
    final prompt = _promptBuilder.buildOpening(
      session: session,
      summary: summary,
    );
    LocalMessage assistant;
    if (existing != null) {
      // Reuse the claimed opening row; never append a second opening.
      _removeStateMessage(existing.id);
      // The row is regenerated in place, so its previous attempt must not
      // leave any audio behind that the new text could replay.
      await _sessions.deleteMessageAudio(space: space, messageId: existing.id);
      if (!_isCurrent(operation)) {
        // The user stopped or the screen was disposed while the audio cleanup
        // was awaited; never append or stream with a stale operation.
        return;
      }
      assistant = LocalMessage(
        id: existing.id,
        sessionId: existing.sessionId,
        spaceId: existing.spaceId,
        seq: existing.seq,
        role: 'assistant',
        text: '',
        status: LocalMessageStatus.streaming,
        createdAt: existing.createdAt,
        updatedAt: DateTime.now().toUtc(),
      );
      _appendStateMessage(assistant);
    } else {
      final LocalMessage created;
      try {
        created = await _sessions.claimAssistantOpening(
          space: space,
          sessionId: sessionId,
        );
      } on StateError {
        // Another writer claimed the opening while this one prepared it.
        // Adopt the stored state instead of streaming a second opening.
        final reloadedSession = await _sessions.getSession(space, sessionId);
        final stored = await _sessions.listMessages(space, sessionId);
        if (_isCurrent(operation) && reloadedSession != null) {
          state = state.copyWith(session: reloadedSession, messages: stored);
        }
        return;
      }
      if (!_isCurrent(operation)) {
        return;
      }
      assistant = created;
      _appendStateMessage(created);
      final reloaded = await _sessions.getSession(space, sessionId);
      if (reloaded != null && _isCurrent(operation)) {
        state = state.copyWith(session: reloaded);
      }
    }
    await _completeIntoAssistant(
      session: session,
      prompt: prompt,
      assistant: assistant,
      operation: operation,
    );
  }

  /// Finishes a scope-refusal turn after the user message is already
  /// persisted: writes the refusal text as one complete assistant row.
  Future<void> _completeScopeRefusal(
    String refusal, {
    required int operation,
  }) async {
    if (!_isCurrent(operation)) {
      return;
    }
    final assistant = await _sessions.startAssistantMessage(space, sessionId);
    _appendStateMessage(assistant);
    await _sessions.updateAssistantMessage(
      space: space,
      messageId: assistant.id,
      text: refusal,
      status: LocalMessageStatus.complete,
    );
    _replaceStateMessage(
      assistant.id,
      text: refusal,
      status: LocalMessageStatus.complete,
    );
  }

  Future<void> _sendScopeRefusal(
    String text,
    String refusal, {
    required bool appendUser,
  }) async {
    if (_disposed) {
      return;
    }
    final operation = ++_operation;
    state = state.copyWith(
      generating: true,
      errorCode: null,
      errorMessage: null,
    );
    try {
      if (appendUser) {
        final user = await _sessions.appendUserMessage(space, sessionId, text);
        _appendStateMessage(user);
      }
      if (!_isCurrent(operation)) {
        return;
      }
      await _completeScopeRefusal(refusal, operation: operation);
    } catch (_) {
      if (_isCurrent(operation)) {
        state = state.copyWith(
          errorCode: LocalAiFailureCode.scopeGuardFailure.name,
          errorMessage: '生成失败，请稍后重试',
        );
      }
    } finally {
      if (_isCurrent(operation)) {
        state = state.copyWith(generating: false);
      }
    }
  }

  /// User-facing text for a text-model failure. A missing configuration is
  /// the only case that names the settings destination; every other provider
  /// failure keeps its own kind-specific copy from
  /// [llmSafeMessageForKind], so an auth, address, model, rate-limit,
  /// server, network or parsing problem stays recognizable inside the chat.
  String _llmFailureMessage(LlmException error) =>
      error.kind == LlmFailureKind.configuration
      ? '请到「更多 > AI 服务设置」选择并配置文本模型'
      : error.safeMessage;

  Future<void> _handleFailure(String code, String message) async {
    await _speech.waitForSpeech();
    _speech.appendPendingText();
    _speech.trimCurrentText();
    final messageId = _speech.assistantMessageId;
    if (messageId != null) {
      if (_speech.currentText.trim().isEmpty) {
        await _sessions.deleteEmptyAssistantMessage(space, messageId);
        _removeStateMessage(messageId);
      } else {
        _speech.revealAllText();
        await _speech.persistStreaming(force: true);
        await _sessions.updateAssistantMessage(
          space: space,
          messageId: messageId,
          text: _speech.currentText,
          status: LocalMessageStatus.interrupted,
          errorCode: code,
          errorMessage: message,
        );
        _replaceStateMessage(
          messageId,
          text: _speech.currentText,
          status: LocalMessageStatus.interrupted,
          errorCode: code,
          errorMessage: message,
        );
      }
    }
    await _incrementalPlayback.stop();
    state = state.copyWith(
      generating: false,
      errorCode: code,
      errorMessage: message,
    );
  }

  Future<void> stopGeneration() async {
    if (_disposed || !state.generating) {
      return;
    }
    _operation++;
    _cancelToken?.cancel('stopped');
    await _incrementalPlayback.stop();
    await _playbackQueue.stop();
    _speech.appendPendingText();
    _speech.trimCurrentText();
    final messageId = _speech.assistantMessageId;
    if (messageId != null) {
      if (_speech.currentText.trim().isEmpty) {
        await _sessions.deleteEmptyAssistantMessage(space, messageId);
        _removeStateMessage(messageId);
      } else {
        _speech.revealAllText();
        await _speech.persistStreaming(force: true);
        await _sessions.updateAssistantMessage(
          space: space,
          messageId: messageId,
          text: _speech.currentText,
          status: LocalMessageStatus.interrupted,
        );
        _replaceStateMessage(
          messageId,
          text: _speech.currentText,
          status: LocalMessageStatus.interrupted,
        );
      }
    }
    state = state.copyWith(generating: false);
  }

  Future<void> retryLastResponse() async {
    LocalMessage? user;
    LocalMessage? assistant;
    for (final message in state.messages.reversed) {
      if (assistant == null && message.role == 'assistant') {
        assistant = message;
      } else if (message.role == 'user') {
        user = message;
        break;
      }
    }
    if (user == null) {
      return;
    }
    if (assistant != null) {
      await _sessions.deleteMessage(space, assistant.id);
      _removeStateMessage(assistant.id);
    }
    await _send(user.text, appendUser: false);
  }

  Future<void> replayMessage(String messageId) async {
    if (_disposed ||
        state.session == null ||
        state.generating ||
        state.retryingAudioMessageIds.contains(messageId)) {
      return;
    }
    _markAudioRetryBusy(messageId);
    try {
      await _incrementalPlayback.stop();
      var segments = await _sessions.listAudioSegments(space, messageId);
      for (final segment in segments) {
        if (segment.kind == LocalAudioKind.recording) {
          // User recordings are replayed through toggleUserRecording only;
          // generic replay must never re-voice them with TTS.
          continue;
        }
        if (segment.status != LocalAudioStatus.ready ||
            segment.relativePath == null) {
          await _synthesizeExisting(segment);
        }
      }
      segments = await _sessions.listAudioSegments(space, messageId);
      final playable = <PlayableAudio>[];
      for (final segment in segments) {
        if (segment.kind == LocalAudioKind.recording) {
          continue;
        }
        if (segment.status != LocalAudioStatus.ready ||
            segment.relativePath == null) {
          continue;
        }
        final file = await _files.resolveRelative(segment.relativePath!);
        if (file == null) {
          continue;
        }
        playable.add(
          PlayableAudio(
            messageId: messageId,
            segmentSeq: segment.seq,
            path: file.path,
            playbackRate: state.session!.voiceSnapshot.style.playbackRate,
          ),
        );
      }
      await _playbackQueue.playInOrder(playable);
    } finally {
      _clearAudioRetryBusy(messageId);
    }
  }

  Future<void> retryFailedAudio(String messageId, int seq) async {
    if (_disposed ||
        state.generating ||
        state.session == null ||
        state.retryingAudioMessageIds.contains(messageId)) {
      return;
    }
    _markAudioRetryBusy(messageId);
    try {
      final segments = await _sessions.listAudioSegments(space, messageId);
      final segment = segments.where((item) => item.seq == seq).firstOrNull;
      if (segment == null) {
        return;
      }
      await _synthesizeExisting(segment);
    } finally {
      _clearAudioRetryBusy(messageId);
    }
  }

  void _markAudioRetryBusy(String messageId) {
    state = state.copyWith(
      retryingAudioMessageIds: {...state.retryingAudioMessageIds, messageId},
    );
  }

  void _clearAudioRetryBusy(String messageId) {
    if (_disposed || !state.retryingAudioMessageIds.contains(messageId)) {
      return;
    }
    state = state.copyWith(
      retryingAudioMessageIds: {...state.retryingAudioMessageIds}
        ..remove(messageId),
    );
  }

  Future<void> _synthesizeExisting(LocalAudioSegment segment) async {
    final session = state.session;
    if (!_ownsAudioSynthesis(segment) || session == null) {
      return;
    }
    final synthesizing = await _sessions.updateAudioSegment(
      space: space,
      segmentId: segment.id,
      status: LocalAudioStatus.synthesizing,
    );
    if (synthesizing == null) {
      return;
    }
    if (!_ownsAudioSynthesis(segment)) {
      await _restoreAbortedAudioSynthesis(segment);
      return;
    }
    _replaceStateAudio(synthesizing);
    try {
      final path = await _audioService.synthesizeAndStore(
        context: session.ttsContext,
        voice: session.voiceSnapshot,
        sessionId: sessionId,
        messageId: segment.messageId,
        seq: segment.seq,
        text: segment.text,
      );
      final ready = await _sessions.updateAudioSegment(
        space: space,
        segmentId: segment.id,
        status: LocalAudioStatus.ready,
        relativePath: path,
      );
      if (ready != null) {
        _replaceStateAudio(ready);
      }
    } on TtsException catch (error) {
      await _speech.markAudioFailed(
        segment,
        LocalAiFailureCode.fromTtsFailureKind(error.kind).name,
        error.message,
      );
    } catch (_) {
      await _speech.markAudioFailed(
        segment,
        LocalAiFailureCode.unknown.name,
        '音频生成失败，可稍后重试',
      );
    }
  }

  bool _ownsAudioSynthesis(LocalAudioSegment segment) {
    return !_disposed &&
        !state.generating &&
        state.session != null &&
        state.retryingAudioMessageIds.contains(segment.messageId);
  }

  Future<void> _restoreAbortedAudioSynthesis(LocalAudioSegment segment) async {
    final status = segment.status == LocalAudioStatus.pending
        ? LocalAudioStatus.pending
        : LocalAudioStatus.failed;
    final restored = await _sessions.updateAudioSegment(
      space: space,
      segmentId: segment.id,
      status: status,
      errorCode: status == LocalAudioStatus.failed
          ? segment.errorCode ?? LocalAiFailureCode.cancelled.name
          : null,
      errorMessage: status == LocalAudioStatus.failed
          ? segment.errorMessage ?? '音频生成已取消，可稍后重试'
          : null,
    );
    if (!_disposed && restored != null) {
      _replaceStateAudio(restored);
    }
  }

  Future<void> pausePlayback() async {
    if (_disposed) {
      return;
    }
    await _incrementalPlayback.pause();
    await _playbackQueue.pause();
    if (_disposed) {
      return;
    }
    state = state.copyWith(playbackPaused: true);
  }

  Future<void> resumePlayback() async {
    if (_disposed) {
      return;
    }
    await _incrementalPlayback.resume();
    await _playbackQueue.resume();
    if (_disposed) {
      return;
    }
    state = state.copyWith(playbackPaused: false);
  }

  Future<void> stopPlayback() async {
    if (_disposed) {
      return;
    }
    await _incrementalPlayback.stop();
    await _playbackQueue.stop();
    if (_disposed) {
      return;
    }
    state = state.copyWith(playbackPaused: false);
  }

  /// Persists a bubble translation and mirrors it into the message state.
  Future<void> saveTranslation(String messageId, String translation) async {
    final updated = await _sessions.saveTranslation(
      space: space,
      messageId: messageId,
      translation: translation,
    );
    if (_disposed || updated == null) {
      return;
    }
    state = state.copyWith(
      messages: [
        for (final message in state.messages)
          if (message.id == messageId) updated else message,
      ],
    );
  }

  void _appendStateMessage(LocalMessage message) {
    final updated = List<LocalMessage>.of(state.messages)..add(message);
    state = state.copyWith(messages: updated);
  }

  void _replaceStateMessage(
    String messageId, {
    String? text,
    LocalMessageStatus? status,
    String? errorCode,
    String? errorMessage,
  }) {
    final updated = [
      for (final message in state.messages)
        if (message.id == messageId)
          LocalMessage(
            id: message.id,
            sessionId: message.sessionId,
            spaceId: message.spaceId,
            seq: message.seq,
            role: message.role,
            text: text ?? message.text,
            status: status ?? message.status,
            errorCode: errorCode ?? message.errorCode,
            errorMessage: errorMessage ?? message.errorMessage,
            createdAt: message.createdAt,
            updatedAt: DateTime.now().toUtc(),
          )
        else
          message,
    ];
    state = state.copyWith(messages: updated);
  }

  void _removeStateMessage(String messageId) {
    final updated = state.messages
        .where((message) => message.id != messageId)
        .toList(growable: false);
    final audio = Map<String, List<LocalAudioSegment>>.of(state.audioByMessage)
      ..remove(messageId);
    state = state.copyWith(messages: updated, audioByMessage: audio);
  }

  void _replaceStateAudio(LocalAudioSegment segment) {
    final current = List<LocalAudioSegment>.of(
      state.audioByMessage[segment.messageId] ?? const [],
    );
    final index = current.indexWhere((item) => item.seq == segment.seq);
    if (index == -1) {
      current.add(segment);
    } else {
      current[index] = segment;
    }
    current.sort((a, b) => a.seq.compareTo(b.seq));
    final updated = Map<String, List<LocalAudioSegment>>.of(
      state.audioByMessage,
    )..[segment.messageId] = current;
    state = state.copyWith(audioByMessage: updated);
  }

  bool _isCurrent(int operation) => !_disposed && operation == _operation;

  @override
  void dispose() {
    _disposed = true;
    _operation++;
    _cancelToken?.cancel('disposed');
    unawaited(_incrementalPlayback.stop());
    unawaited(_playbackQueue.stop());
    super.dispose();
  }
}
