import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/db/app_database_provider.dart';
import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/pills.dart';
import '../../../core/ui/state_views.dart';
import '../application/learning_session_controller.dart';
import '../application/spoken_text.dart';
import '../application/word_pronouncer.dart';
import '../application/local_learning_providers.dart';
import '../domain/learning_models.dart';
import 'widgets/answer_card.dart';
import 'widgets/question_card.dart';

/// The local study run for the learning and reinforcement stages.
///
/// The screen observes only [learningSessionProvider]. It never shows a network
/// error, request id, or a server-owned completion state. Finishing the frozen
/// local queue transitions to the local settlement page.
class LearningSessionScreen extends ConsumerStatefulWidget {
  const LearningSessionScreen({super.key, this.onFinished});

  /// Optional host callback, used when this page is embedded in a test or a
  /// larger flow that owns the transition itself.
  final VoidCallback? onFinished;

  @override
  ConsumerState<LearningSessionScreen> createState() =>
      _LearningSessionScreenState();
}

class _LearningSessionScreenState extends ConsumerState<LearningSessionScreen>
    with WidgetsBindingObserver {
  bool _finishing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(learningSessionProvider.notifier).ensureCurrentContext();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(learningSessionProvider.notifier).ensureCurrentContext();
    });
  }

  void _leaveFinishedSession() {
    if (_finishing) return;
    _finishing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final callback = widget.onFinished;
      if (callback != null) {
        callback();
      } else {
        GoRouter.maybeOf(context)?.go('/study/settlement');
      }
    });
  }

  void _retryLoad() {
    _finishing = false;
    ref.read(learningSessionProvider.notifier).start();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(appDatabaseProvider, (previous, next) {
      if (previous == null || identical(previous, next)) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(learningSessionProvider.notifier).ensureCurrentContext();
      });
    });
    final state = ref.watch(learningSessionProvider);
    ref.listen<LearningSessionState>(learningSessionProvider, (previous, next) {
      if (next.phase == LearningSessionPhase.finished &&
          previous?.phase != LearningSessionPhase.finished) {
        _leaveFinishedSession();
      } else if (next.phase != LearningSessionPhase.finished) {
        _finishing = false;
      }
    });

    final title = state.currentItem?.item.itemType == DailyItemType.review
        ? '复习'
        : '学习';
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: switch (state.phase) {
        LearningSessionPhase.idle => const LoadingView(message: '正在准备今日学习…'),
        // Keep the current answer card mounted while its answer is graded.
        LearningSessionPhase.loading when state.question == null =>
          const LoadingView(message: '正在准备今日学习…'),
        LearningSessionPhase.finished => const _SessionFinished(),
        LearningSessionPhase.error => ErrorView(
          message: state.errorMessage ?? '本地学习数据读取失败，请稍后重试。',
          onRetry: _retryLoad,
        ),
        LearningSessionPhase.needsMaterials => const _NeedsMaterialsView(),
        LearningSessionPhase.loading ||
        LearningSessionPhase.showingWord ||
        LearningSessionPhase.transitioning ||
        LearningSessionPhase.answering => _SessionBody(state: state),
      },
    );
  }
}

class _SessionBody extends ConsumerStatefulWidget {
  const _SessionBody({required this.state});

  final LearningSessionState state;

  @override
  ConsumerState<_SessionBody> createState() => _SessionBodyState();
}

class _SessionBodyState extends ConsumerState<_SessionBody> {
  LearningSessionState get state => widget.state;

  late final WordPronouncer _pronouncer;
  String? _lastSpokenKey;
  bool _pronunciationBusy = false;
  bool _pronunciationRegenerating = false;
  String? _pronunciationMessage;
  int _playRequest = 0;

  @override
  void initState() {
    super.initState();
    _pronouncer = ref.read(wordPronouncerProvider);
  }

  Future<void> _confirmMasterCurrentWord(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('标记为已掌握'),
        content: const Text('掌握后该单词不再进入学习和复习。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('掌握'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(learningSessionProvider.notifier).masterCurrentWord();
    }
  }

