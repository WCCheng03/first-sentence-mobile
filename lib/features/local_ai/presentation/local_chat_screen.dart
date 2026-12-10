import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/state_views.dart';
import '../application/audio_pipeline.dart';
import '../application/local_chat_controller.dart';
import '../application/local_ai_providers.dart';
import '../application/voice_input_controller.dart';
import '../domain/local_ai_failure_code.dart';
import '../domain/local_ai_models.dart';
import '../domain/llm_provider_models.dart';
import '../domain/structured_chat.dart';
import '../domain/space_id.dart';
import '../domain/tts_provider.dart';
import 'chat_error_action.dart';
import 'llm_provider_settings_screen.dart';
import 'cloud_voice_provider_settings_screen.dart';
import 'widgets/asr_recipient_consent_dialog.dart';
import 'widgets/chat_composer.dart';
import 'widgets/conversation_type_tag.dart';
import 'widgets/legacy_llm_confirmation_dialog.dart';
import 'widgets/fish_voice_display.dart';
import 'widgets/local_message_bubble.dart';
import 'widgets/voice_message_bubble.dart';
import 'widgets/structured_scene_card.dart';

/// Error codes raised while sending/saving user input or replaying a user
/// recording. They must never offer the shared "regenerate reply" action:
/// no assistant response is affected, so a retry would target the wrong turn.
const _nonRegenerableErrorCodes = <String>{
  'voiceSaveFailed',
  'recordingMissing',
  'recordingUnplayable',
};

class LocalChatScreen extends ConsumerStatefulWidget {
  const LocalChatScreen({super.key, required this.sessionId, this.space});

  final String sessionId;
  final SpaceId? space;

  @override
  ConsumerState<LocalChatScreen> createState() => _LocalChatScreenState();
}

class _LocalChatScreenState extends ConsumerState<LocalChatScreen> {
  late final SpaceId _space;
  late final LocalChatArgs _args;
  late final LocalChatController _controller;
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _scrollController = ScrollController();

  /// Messages with a translation request in flight.
  final Set<String> _translatingIds = {};

  /// Messages currently showing a translation failure note.
  final Set<String> _translationErrorIds = {};

  /// Messages whose persisted translation is collapsed.
  final Set<String> _translationHiddenIds = {};

