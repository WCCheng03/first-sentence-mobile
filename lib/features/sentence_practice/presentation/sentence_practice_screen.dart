import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../../../core/ui/state_views.dart';
import '../../local_ai/application/local_ai_providers.dart';
import '../../local_ai/application/voice_input_controller.dart';
import '../../local_ai/application/voice_key_controller.dart';
import '../../local_ai/domain/space_id.dart';
import '../application/sentence_practice_providers.dart';
import '../application/sentence_practice_session_controller.dart';
import '../domain/sentence_practice_models.dart';
import 'widgets/sentence_practice_attempt_timeline.dart';
import 'widgets/sentence_practice_composer.dart';
import 'widgets/sentence_practice_feedback_card.dart';

/// One active sentence-practice question with text/voice answering and feedback.
class SentencePracticeScreen extends ConsumerStatefulWidget {
  const SentencePracticeScreen({super.key, required this.sessionId});

  static const String route = '/learning/sentence-practice/session';

  final String sessionId;

  @override
  ConsumerState<SentencePracticeScreen> createState() =>
      _SentencePracticeScreenState();
}

class _SentencePracticeScreenState
    extends ConsumerState<SentencePracticeScreen> {
  late final TextEditingController _answerController;
  bool _allowPop = false;
  bool _leaveDialogOpen = false;
  bool _discardDialogOpen = false;
  VoiceInputStatus? _lastVoiceStatus;
  String? _voiceCaptureItemId;

  @override
  void initState() {
    super.initState();
    _answerController = TextEditingController();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      ref.read(mimoVoiceKeyControllerProvider(SpaceId.guest()).notifier).load();
    });
  }

  @override
  void dispose() {
    _answerController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = sentencePracticeSessionControllerProvider(
      widget.sessionId,
    );
    final state = ref.watch(provider);
    final keyState = ref.watch(mimoVoiceKeyControllerProvider(SpaceId.guest()));
    final session = state.snapshot?.session;
    final voiceArgs = (
      space: SpaceId.guest(),
      languageCode: session?.languageCode,
    );
    final voiceState = ref.watch(voiceInputControllerProvider(voiceArgs));

    ref.listen<String>(provider.select((value) => value.draftText), (
      previous,
      next,
    ) {
      _syncAnswerText(next);
    });
    ref.listen<VoiceInputState>(voiceInputControllerProvider(voiceArgs), (
      previous,
      next,
    ) {
      _observeVoiceState(next);
    });
    ref.listen<int>(
      voiceInputControllerProvider(voiceArgs)
          .select((value) => value.resultSerial),
      (previous, next) {
        if (next > (previous ?? 0)) {
          _applyVoiceResult(voiceArgs);
        }
      },
    );

    return PopScope<Object?>(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          return;
        }
        if (!_hasDraft(ref.read(provider))) {
          _popAfterAllowing();
          return;
        }
        unawaited(_confirmLeave());
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('造句练习')),
        body: SafeArea(
          child: state.loading && state.snapshot == null
              ? const LoadingView(message: '正在读取练习…')
              : state.snapshot == null
              ? _missingSession(state)
              : _sessionBody(state, keyState, voiceState, voiceArgs),
        ),
      ),
    );
  }

  Widget _missingSession(SentencePracticeSessionState state) {
    return ErrorView(
      message: state.errorMessage ?? '练习会话不存在',
      hint: '返回练习入口后重新开始。',
      onRetry: state.errorMessage == null
          ? null
          : () {
              ref.invalidate(
                sentencePracticeSessionControllerProvider(widget.sessionId),
              );
            },
    );
  }

  Widget _sessionBody(
    SentencePracticeSessionState state,
    VoiceKeyState keyState,
    VoiceInputState voiceState,
    VoiceInputArgs voiceArgs,
  ) {
    final snapshot = state.snapshot!;
    final item = state.currentItem;
    if (item == null) {
      return const EmptyView(title: '当前没有可作答题目', message: '返回练习入口后重新开始。');
    }

    final tokens = context.tokens;
    final currentIndex = snapshot.items.indexWhere(
      (candidate) => candidate.id == item.id,
    );
    final isLast = currentIndex == snapshot.items.length - 1;
    final attempt = state.latestAttempt;
    final voiceLocked = voiceState.recording || voiceState.busy;
    final editable = !state.isCompleted && !state.busy;
    final sessionActionsBusy = state.busy || voiceLocked;
    final hasAttemptForCurrentItem = snapshot.attempts.any(
      (candidate) => candidate.itemId == item.id,
    );
    final hasPendingAttemptForCurrentItem = snapshot.attempts.any(
      (candidate) =>
          candidate.itemId == item.id &&
          candidate.status == SentencePracticeAttemptStatus.pending,
    );
    final pendingAttempt =
        attempt?.status == SentencePracticeAttemptStatus.pending;
    final currentAttempts = snapshot.attempts
        .where((candidate) => candidate.itemId == item.id)
        .toList(growable: false);
    final navigatorBusy = state.busy || voiceLocked;

    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.xxl,
      ),
      children: [
        if (state.busy) ...[
          const LinearProgressIndicator(minHeight: 2),
          const SizedBox(height: AppSpacing.md),
        ],
        if (state.errorMessage != null) ...[
          _InlineError(message: state.errorMessage!),
          const SizedBox(height: AppSpacing.md),
        ],
        if (state.isCompleted) ...[
          AppCard(
            muted: true,
            child: Row(
              children: [
                Icon(Icons.check_circle_outline, color: tokens.green),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    '练习已结束',
                    style: AppType.headline.copyWith(color: tokens.ink),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        _SessionContextCard(session: snapshot.session),
        const SizedBox(height: AppSpacing.md),
        _QuestionNavigator(
          items: snapshot.items,
          currentItemId: item.id,
          busy: navigatorBusy,
          onSelected: (itemId) {
            if (itemId == item.id) {
              return;
            }
            unawaited(
              _runDiscardingDraft(
                () => ref
                    .read(
                      sentencePracticeSessionControllerProvider(
                        widget.sessionId,
                      ).notifier,
                    )
                    .selectQuestion(itemId),
              ),
            );
          },
        ),
        const SizedBox(height: AppSpacing.md),
        _QuestionCard(
          item: item,
          questionNumber: currentIndex + 1,
          questionCount: snapshot.items.length,
          attemptCount: currentAttempts.length,
        ),
        const SizedBox(height: AppSpacing.md),
        if (attempt?.status == SentencePracticeAttemptStatus.graded &&
            attempt?.feedback != null) ...[
          SentencePracticeFeedbackCard(
            key: ValueKey<String>(attempt!.id),
            feedback: attempt.feedback!,
            onReferenceViewed: state.isCompleted ? () {} : _markReferenceViewed,
          ),
          const SizedBox(height: AppSpacing.md),
        ] else if (attempt != null) ...[
          _AttemptStateCard(
            pending: pendingAttempt,
            message: pendingAttempt ? '答案已保存，正在等待评价。' : '上次评价没有完成，答案仍保留。',
            onRetry: editable && !voiceLocked && !pendingAttempt
                ? () => unawaited(
                    _run(
                      ref
                          .read(
                            sentencePracticeSessionControllerProvider(
                              widget.sessionId,
                            ).notifier,
                          )
                          .retryEvaluation,
                    ),
                  )
                : null,
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        SentencePracticeComposer(
          textController: _answerController,
          mode: state.inputMode,
          editable: editable,
          voiceState: voiceState,
          voiceKeyState: keyState,
          showBestEffortNotice: _needsBestEffortNotice(
            snapshot.session.languageCode,
          ),
          onChanged: _updateDraft,
          onModeChanged: _setInputMode,
          onStartRecording: () => unawaited(_startRecording(voiceArgs)),
          onFinishRecording: () => unawaited(
            _run(
              () => ref
                  .read(voiceInputControllerProvider(voiceArgs).notifier)
                  .finishRecording(delivery: VoiceInputDelivery.text),
            ),
          ),
          onCancelRecording: () => unawaited(
            _run(
              ref
                  .read(voiceInputControllerProvider(voiceArgs).notifier)
                  .cancelRecording,
            ),
          ),
        ),
        if (!state.isCompleted) ...[
          const SizedBox(height: AppSpacing.md),
          _PracticeActions(
            busy: sessionActionsBusy,
            canSubmit: !pendingAttempt,
            hasGradedAttempt:
                attempt?.status == SentencePracticeAttemptStatus.graded,
            canRetryEvaluation:
                attempt != null &&
                attempt.status != SentencePracticeAttemptStatus.graded,
            canSkip:
                item.status == SentencePracticeItemStatus.pending &&
                !hasPendingAttemptForCurrentItem,
            canReplace:
                !hasAttemptForCurrentItem &&
                item.status != SentencePracticeItemStatus.completed,
            canGoNext: state.canGoNext && !isLast,
            canComplete: state.canComplete,
            onSubmit: () => unawaited(_submit()),
            onRetryEvaluation: () => unawaited(
              _run(
                ref
                    .read(
                      sentencePracticeSessionControllerProvider(
                        widget.sessionId,
                      ).notifier,
                    )
                    .retryEvaluation,
              ),
            ),
            onRetryAnswer: () => unawaited(
              _run(
                ref
                    .read(
                      sentencePracticeSessionControllerProvider(
                        widget.sessionId,
                      ).notifier,
                    )
                    .retryAnswer,
              ),
            ),
            onSkip: () => unawaited(
              _runDiscardingDraft(
                ref
                    .read(
                      sentencePracticeSessionControllerProvider(
                        widget.sessionId,
                      ).notifier,
                    )
                    .skip,
              ),
            ),
            onReplace: () => unawaited(
              _runDiscardingDraft(
                ref
                    .read(
                      sentencePracticeSessionControllerProvider(
                        widget.sessionId,
                      ).notifier,
                    )
                    .replaceQuestion,
              ),
            ),
            onNext: () => unawaited(
              _runDiscardingDraft(
                ref
                    .read(
                      sentencePracticeSessionControllerProvider(
                        widget.sessionId,
                      ).notifier,
                    )
                    .next,
              ),
            ),
            onComplete: () => unawaited(
              _run(
                ref
                    .read(
                      sentencePracticeSessionControllerProvider(
                        widget.sessionId,
                      ).notifier,
                    )
                    .complete,
              ),
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        _CurrentItemAttemptsCard(
          item: item,
          attempts: currentAttempts,
          onReferenceViewed: state.isCompleted ? null : _markReferenceViewed,
        ),
      ],
    );
  }

  void _syncAnswerText(String value) {
    if (_answerController.text == value) {
      return;
    }
    _answerController.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
  }

  void _observeVoiceState(VoiceInputState next) {
    final previous = _lastVoiceStatus;
    _lastVoiceStatus = next.status;
    if (next.status == VoiceInputStatus.recording &&
        previous != VoiceInputStatus.recording) {
      _voiceCaptureItemId = ref
          .read(sentencePracticeSessionControllerProvider(widget.sessionId))
          .currentItemId;
    }
  }

  Future<void> _startRecording(VoiceInputArgs args) {
    _voiceCaptureItemId = ref
        .read(sentencePracticeSessionControllerProvider(widget.sessionId))
        .currentItemId;
    return _run(
      ref.read(voiceInputControllerProvider(args).notifier).startRecording,
    );
  }

  void _applyVoiceResult(VoiceInputArgs args) {
    final result = ref.read(voiceInputControllerProvider(args)).result;
    final captureItemId = _voiceCaptureItemId;
    _voiceCaptureItemId = null;
    final currentItemId = ref
        .read(sentencePracticeSessionControllerProvider(widget.sessionId))
        .currentItemId;
    if (result == null ||
        result.delivery != VoiceInputDelivery.text ||
        captureItemId == null ||
        captureItemId != currentItemId) {
      return;
    }
    _syncAnswerText(result.transcript);
    try {
      ref
          .read(
            sentencePracticeSessionControllerProvider(widget.sessionId)
                .notifier,
          )
          .updateDraft(result.transcript);
    } on Object {
      // The editable field still contains the transcript; session errors are
      // surfaced by the controller-owned state.
    }
  }

  void _updateDraft(String value) {
    try {
      ref
          .read(
            sentencePracticeSessionControllerProvider(widget.sessionId)
                .notifier,
          )
          .updateDraft(value);
    } on Object {
      // The state machine owns busy/completed guards and reports its message.
    }
  }

  void _setInputMode(SentencePracticeInputMode mode) {
    final session = ref
        .read(sentencePracticeSessionControllerProvider(widget.sessionId))
        .snapshot
        ?.session;
    final voice = ref.read(
      voiceInputControllerProvider((
        space: SpaceId.guest(),
        languageCode: session?.languageCode,
      )),
    );
    if (mode == SentencePracticeInputMode.text &&
        (voice.recording || voice.busy)) {
      return;
    }
    try {
      ref
          .read(
            sentencePracticeSessionControllerProvider(widget.sessionId)
                .notifier,
          )
          .setInputMode(mode);
    } on Object {
      // The state machine owns busy/completed guards and reports its message.
    }
  }

  void _markReferenceViewed() {
    try {
      ref
          .read(
            sentencePracticeSessionControllerProvider(widget.sessionId)
                .notifier,
          )
          .markReferenceViewed();
    } on Object {
      // Expanded feedback remains readable if the session became read-only.
    }
  }

  Future<void> _submit() {
    return _run(
      () => ref
          .read(
            sentencePracticeSessionControllerProvider(widget.sessionId)
                .notifier,
          )
          .submit(_answerController.text),
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } on Object {
      // Controller methods write user-safe failures into state.
    }
  }

  Future<void> _runDiscardingDraft(Future<void> Function() action) async {
    final state = ref.read(
      sentencePracticeSessionControllerProvider(widget.sessionId),
    );
    if (_hasDraft(state) && !await _confirmDiscardDraft()) {
      return;
    }
    await _run(action);
  }

  Future<bool> _confirmDiscardDraft() async {
    if (_discardDialogOpen || !mounted) {
      return false;
    }
    _discardDialogOpen = true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('放弃当前草稿？'),
        content: const Text('草稿不会保留'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('继续作答'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('放弃草稿'),
          ),
        ],
      ),
    );
    _discardDialogOpen = false;
    return mounted && discard == true;
  }

  bool _hasDraft(SentencePracticeSessionState state) {
    if (state.snapshot == null || state.isCompleted) {
      return false;
    }
    final draft = state.draftText.trim();
    if (draft.isEmpty) {
      return false;
    }
    final latest = state.latestAttempt;
    if (latest != null && latest.answerText.trim() == draft) {
      return false;
    }
    return true;
  }

  Future<void> _confirmLeave() async {
    if (_leaveDialogOpen || !mounted) {
      return;
    }
    _leaveDialogOpen = true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('放弃这次作答？'),
        content: const Text('草稿不会保留'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('继续作答'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('放弃草稿'),
          ),
        ],
      ),
    );
    _leaveDialogOpen = false;
    if (!mounted || leave != true) {
      return;
    }
    _popAfterAllowing();
  }

  void _popAfterAllowing() {
    if (!mounted) {
      return;
    }
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      unawaited(_maybePop());
    });
  }

  Future<void> _maybePop() async {
    final popped = await Navigator.of(context).maybePop();
    if (!mounted || popped) {
      return;
    }
    setState(() => _allowPop = false);
  }
}