  @override
  void dispose() {
    unawaited(_pronouncer.stop());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (state.phase == LearningSessionPhase.transitioning) {
      return _TransitionBody(state: state);
    }

    final word = state.word;
    final question = state.question;
    if (word == null) {
      return ErrorView(
        message: '当前单词内容不可用。',
        onRetry: () => ref.read(learningSessionProvider.notifier).start(),
      );
    }

    final item = state.currentItem?.item;
    final isWordCard =
        item?.itemType == DailyItemType.newItem &&
        (item?.learningStage == LearningWordStage.card ||
            item?.learningStage == LearningWordStage.relearn);
    final showingWord =
        state.phase == LearningSessionPhase.showingWord && isWordCard;
    final showingQuestion =
        state.phase == LearningSessionPhase.answering ||
        (state.phase == LearningSessionPhase.loading && question != null) ||
        (state.phase == LearningSessionPhase.showingWord && !isWordCard);

    // Pronunciation: speak the headword on the word card and the target form
    // on dictation questions, exactly once per appearance. Failures are
    // swallowed inside the pronouncer and never block studying.
    final spokenText = spokenTextFor(word, showingQuestion ? question : null);
    final spokenKey = pronunciationAppearanceKey(
      wordKey: word.key,
      questionId: showingQuestion ? question?.id : null,
      appearanceId: state.pronunciationAppearanceId,
    );
    final appearanceChanged = _lastSpokenKey != spokenKey;
    if (appearanceChanged) {
      _lastSpokenKey = spokenKey;
      _pronunciationBusy = false;
      _pronunciationRegenerating = false;
      _pronunciationMessage = null;
      _playRequest++;
      unawaited(_pronouncer.stop());
    }
    if (spokenText != null && appearanceChanged) {
      final languageCode = word.languageCode;
      final nextWord = state.nextPronunciationWord;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _lastSpokenKey != spokenKey) {
          return;
        }
        unawaited(
          _playPronunciation(
            pronouncer: _pronouncer,
            spokenText: spokenText,
            languageCode: languageCode,
          ),
        );
        if (nextWord != null && nextWord.headword != spokenText) {
          unawaited(
            _pronouncer.prefetch(
              nextWord.headword,
              languageCode: nextWord.languageCode,
            ),
          );
        }
      });
    }
    final onPlayAudio = spokenText == null
        ? null
        : () => unawaited(
            _playPronunciation(
              pronouncer: _pronouncer,
              spokenText: spokenText,
              languageCode: word.languageCode,
            ),
          );
    final onRegenerateAudio = spokenText == null
        ? null
        : () => unawaited(
            _playPronunciation(
              pronouncer: _pronouncer,
              spokenText: spokenText,
              languageCode: word.languageCode,
              regenerate: true,
            ),
          );

    return ListView(
      padding: EdgeInsets.only(
        bottom: AppSpacing.xxl + MediaQuery.viewPaddingOf(context).bottom,
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.lg,
          ),
          child: _SessionProgress(state: state),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: QuestionCard(
            word: word,
            question: showingQuestion ? question : null,
            onPlayAudio: onPlayAudio,
            onRegenerateAudio: onRegenerateAudio,
            audioBusy: _pronunciationBusy,
            audioRegenerating: _pronunciationRegenerating,
            audioMessage: _pronunciationMessage,
          ),
        ),
        if (showingWord) ...[
          const SizedBox(height: AppSpacing.lg),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: _AsyncActionButton(
              buttonKey: const Key('remember-word'),
              label: '开始自测',
              onPressed: ref.read(learningSessionProvider.notifier).remember,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: OutlinedButton.icon(
              key: const Key('master-word'),
              onPressed: state.busy
                  ? null
                  : () => _confirmMasterCurrentWord(context),
              icon: const Icon(Icons.check_circle_outline),
              label: const Text('已掌握'),
            ),
          ),
        ],
        if (showingQuestion && question != null) ...[
          const SizedBox(height: AppSpacing.lg),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: AnswerCard(
              key: ValueKey(
                '${state.currentItem?.wordKey}:${question.id}:'
                '${state.currentReviewSlot?.wire ?? state.stage.name}:'
                '${state.pronunciationAppearanceId}',
              ),
              question: question,
              enabled: !state.busy,
              wrongAnswer: state.wrongAnswer,
              attemptId: state.lastAnswer?.attemptId,
              referenceAnswer: state.referenceAnswer,
              selectedOptionIndex: state.lastAnswer?.selectedOptionIndex,
              wrongOptionDefinition: state.lastAnswer?.wrongOptionDefinition,
              explanation: state.explanation,
              onChoice: (index) => ref
                  .read(learningSessionProvider.notifier)
                  .answer(optionIndex: index),
              onText: (text) =>
                  ref.read(learningSessionProvider.notifier).answer(text: text),
              onContinue: ref
                  .read(learningSessionProvider.notifier)
                  .continueAfterWrong,
            ),
          ),
        ],
        if (showingQuestion && question == null) ...[
          const SizedBox(height: AppSpacing.lg),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: ErrorView(
              message: '当前题目内容不可用。',
              onRetry: () => ref.read(learningSessionProvider.notifier).start(),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _playPronunciation({
    required WordPronouncer pronouncer,
    required String spokenText,
    required String? languageCode,
    bool regenerate = false,
  }) async {
    final request = ++_playRequest;
    if (mounted) {
      setState(() {
        _pronunciationBusy = true;
        _pronunciationRegenerating = regenerate;
        _pronunciationMessage = null;
      });
    }
    WordPronunciationResult result;
    try {
      result = regenerate
          ? await pronouncer.regenerate(spokenText, languageCode: languageCode)
          : await pronouncer.speak(spokenText, languageCode: languageCode);
    } catch (_) {
      result = const WordPronunciationResult(
        status: WordPronunciationStatus.failed,
        message: '发音加载失败，请稍后重试',
      );
    }
    if (!mounted || request != _playRequest) {
      return;
    }
    setState(() {
      _pronunciationBusy = false;
      _pronunciationRegenerating = false;
      _pronunciationMessage = switch (result.status) {
        WordPronunciationStatus.missingKey ||
        WordPronunciationStatus.notConfigured ||
        WordPronunciationStatus.failed => result.message,
        WordPronunciationStatus.played ||
        WordPronunciationStatus.superseded => null,
      };
    });
  }
}

class _AsyncActionButton extends StatefulWidget {
  const _AsyncActionButton({
    required this.buttonKey,
    required this.label,
    required this.onPressed,
  });

  final Key buttonKey;
  final String label;
  final Future<void> Function() onPressed;

  @override
  State<_AsyncActionButton> createState() => _AsyncActionButtonState();
}

class _AsyncActionButtonState extends State<_AsyncActionButton> {
  bool _pressed = false;

  Future<void> _press() async {
    if (_pressed) return;
    setState(() => _pressed = true);
    await widget.onPressed();
  }

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      key: widget.buttonKey,
      onPressed: _pressed ? null : _press,
      child: Text(widget.label),
    );
  }
}