  /// Serial of the last voice result already routed to a send; guards the
  /// listener against replaying one ASR result into two messages.
  int _lastHandledVoiceSerial = 0;
  bool _voiceConsentDialogOpen = false;

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
    _args = (space: _space, sessionId: widget.sessionId);
    _controller = ref.read(localChatControllerProvider(_args).notifier);
    _controller.setLegacyLlmConfirmationHandler(
      (snapshot) => confirmLegacyLlmBinding(context, snapshot),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ref.read(localChatControllerProvider(_args)).loading) {
        ref.read(localChatControllerProvider(_args).notifier).load();
      }
    });
  }

  @override
  void dispose() {
    // This element watches the playback queues; stopping them synchronously
    // during unmount notifies the already-defunct element and crashes debug
    // builds. Defer the stops until unmount has completed.
    scheduleMicrotask(() async {
      await _controller.stopGeneration();
      await _controller.stopPlayback();
    });
    _input.dispose();
    _inputFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  VoiceInputArgs get _voiceArgs => (
    space: _space,
    languageCode: ref
        .read(localChatControllerProvider(_args))
        .session
        ?.languageCode,
  );

  Future<void> _startVoiceInput() async {
    unawaited(_controller.stopPlayback());
    _inputFocus.unfocus();
    await ref
        .read(voiceInputControllerProvider(_voiceArgs).notifier)
        .startRecording();
  }

  Future<void> _finishVoiceInput(VoiceInputDelivery delivery) async {
    await ref
        .read(voiceInputControllerProvider(_voiceArgs).notifier)
        .finishRecording(delivery: delivery);
  }

  Future<void> _cancelVoiceInput() async {
    await ref
        .read(voiceInputControllerProvider(_voiceArgs).notifier)
        .cancelRecording();
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) {
      return;
    }
    _input.clear();
    // The composer is deliberately left cleared on failure: the user turn is
    // already persisted, so restoring the draft would invite a duplicate send.
    // "Regenerate" re-sends the stored turn without appending a second row.
    await _controller.send(text);
  }

  /// Shows or collapses the persisted Chinese translation, requesting it
  /// once per message; results are stored on the message row so re-showing
  /// never re-translates.
  Future<void> _toggleTranslation(LocalMessage message) async {
    if (_translatingIds.contains(message.id)) {
      return;
    }
    final hasTranslation =
        message.translation != null && message.translation!.isNotEmpty;
    if (hasTranslation) {
      setState(() {
        if (_translationHiddenIds.contains(message.id)) {
          _translationHiddenIds.remove(message.id);
        } else {
          _translationHiddenIds.add(message.id);
        }
      });
      return;
    }
    setState(() {
      _translationErrorIds.remove(message.id);
      _translatingIds.add(message.id);
    });
    final client = ref.read(llmClientProvider);
    try {
      final translated = await client.completeReply(
        space: _space,
        messages: [
          const LlmMessage(
            LlmRole.system,
            'You are a translation assistant. Translate the user message '
            'into Simplified Chinese. Reply with the translation only, '
            'without explanations or quotes.',
          ),
          LlmMessage(LlmRole.user, message.text),
        ],
      );
      if (!mounted) {
        return;
      }
      await _controller.saveTranslation(message.id, translated.trim());
      setState(() => _translatingIds.remove(message.id));
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _translatingIds.remove(message.id);
        _translationErrorIds.add(message.id);
      });
    }
  }

  Future<void> _confirmRetry() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('重新生成回复？'),
        content: const Text('当前未完成的回复会被删除，然后重新请求一次。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('重新生成'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _controller.retryLastResponse();
    }
  }

  Future<void> _openSettings() async {
    await context.push('/local-ai/settings');
    if (!mounted) {
      return;
    }
    ref.invalidate(llmTextReadinessProvider(_space));
  }

  Future<void> _openVoiceSettings() async {
    await context.push(LlmProviderSettingsScreen.voiceRoute);
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) {
        return;
      }
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(localChatControllerProvider(_args));
    final readiness = ref.watch(llmTextReadinessProvider(_space));
    final textReady = readiness.valueOrNull == LlmTextReadiness.ready;
    final controller = _controller;
    final incrementalPlayback = ref.watch(incrementalPlaybackQueueProvider);
    final replayPlayback = ref.watch(audioPlaybackQueueProvider);
    final playback = incrementalPlayback.playing
        ? incrementalPlayback
        : replayPlayback.playing
        ? replayPlayback
        : null;
    final session = state.session;
    final voiceArgs = (space: _space, languageCode: session?.languageCode);
    final voiceProvider = voiceInputControllerProvider(voiceArgs);
    final voiceState = ref.watch(voiceProvider);
    final voiceController = ref.read(voiceProvider.notifier);

    ref.listen<VoiceInputState>(voiceProvider, (previous, next) {
      if (next.needsRecipientConsent && !_voiceConsentDialogOpen) {
        _voiceConsentDialogOpen = true;
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (!mounted) {
            _voiceConsentDialogOpen = false;
            return;
          }
          final accepted = await showAsrRecipientConsentDialog(context, next);
          if (mounted) {
            if (accepted) {
              await voiceController.confirmRecipient();
            } else {
              await voiceController.declineRecipient();
            }
          }
          _voiceConsentDialogOpen = false;
        });
      }
      final result = next.result;
      if (result == null || next.resultSerial == _lastHandledVoiceSerial) {
        return;
      }
      _lastHandledVoiceSerial = next.resultSerial;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        switch (result.delivery) {
          case VoiceInputDelivery.voice:
            final audioBytes = result.audioBytes;
            if (audioBytes == null) {
              return;
            }
            unawaited(
              controller.sendVoice(
                transcript: result.transcript,
                audioBytes: audioBytes,
                mimeType: result.mimeType,
                duration: result.duration.inMilliseconds,
              ),
            );
          case VoiceInputDelivery.text:
            // Converted text must never touch the draft or create a
            // recording row; it is sent as a plain typed message.
            unawaited(controller.send(result.transcript));
        }
      });
    });

    ref.listen(localChatControllerProvider(_args), (previous, next) {
      final previousLast = previous?.messages.isNotEmpty == true
          ? previous!.messages.last.text
          : null;
      final nextLast = next.messages.isNotEmpty
          ? next.messages.last.text
          : null;
      if (previous?.messages.length != next.messages.length ||
          previousLast != nextLast ||
          previous?.generating != next.generating) {
        _scrollToBottom();
      }
    });

    LocalMessage? lastAssistant;
    for (final message in state.messages.reversed) {
      if (message.role == 'assistant') {
        lastAssistant = message;
        break;
      }
    }
    final lastAssistantErrorCode =
        lastAssistant != null &&
            (lastAssistant.status == LocalMessageStatus.interrupted ||
                lastAssistant.status == LocalMessageStatus.failed)
        ? lastAssistant.errorCode
        : null;
    final actionableErrorCode = state.errorCode ?? lastAssistantErrorCode;
    final errorAction = chatErrorActionFor(
      LocalAiFailureCode.fromName(actionableErrorCode),
    );
    final hasUserMessage = state.messages.any((item) => item.role == 'user');
    final sendFailureError =
        state.errorCode != null &&
        _nonRegenerableErrorCodes.contains(state.errorCode);
    final canRetry =
        hasUserMessage &&
        !state.generating &&
        !sendFailureError &&
        (state.errorMessage != null ||
            lastAssistant?.status == LocalMessageStatus.interrupted ||
            lastAssistant?.status == LocalMessageStatus.failed);
    final playingText = _playingText(state, playback);

    final scene = session?.scene;
    final sceneConfirmed = session?.sceneConfirmedAt != null;
    final assistantOpeningMissing = _assistantOpeningMissing(state, scene);
    // Unified input gate (Task 7): confirmed user-first scenes compose
    // immediately; unconfirmed scenes and assistant-first scenes without a
    // complete opening stay disabled.
    final composerEnabled =
        state.canCompose &&
        voiceState.status == VoiceInputStatus.idle &&
        textReady;
    final hintText = !textReady
        ? '请先配置文本模型'
        : switch (voiceState.status) {
            VoiceInputStatus.requestingPermission => '正在请求麦克风权限…',
            VoiceInputStatus.recording => '正在录音，松开后转写…',
            VoiceInputStatus.awaitingConsent => '等待确认音频接收方…',
            VoiceInputStatus.transcribing =>
              '${voiceState.recipientProvider ?? '语音识别服务'} 正在识别语音…',
            VoiceInputStatus.idle =>
              state.generating
                  ? '对方正在回复…'
                  : state.canCompose
                  ? '输入消息…'
                  : '确认场景后开始对话',
          };
    // The controller turns a missing text model into actionable guidance; the
    // screen never rewrites a provider failure message.
    final errorMessage = state.errorMessage;

    return Scaffold(
      appBar: AppBar(title: _ChatHeaderTitle(session: session)),
      body: SafeArea(
        child: Column(
          children: [
            // The scene card is an independent fixed card above the message
            // list, never a normal message bubble.
            if (!state.loadFailed && scene != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.sm,
                  AppSpacing.lg,
                  0,
                ),
                child: StructuredSceneCard(
                  scene: scene,
                  confirmed: sceneConfirmed,
                  showRetryOpening: assistantOpeningMissing,
                  onConfirm: controller.confirmSceneAndStart,
                  onRetryOpening: controller.retryAssistantOpening,
                ),
              ),
            Expanded(
              child: state.loading
                  ? const LoadingView(message: '正在加载数据…')
                  : state.loadFailed
                  ? ErrorView(
                      key: const Key('chat-load-error'),
                      message: state.loadErrorMessage ?? '对话加载失败，请重试',
                      hint: '历史消息仍保存在本机，重试不会清除数据。',
                      onRetry: () => unawaited(controller.load()),
                    )
                  : ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.all(AppSpacing.lg),
                      itemCount: _messageItemCount(
                        state,
                        errorMessage,
                        canRetry,
                        errorAction,
                      ),
                      itemBuilder: (context, index) {
                        if (state.messages.isEmpty) {
                          if (index == 0) {
                            return const _EmptyConversation();
                          }
                          return _buildChatNotice(
                            errorMessage,
                            errorAction,
                            canRetry,
                          );
                        }
                        if (index < state.messages.length) {
                          final message = state.messages[index];
                          if (message.role == 'user' &&
                              message.inputMode ==
                                  LocalMessageInputMode.voice) {
                            return VoiceMessageBubble(
                              message: message,
                              playing:
                                  replayPlayback.playing &&
                                  replayPlayback.messageId == message.id,
                              paused:
                                  replayPlayback.playing &&
                                  replayPlayback.messageId == message.id &&
                                  replayPlayback.paused,
                              fileMissing: state.missingRecordingIds.contains(
                                message.id,
                              ),
                              playbackFailed: state.unplayableRecordingIds
                                  .contains(message.id),
                              onToggle: () =>
                                  controller.toggleUserRecording(message.id),
                            );
                          }
                          final canTranslate =
                              message.role == 'assistant' &&
                              message.status == LocalMessageStatus.complete;
                          final messageTranslation =
                              message.translation != null &&
                                  message.translation!.isNotEmpty
                              ? message.translation!
                              : null;
                          final retryingAudio = state.retryingAudioMessageIds
                              .contains(message.id);
                          final audioFailure = _failedAudioFor(
                            state,
                            message.id,
                            retrying: retryingAudio,
                          );
                          final audioErrorAction = audioFailure == null
                              ? null
                              : _audioFailureNeedsSettings(audioFailure)
                              ? MessageAudioErrorAction.settings
                              : MessageAudioErrorAction.retry;
                          final audioError =
                              audioFailure?.errorMessage ??
                              (retryingAudio ? '正在重新生成音频…' : null);
                          return LocalMessageBubble(
                            key: ValueKey('chat-message-${message.id}'),
                            message: message,
                            onReplay:
                                canTranslate &&
                                    !state.generating &&
                                    !retryingAudio
                                ? () => controller.replayMessage(message.id)
                                : null,
                            onTranslateToggle: canTranslate
                                ? () => _toggleTranslation(message)
                                : null,
                            translation:
                                _translationHiddenIds.contains(message.id)
                                ? null
                                : messageTranslation,
                            translating: _translatingIds.contains(message.id),
                            translationError:
                                _translationErrorIds.contains(message.id)
                                ? '翻译失败，请稍后重试'
                                : null,
                            audioError: audioError,
                            audioErrorAction: audioErrorAction,
                            onAudioErrorAction: audioFailure == null
                                ? null
                                : audioErrorAction ==
                                      MessageAudioErrorAction.settings
                                ? _openVoiceSettings
                                : () => controller.retryFailedAudio(
                                    message.id,
                                    audioFailure.seq,
                                  ),
                            audioErrorActionEnabled:
                                audioErrorAction ==
                                    MessageAudioErrorAction.settings ||
                                (!state.generating && !retryingAudio),
                            audioErrorActionBusy:
                                audioErrorAction ==
                                    MessageAudioErrorAction.retry &&
                                retryingAudio,
                          );
                        }
                        return _buildChatNotice(
                          errorMessage,
                          errorAction,
                          canRetry,
                        );
                      },
                    ),
            ),
            if (playback != null)
              _PlaybackBar(
                text: playingText ?? '正在播放语音',
                paused: playback.paused,
                onToggle: playback.paused
                    ? controller.resumePlayback
                    : controller.pausePlayback,
                onStop: controller.stopPlayback,
              ),
            if (state.generating)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: controller.stopGeneration,
                    icon: const Icon(Icons.stop_circle_outlined),
                    label: const Text('停止生成'),
                  ),
                ),
              ),
            if (voiceState.status != VoiceInputStatus.idle ||
                voiceState.errorMessage != null)
              _VoiceStatusBar(
                state: voiceState,
                onCancel:
                    voiceState.status == VoiceInputStatus.recording ||
                        voiceState.status ==
                            VoiceInputStatus.requestingPermission ||
                        voiceState.status == VoiceInputStatus.transcribing
                    ? voiceController.cancelRecording
                    : null,
                onRetry:
                    voiceState.failureAction ==
                        VoiceInputFailureAction.retryUpload
                    ? voiceController.retryUpload
                    : null,
                onSettings:
                    voiceState.failureAction ==
                        VoiceInputFailureAction.openSettings
                    ? () =>
                          context.go(CloudVoiceProviderSettingsScreen.asrRoute)
                    : null,
              ),
            // A user-first opening hint is pre-dialogue guidance. Remove it
            // once the learner has sent their first message.
            if (!hasUserMessage &&
                sceneConfirmed &&
                scene?.openingParty == StructuredChatOpeningParty.user &&
                (scene?.userOpeningHint?.trim().isNotEmpty ?? false))
              _UserOpeningHint(hint: scene!.userOpeningHint!),
            if (!textReady)
              _TextModelSetupNotice(onOpenSettings: _openSettings),
            Padding(
              key: const Key('chat-composer'),
              padding: const EdgeInsets.all(AppSpacing.md),
              child: ChatComposer(
                textController: _input,
                focusNode: _inputFocus,
                enabled: composerEnabled,
                busy: voiceState.busy,
                recording: voiceState.recording,
                maximumReached: voiceState.maximumReached,
                hintText: hintText,
                onSend: (_) => _send(),
                onStartRecording: _startVoiceInput,
                onFinishRecording: (delivery) =>
                    unawaited(_finishVoiceInput(delivery)),
                onCancelRecording: () => unawaited(_cancelVoiceInput()),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// True for a confirmed assistant-first scene whose opening message has
  /// not completed; this is the only recovery state that exposes retry.
  bool _assistantOpeningMissing(
    LocalChatState state,
    StructuredChatScene? scene,
  ) {
    final session = state.session;
    if (session == null ||
        scene == null ||
        session.sceneConfirmedAt == null ||
        state.generating ||
        scene.openingParty != StructuredChatOpeningParty.assistant) {
      return false;
    }
    final openingId = session.sceneOpeningMessageId;
    if (openingId == null) {
      return true;
    }
    for (final message in state.messages) {
      if (message.id == openingId) {
        return message.status != LocalMessageStatus.complete;
      }
    }
    return true;
  }

  String? _playingText(LocalChatState state, AudioPlaybackState? playback) {
    final messageId = playback?.messageId;
    final segmentSeq = playback?.segmentSeq;
    if (messageId == null || segmentSeq == null) {
      return null;
    }
    for (final segment in state.audioByMessage[messageId] ?? const []) {
      if (segment.seq == segmentSeq) {
        return segment.text;
      }
    }
    return null;
  }

  LocalAudioSegment? _failedAudioFor(
    LocalChatState state,
    String messageId, {
    bool retrying = false,
  }) {
    if (retrying) {
      for (final segment in state.audioByMessage[messageId] ?? const []) {
        if (segment.kind == LocalAudioKind.tts &&
            segment.status == LocalAudioStatus.synthesizing) {
          return segment;
        }
      }
    }
    for (final segment in state.audioByMessage[messageId] ?? const []) {
      if (segment.kind == LocalAudioKind.tts &&
          segment.status == LocalAudioStatus.failed) {
        return segment;
      }
    }
    return null;
  }

  bool _audioFailureNeedsSettings(LocalAudioSegment segment) {
    return switch (LocalAiFailureCode.fromName(segment.errorCode)) {
      LocalAiFailureCode.configuration ||
      LocalAiFailureCode.unauthorized ||
      LocalAiFailureCode.modelOrEndpointNotFound => true,
      _ => false,
    };
  }

  int _messageItemCount(
    LocalChatState state,
    String? errorMessage,
    bool canRetry,
    ChatErrorAction errorAction,
  ) {
    if (state.messages.isEmpty) {
      final hasNotice =
          errorMessage != null ||
          (canRetry &&
              (errorAction == ChatErrorAction.openSettings ||
                  errorAction == ChatErrorAction.regenerate));
      return 1 + (hasNotice ? 1 : 0);
    }
    final hasNotice =
        errorMessage != null ||
        (canRetry &&
            (errorAction == ChatErrorAction.openSettings ||
                errorAction == ChatErrorAction.regenerate));
    return state.messages.length + (hasNotice ? 1 : 0);
  }

  Widget _buildChatNotice(
    String? errorMessage,
    ChatErrorAction errorAction,
    bool canRetry,
  ) {
    if (errorMessage != null) {
      return _ChatNotice(
        message: errorMessage,
        primaryActionLabel: errorAction == ChatErrorAction.openSettings
            ? '去设置'
            : canRetry && errorAction == ChatErrorAction.regenerate
            ? '重新生成'
            : null,
        onPrimaryAction: errorAction == ChatErrorAction.openSettings
            ? _openSettings
            : canRetry && errorAction == ChatErrorAction.regenerate
            ? _confirmRetry
            : null,
        secondaryActionLabel:
            errorAction == ChatErrorAction.openSettings && canRetry
            ? '重新生成'
            : null,
        onSecondaryAction:
            errorAction == ChatErrorAction.openSettings && canRetry
            ? _confirmRetry
            : null,
      );
    }
    if (canRetry && errorAction == ChatErrorAction.openSettings) {
      return _ChatNotice(
        message: '上次回复没有完成，可以重新生成。',
        primaryActionLabel: '去设置',
        onPrimaryAction: _openSettings,
        secondaryActionLabel: '重新生成',
        onSecondaryAction: _confirmRetry,
      );
    }
    return _ChatNotice(
      message: '上次回复没有完成，可以重新生成。',
      primaryActionLabel: '重新生成',
      onPrimaryAction: _confirmRetry,
    );
  }
}

class _PlaybackBar extends StatelessWidget {
  const _PlaybackBar({
    required this.text,
    required this.paused,
    required this.onToggle,
    required this.onStop,
  });

  final String text;
  final bool paused;
  final VoidCallback onToggle;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      color: tokens.paperMuted,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xs,
        AppSpacing.sm,
        AppSpacing.xs,
      ),
      child: Row(
        children: [
          Icon(Icons.volume_up_outlined, size: 18, color: tokens.primary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppType.caption.copyWith(color: tokens.ink),
            ),
          ),
          IconButton(
            tooltip: paused ? '继续播放' : '暂停播放',
            onPressed: onToggle,
            icon: Icon(paused ? Icons.play_arrow : Icons.pause),
          ),
          IconButton(
            tooltip: '停止播放',
            onPressed: onStop,
            icon: const Icon(Icons.stop),
          ),
        ],
      ),
    );
  }
}