class _SessionContextCard extends StatelessWidget {
  const _SessionContextCard({required this.session});

  final SentencePracticeSession session;

  @override
  Widget build(BuildContext context) {
    final topic = session.topic?.trim();
    return AppCard(
      muted: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(eyebrow: '本次练习', title: '会话信息'),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '语言：${session.languageName}',
            style: AppType.body.copyWith(color: context.tokens.ink),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '题型：${_exerciseModeLabel(session.exerciseMode)}',
            style: AppType.body.copyWith(color: context.tokens.ink),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '难度：${session.difficulty.label}',
            style: AppType.body.copyWith(color: context.tokens.ink),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '题材：${topic == null || topic.isEmpty ? '未设置' : topic}',
            style: AppType.body.copyWith(color: context.tokens.ink),
          ),
        ],
      ),
    );
  }
}

class _QuestionNavigator extends StatelessWidget {
  const _QuestionNavigator({
    required this.items,
    required this.currentItemId,
    required this.busy,
    required this.onSelected,
  });

  final List<SentencePracticeItem> items;
  final String currentItemId;
  final bool busy;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(eyebrow: '会话导航', title: '题目导航'),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final (index, item) in items.indexed)
                Semantics(
                  label: '第 ${index + 1} 题 ${_itemStatusLabel(item.status)}',
                  child: ChoiceChip(
                    key: Key('sentence-practice-question-${index + 1}'),
                    label: Text('${index + 1}'),
                    selected: item.id == currentItemId,
                    onSelected: busy ? null : (_) => onSelected(item.id),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CurrentItemAttemptsCard extends StatelessWidget {
  const _CurrentItemAttemptsCard({
    required this.item,
    required this.attempts,
    required this.onReferenceViewed,
  });

  final SentencePracticeItem item;
  final List<SentencePracticeAttempt> attempts;
  final VoidCallback? onReferenceViewed;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(eyebrow: '本题记录', title: '当前题作答记录'),
          const SizedBox(height: AppSpacing.md),
          SentencePracticeAttemptTimeline(
            item: item,
            attempts: attempts,
            onReferenceViewed: onReferenceViewed,
          ),
        ],
      ),
    );
  }
}