class _SessionProgress extends StatelessWidget {
  const _SessionProgress({required this.state});

  final LearningSessionState state;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final isLearning = state.stage == LearningSessionStage.learning;
    final total = state.phaseTotalCount;
    final completed = state.phaseCompletedCount.clamp(0, total);
    final value = total == 0 ? 0.0 : completed / total;
    final label = isLearning
        ? '新词自测 · 已通过 $completed/$total'
        : '到期复习 · 已完成 $completed/$total';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: AppType.label.copyWith(color: tokens.ink),
              ),
            ),
            if (isLearning && state.phase == LearningSessionPhase.answering)
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: [
                  Pill(
                    label: '答对 ${state.learningCorrectCount}/3',
                    color: tokens.primary,
                    dense: true,
                  ),
                  Pill(
                    label: state.learningDictationPassed ? '默写已通过' : '默写待完成',
                    color: state.learningDictationPassed
                        ? tokens.green
                        : tokens.inkSoft,
                    dense: true,
                  ),
                ],
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: LinearProgressIndicator(
            value: value,
            minHeight: 6,
            backgroundColor: tokens.line,
          ),
        ),
      ],
    );
  }
}

class _TransitionBody extends ConsumerWidget {
  const _TransitionBody({required this.state});

  final LearningSessionState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    return ListView(
      padding: EdgeInsets.only(
        bottom: AppSpacing.xxl + MediaQuery.viewPaddingOf(context).bottom,
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.lg,
          ),
          child: _SessionProgress(state: state),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: AppCard(
            child: Column(
              children: [
                Icon(Icons.check_circle_outline, size: 40, color: tokens.green),
                const SizedBox(height: AppSpacing.md),
                Text(
                  '今日新词自测已完成',
                  textAlign: TextAlign.center,
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  '还有 ${state.today?.pendingReviewCount ?? 0} 个到期词待复习。',
                  textAlign: TextAlign.center,
                  style: AppType.body.copyWith(color: tokens.inkSoft),
                ),
                const SizedBox(height: AppSpacing.lg),
                SizedBox(
                  width: double.infinity,
                  child: _AsyncActionButton(
                    buttonKey: const Key('start-reinforcement'),
                    label: '开始复习',
                    onPressed: ref
                        .read(learningSessionProvider.notifier)
                        .beginReinforcement,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _SessionFinished extends StatelessWidget {
  const _SessionFinished();

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_outline, size: 40, color: tokens.green),
            const SizedBox(height: AppSpacing.md),
            Text('今日结算', style: AppType.title.copyWith(color: tokens.ink)),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '今日任务已完成，正在整理本地学习记录。',
              textAlign: TextAlign.center,
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
          ],
        ),
      ),
    );
  }
}

class _NeedsMaterialsView extends StatelessWidget {
  const _NeedsMaterialsView();

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          key: const Key('session-needs-materials'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.folder_off_outlined, size: 40, color: tokens.amber),
            const SizedBox(height: AppSpacing.md),
            Text(
              '当前计划需要重新选择资源素材',
              textAlign: TextAlign.center,
              style: AppType.headline.copyWith(color: tokens.ink),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '这个计划还没有可学习的资源素材，今日不会生成新的学习任务。',
              textAlign: TextAlign.center,
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.lg),
            FilledButton.icon(
              onPressed: () => GoRouter.maybeOf(context)?.go('/plan'),
              icon: const Icon(Icons.tune),
              label: const Text('重新选择资源素材'),
            ),
          ],
        ),
      ),
    );
  }
}