class _VoiceStatusBar extends StatelessWidget {
  const _VoiceStatusBar({
    required this.state,
    this.onCancel,
    this.onRetry,
    this.onSettings,
  });

  final VoiceInputState state;
  final VoidCallback? onCancel;
  final VoidCallback? onRetry;
  final VoidCallback? onSettings;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final hasError = state.errorMessage != null;
    final recording = state.status == VoiceInputStatus.recording;
    final color = hasError || recording ? tokens.red : tokens.primary;
    final textColor = hasError ? tokens.redText : tokens.inkSoft;

    Widget leading;
    String message;
    switch (state.status) {
      case VoiceInputStatus.requestingPermission:
        leading = SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2, color: color),
        );
        message = '正在请求麦克风权限…';
      case VoiceInputStatus.recording:
        leading = const Icon(Icons.fiber_manual_record, size: 16);
        message = state.maximumReached
            ? '已达最长录音时长，松开手指后按所选区域处理'
            : '正在录音 ${_formatDuration(state.elapsed)} · 松开后处理';
      case VoiceInputStatus.awaitingConsent:
        leading = const Icon(Icons.privacy_tip_outlined, size: 18);
        message = '等待确认音频接收方…';
      case VoiceInputStatus.transcribing:
        leading = SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2, color: color),
        );
        message = '${state.recipientProvider ?? '语音识别服务'} 正在识别语音…';
      case VoiceInputStatus.idle:
        leading = const Icon(Icons.error_outline, size: 18);
        message = state.errorMessage ?? '';
    }

    return Container(
      color: hasError ? tokens.red.withValues(alpha: 0.08) : tokens.paperMuted,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xs,
        AppSpacing.sm,
        AppSpacing.xs,
      ),
      child: Row(
        children: [
          IconTheme(
            data: IconThemeData(color: color),
            child: leading,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: AppType.caption.copyWith(color: textColor),
            ),
          ),
          if (onCancel != null)
            TextButton(
              key: const Key('chat-voice-cancel'),
              onPressed: onCancel,
              child: const Text('取消'),
            ),
          if (onRetry != null)
            TextButton(
              key: const Key('chat-voice-retry'),
              onPressed: onRetry,
              child: const Text('重试上传'),
            ),
          if (onSettings != null)
            TextButton(onPressed: onSettings, child: const Text('打开设置')),
        ],
      ),
    );
  }

  static String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes.toString().padLeft(2, '0');
    final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }
}