class _QuestionCard extends StatelessWidget {
  const _QuestionCard({
    required this.item,
    required this.questionNumber,
    required this.questionCount,
    required this.attemptCount,
  });

  final SentencePracticeItem item;
  final int questionNumber;
  final int questionCount;
  final int attemptCount;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final prompt = item.prompt;
    final target = prompt.type == SentencePracticeQuestionType.sentence
        ? prompt.targetExpression
        : prompt.sourceText;
    final gloss = prompt.type == SentencePracticeQuestionType.sentence
        ? prompt.targetExpressionGloss
        : null;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '第 $questionNumber / $questionCount 题',
                  style: AppType.eyebrow.copyWith(color: tokens.inkSoft),
                ),
              ),
              if (item.isCompleted)
                _StatusChip(label: '已作答', color: tokens.green)
              else if (item.isSkipped)
                _StatusChip(label: '已跳过', color: tokens.amber),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '本题目尝试次数：$attemptCount',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            prompt.type == SentencePracticeQuestionType.sentence
                ? '目标表达'
                : '请翻译',
            style: AppType.label.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(target ?? '', style: AppType.title.copyWith(color: tokens.ink)),
          if (gloss != null && gloss.trim().isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(gloss, style: AppType.body.copyWith(color: tokens.inkSoft)),
          ],
          if (prompt.situation != null &&
              prompt.situation!.trim().isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            Text('情境', style: AppType.label.copyWith(color: tokens.inkSoft)),
            const SizedBox(height: AppSpacing.xs),
            Text(
              prompt.situation!,
              style: AppType.body.copyWith(color: tokens.ink),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          Text(
            prompt.instruction,
            style: AppType.body.copyWith(color: tokens.ink),
          ),
        ],
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
        child: Text(
          label,
          style: AppType.caption.copyWith(
            color: context.tokens.semanticTextFor(color),
          ),
        ),
      ),
    );
  }
}

class _AttemptStateCard extends StatelessWidget {
  const _AttemptStateCard({
    required this.pending,
    required this.message,
    required this.onRetry,
  });

  final bool pending;
  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            pending ? Icons.hourglass_top : Icons.error_outline,
            color: pending ? tokens.amber : tokens.red,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: AppType.body.copyWith(color: tokens.ink),
            ),
          ),
          if (onRetry != null) ...[
            const SizedBox(width: AppSpacing.sm),
            TextButton(onPressed: onRetry, child: const Text('重试评价')),
          ],
        ],
      ),
    );
  }
}

class _InlineError extends StatelessWidget {
  const _InlineError({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      borderColor: tokens.red,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, color: tokens.red),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: AppType.body.copyWith(color: tokens.redText),
            ),
          ),
        ],
      ),
    );
  }
}

class _PracticeActions extends StatelessWidget {
  const _PracticeActions({
    required this.busy,
    required this.canSubmit,
    required this.hasGradedAttempt,
    required this.canRetryEvaluation,
    required this.canSkip,
    required this.canReplace,
    required this.canGoNext,
    required this.canComplete,
    required this.onSubmit,
    required this.onRetryEvaluation,
    required this.onRetryAnswer,
    required this.onSkip,
    required this.onReplace,
    required this.onNext,
    required this.onComplete,
  });