/// Chat header with the persisted provider, mode and frozen role snapshot.
class _ChatHeaderTitle extends StatelessWidget {
  const _ChatHeaderTitle({required this.session});

  final LocalSession? session;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final provider = session?.ttsContext.provider;
    final snapshot = session?.roleSnapshot;
    final roleLine = snapshot == null
        ? '旧版音色'
        : '${snapshot.name} · ${snapshot.tagline}';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                session?.title ?? '本地对话',
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            if (provider != null)
              ConversationTypeTag(
                key: const Key('chat-provider-badge'),
                label: session == null
                    ? 'MiMo'
                    : fishProviderDisplayLabel(session!),
                color: provider == TtsProviderKind.fish ? tokens.green : null,
              ),
          ],
        ),
        Row(
          children: [
            // Title comes from controller state, so a rename plus repository
            // reload refreshes it here.
            KeyedSubtree(
              key: const Key('chat-mode-tag'),
              child: ConversationTypeTag.forMode(
                session?.mode ?? LocalChatMode.general,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                roleLine,
                overflow: TextOverflow.ellipsis,
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _TextModelSetupNotice extends StatelessWidget {
  const _TextModelSetupNotice({required this.onOpenSettings});

  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      key: const Key('chat-text-model-required'),
      margin: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        0,
      ),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: tokens.amber.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '配置文本模型后可继续对话',
              style: AppType.body.copyWith(color: tokens.ink),
            ),
          ),
          TextButton(
            key: const Key('chat-open-settings'),
            onPressed: onOpenSettings,
            child: const Text('去设置'),
          ),
        ],
      ),
    );
  }
}