  final bool busy;
  final bool canSubmit;
  final bool hasGradedAttempt;
  final bool canRetryEvaluation;
  final bool canSkip;
  final bool canReplace;
  final bool canGoNext;
  final bool canComplete;
  final VoidCallback onSubmit;
  final VoidCallback onRetryEvaluation;
  final VoidCallback onRetryAnswer;
  final VoidCallback onSkip;
  final VoidCallback onReplace;
  final VoidCallback onNext;
  final VoidCallback onComplete;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.sm,
        children: [
          FilledButton(
            onPressed: busy || !canSubmit ? null : onSubmit,
            child: const Text('提交评价'),
          ),
          if (hasGradedAttempt)
            OutlinedButton(
              onPressed: busy ? null : onRetryAnswer,
              child: const Text('再次作答'),
            ),
          if (canRetryEvaluation)
            OutlinedButton(
              onPressed: busy ? null : onRetryEvaluation,
              child: const Text('重试评价'),
            ),
          OutlinedButton(
            onPressed: busy || !canSkip ? null : onSkip,
            child: const Text('跳过'),
          ),
          OutlinedButton(
            onPressed: busy || !canReplace ? null : onReplace,
            child: const Text('换题'),
          ),
          FilledButton(
            onPressed: busy || !canGoNext ? null : onNext,
            child: const Text('下一题'),
          ),
          OutlinedButton(
            onPressed: busy || !canComplete ? null : onComplete,
            child: const Text('结束练习'),
          ),
        ],
      ),
    );
  }
}

String _exerciseModeLabel(SentencePracticeExerciseMode mode) {
  return switch (mode) {
    SentencePracticeExerciseMode.sentence => '造句',
    SentencePracticeExerciseMode.translation => '中译',
    SentencePracticeExerciseMode.mixed => '混合',
  };
}

String _itemStatusLabel(SentencePracticeItemStatus status) {
  return switch (status) {
    SentencePracticeItemStatus.pending => '待作答',
    SentencePracticeItemStatus.completed => '已作答',
    SentencePracticeItemStatus.skipped => '已跳过',
  };
}

bool _needsBestEffortNotice(String languageCode) {
  final normalized = languageCode.trim().toLowerCase();
  return !(normalized == 'zh' ||
      normalized == 'en' ||
      normalized.startsWith('zh-') ||
      normalized.startsWith('en-'));
}