class _ChatNotice extends StatelessWidget {
  const _ChatNotice({
    required this.message,
    this.primaryActionLabel,
    this.onPrimaryAction,
    this.secondaryActionLabel,
    this.onSecondaryAction,
  });

  final String message;
  final String? primaryActionLabel;
  final VoidCallback? onPrimaryAction;
  final String? secondaryActionLabel;
  final VoidCallback? onSecondaryAction;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final hasActions =
        primaryActionLabel != null || secondaryActionLabel != null;
    return AppCard(
      backgroundColor: tokens.red.withValues(alpha: 0.10),
      borderColor: tokens.red,
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Row(
        children: [
          Expanded(
            child: Text(message, style: TextStyle(color: tokens.redText)),
          ),
          if (hasActions) ...[
            const SizedBox(width: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.xs,
              children: [
                if (secondaryActionLabel != null)
                  TextButton(
                    onPressed: onSecondaryAction,
                    child: Text(secondaryActionLabel!),
                  ),
                if (primaryActionLabel != null)
                  TextButton(
                    onPressed: onPrimaryAction,
                    child: Text(primaryActionLabel!),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Pre-dialogue opening hint for a confirmed user-first scene. It stays above
/// the composer while the scene card is collapsed and disappears after the
/// learner sends the first message.
class _UserOpeningHint extends StatelessWidget {
  const _UserOpeningHint({required this.hint});

  final String hint;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xs,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: Container(
        key: const Key('user-opening-hint'),
        width: double.infinity,
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: tokens.primary.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.record_voice_over_outlined,
              size: 16,
              color: tokens.primary,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                '开场提示：$hint',
                style: AppType.body.copyWith(color: tokens.ink),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyConversation extends StatelessWidget {
  const _EmptyConversation();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 120),
      child: Text('开始一段新对话', style: AppType.headline),
    );
  }
}
