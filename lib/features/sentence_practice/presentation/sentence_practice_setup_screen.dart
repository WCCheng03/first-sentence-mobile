import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/state_views.dart';
import '../../local_ai/application/local_ai_providers.dart';
import '../../local_ai/domain/space_id.dart';
import '../../local_ai/presentation/llm_provider_settings_screen.dart';
import '../../local_learning/application/local_learning_providers.dart';
import '../../local_learning/domain/learning_models.dart';
import '../application/sentence_practice_config_controller.dart';
import '../application/sentence_practice_providers.dart';
import '../domain/sentence_practice_models.dart';

const List<String> _topicSuggestions = <String>['旅行', '工作', '校园', '生活'];

/// Configures and starts one sentence-practice session.
class SentencePracticeSetupScreen extends ConsumerWidget {
  const SentencePracticeSetupScreen({super.key});

  static const String route = '/learning/sentence-practice';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final languages = ref.watch(learningCatalogLanguagesProvider);
    final plan = ref.watch(learningCurrentPlanProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('造句练习')),
      body: SafeArea(
        child: languages.when(
          loading: () => const LoadingView(message: '正在读取已安装语言…'),
          error: (error, _) => ErrorView(
            message: '无法读取已安装语言',
            hint: '检查本地语言目录后重试。',
            onRetry: () {
              ref.invalidate(learningCatalogLanguagesProvider);
              ref.invalidate(learningCurrentPlanProvider);
            },
          ),
          data: (installedLanguages) {
            if (plan.isLoading && !plan.hasValue && !plan.hasError) {
              return const LoadingView(message: '正在读取当前学习计划…');
            }
            return _SentencePracticeSetupBody(
              languages: installedLanguages,
              planLanguageCode: plan.hasError
                  ? null
                  : plan.valueOrNull?.languageCode,
              planReadFailed: plan.hasError,
              onRetryPlan: () {
                ref.invalidate(learningCurrentPlanProvider);
              },
            );
          },
        ),
      ),
    );
  }
}

class _SentencePracticeSetupBody extends ConsumerStatefulWidget {
  const _SentencePracticeSetupBody({
    required this.languages,
    required this.planLanguageCode,
    required this.planReadFailed,
    required this.onRetryPlan,
  });

  final List<LearningLanguage> languages;
  final String? planLanguageCode;
  final bool planReadFailed;
  final VoidCallback onRetryPlan;

  @override
  ConsumerState<_SentencePracticeSetupBody> createState() =>
      _SentencePracticeSetupBodyState();
}

class _SentencePracticeSetupBodyState
    extends ConsumerState<_SentencePracticeSetupBody> {
  late final TextEditingController _topicController;
  late final SentencePracticeConfigController _configController;

  @override
  void initState() {
    super.initState();
    _topicController = TextEditingController();
    _configController = ref.read(
      sentencePracticeConfigControllerProvider.notifier,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _configController.reconcileLanguages(widget.languages);
      _configController.load();
    });
  }

  @override
  void dispose() {
    _configController.cancelStart();
    _topicController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      sentencePracticeConfigControllerProvider.select(
        (state) => state.config.topic,
      ),
      (previous, next) {
        if (_topicController.text != next) {
          _topicController.value = TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: next.length),
          );
        }
      },
    );
    final state = ref.watch(sentencePracticeConfigControllerProvider);
    final readiness = ref.watch(llmTextReadinessProvider(SpaceId.guest()));
    final textReady = readiness.valueOrNull == LlmTextReadiness.ready;
    final canStart =
        !state.loading &&
        !state.starting &&
        state.hasInstalledLanguages &&
        textReady;

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.md,
              AppSpacing.lg,
              AppSpacing.xl,
            ),
            children: [
              if (widget.planReadFailed) ...[
                _PlanFallbackCard(onRetry: widget.onRetryPlan),
                const SizedBox(height: AppSpacing.md),
              ],
              if (state.privacyNoticeVisible) ...[
                _PrivacyNoticeCard(
                  onAcknowledge: () {
                    ref
                        .read(sentencePracticeConfigControllerProvider.notifier)
                        .acknowledgePrivacyNotice();
                  },
                ),
                const SizedBox(height: AppSpacing.md),
              ],
              if (state.loading)
                const AppCard(child: LoadingView(message: '正在读取练习配置…'))
              else
                _PracticeSettingsCard(
                  state: state,
                  readiness: readiness,
                  topicController: _topicController,
                  onLanguage: (language) {
                    ref
                        .read(sentencePracticeConfigControllerProvider.notifier)
                        .selectLanguage(language);
                  },
                  onManageLanguages: () =>
                      context.push('/learning/data/languages'),
                  onMode: (mode) {
                    ref
                        .read(sentencePracticeConfigControllerProvider.notifier)
                        .setExerciseMode(mode);
                  },
                  onTopic: (value) {
                    ref
                        .read(sentencePracticeConfigControllerProvider.notifier)
                        .setTopic(value);
                  },
                  onSuggestion: (value) {
                    _topicController.value = TextEditingValue(
                      text: value,
                      selection: TextSelection.collapsed(offset: value.length),
                    );
                    ref
                        .read(sentencePracticeConfigControllerProvider.notifier)
                        .selectTopicSuggestion(value);
                  },
                  onDifficulty: (difficulty) {
                    ref
                        .read(sentencePracticeConfigControllerProvider.notifier)
                        .setDifficulty(difficulty);
                  },
                  onQuestionCount: (count) {
                    ref
                        .read(sentencePracticeConfigControllerProvider.notifier)
                        .setQuestionCount(count);
                  },
                  onConfigureModel: _openLlmSettings,
                ),
              if (state.errorMessage != null) ...[
                const SizedBox(height: AppSpacing.md),
                _SetupErrorCard(message: state.errorMessage!),
              ],
            ],
          ),
        ),
        _SetupBottomActions(
          canStart: canStart,
          starting: state.starting,
          onStart: _start,
          onCancel: _cancelStart,
        ),
      ],
    );
  }

  Future<void> _start() async {
    final sessionId = await ref
        .read(sentencePracticeConfigControllerProvider.notifier)
        .start();
    if (!mounted || sessionId == null) {
      return;
    }
    context.push(
      '/learning/sentence-practice/session'
      '?sessionId=${Uri.encodeQueryComponent(sessionId)}',
    );
  }

  void _cancelStart() {
    _configController.cancelStart();
  }

  Future<void> _openLlmSettings() async {
    await context.push(LlmProviderSettingsScreen.route);
    if (mounted) {
      ref.invalidate(llmTextReadinessProvider(SpaceId.guest()));
    }
  }
}

class _PracticeSettingsCard extends StatelessWidget {
  const _PracticeSettingsCard({
    required this.state,
    required this.readiness,
    required this.topicController,
    required this.onLanguage,
    required this.onManageLanguages,
    required this.onMode,
    required this.onTopic,
    required this.onSuggestion,
    required this.onDifficulty,
    required this.onQuestionCount,
    required this.onConfigureModel,
  });

  final SentencePracticeConfigState state;
  final AsyncValue<LlmTextReadiness> readiness;
  final TextEditingController topicController;
  final ValueChanged<LearningLanguage> onLanguage;
  final VoidCallback onManageLanguages;
  final ValueChanged<SentencePracticeExerciseMode> onMode;
  final ValueChanged<String> onTopic;
  final ValueChanged<String> onSuggestion;
  final ValueChanged<SentencePracticeDifficulty> onDifficulty;
  final ValueChanged<int> onQuestionCount;
  final VoidCallback onConfigureModel;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      key: const Key('sentence-practice-settings-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SectionHeader(eyebrow: '练习设置', title: '本次练习'),
          const SizedBox(height: AppSpacing.lg),
          _LanguageCard(
            state: state,
            onSelected: onLanguage,
            onManageLanguages: onManageLanguages,
          ),
          const Divider(height: AppSpacing.xxl),
          _ModeCard(state: state, onSelected: onMode),
          const Divider(height: AppSpacing.xxl),
          _TopicCard(
            topicController: topicController,
            onChanged: onTopic,
            onSuggestion: onSuggestion,
          ),
          const Divider(height: AppSpacing.xxl),
          _DifficultyAndCountCard(
            state: state,
            onDifficulty: onDifficulty,
            onQuestionCount: onQuestionCount,
          ),
          const Divider(height: AppSpacing.xxl),
          _ModelReadinessCard(
            readiness: readiness,
            onConfigure: onConfigureModel,
          ),
        ],
      ),
    );
  }
}

class _SetupBottomActions extends StatelessWidget {
  const _SetupBottomActions({
    required this.canStart,
    required this.starting,
    required this.onStart,
    required this.onCancel,
  });

  final bool canStart;
  final bool starting;
  final VoidCallback onStart;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      key: const Key('sentence-practice-bottom-actions'),
      decoration: BoxDecoration(
        color: tokens.paper,
        border: Border(top: BorderSide(color: tokens.line)),
      ),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const Key('sentence-practice-start'),
                onPressed: canStart ? onStart : null,
                icon: starting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome),
                label: const Text('生成练习'),
              ),
            ),
            if (starting) ...[
              const SizedBox(height: AppSpacing.xs),
              TextButton.icon(
                key: const Key('sentence-practice-cancel'),
                onPressed: onCancel,
                icon: const Icon(Icons.close),
                label: const Text('取消生成'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PlanFallbackCard extends StatelessWidget {
  const _PlanFallbackCard({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      muted: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, color: tokens.primary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '当前计划读取失败',
                  style: AppType.label.copyWith(color: tokens.ink),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '本次将使用英语或第一门已安装语言，仍可正常生成练习。',
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
                TextButton(onPressed: onRetry, child: const Text('重试读取计划')),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PrivacyNoticeCard extends StatelessWidget {
  const _PrivacyNoticeCard({required this.onAcknowledge});

  final VoidCallback onAcknowledge;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      backgroundColor: tokens.paperMuted,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('隐私提示', style: AppType.headline.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '题目生成会把题材、难度、语言和必要的计划词样本发送给当前文本模型；'
            '评价会把题目和答案发送给该文本模型。'
            '语音会发送给 MiMo ASR，原录音不会被保存。'
            '确认后此提示不再显示。',
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextButton(
            key: const Key('sentence-practice-privacy-ack'),
            onPressed: onAcknowledge,
            child: const Text('我知道了'),
          ),
        ],
      ),
    );
  }
}

class _LanguageCard extends StatelessWidget {
  const _LanguageCard({
    required this.state,
    required this.onSelected,
    required this.onManageLanguages,
  });

  final SentencePracticeConfigState state;
  final ValueChanged<LearningLanguage> onSelected;
  final VoidCallback onManageLanguages;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          eyebrow: '目标语言',
          title: '这次练哪一种',
          trailing: TextButton(
            key: const Key('sentence-practice-manage-languages'),
            onPressed: onManageLanguages,
            child: const Text('管理学习语言'),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (state.languages.isEmpty)
          Text(
            '还没有已安装语言。添加语言后才能生成练习。',
            style: AppType.body.copyWith(color: tokens.amberText),
          )
        else
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final language in state.languages)
                ChoiceChip(
                  label: Text(language.name),
                  selected: language.code == state.config.languageCode,
                  onSelected: (_) => onSelected(language),
                ),
            ],
          ),
      ],
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({required this.state, required this.onSelected});

  final SentencePracticeConfigState state;
  final ValueChanged<SentencePracticeExerciseMode> onSelected;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(eyebrow: '题型', title: '怎么练'),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (final mode in SentencePracticeExerciseMode.values)
              ChoiceChip(
                label: Text(_modeLabel(mode)),
                selected: state.config.exerciseMode == mode,
                onSelected:
                    state.modeRestrictionVisible &&
                        mode != SentencePracticeExerciseMode.sentence
                    ? null
                    : (_) => onSelected(mode),
              ),
          ],
        ),
        if (state.modeRestrictionVisible) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            '中文目标语言只支持造句练习；中译和混合已关闭。',
            key: const Key('sentence-practice-chinese-mode-note'),
            style: AppType.caption.copyWith(color: tokens.amberText),
          ),
        ],
      ],
    );
  }
}

class _TopicCard extends StatelessWidget {
  const _TopicCard({
    required this.topicController,
    required this.onChanged,
    required this.onSuggestion,
  });

  final TextEditingController topicController;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSuggestion;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(eyebrow: '题材', title: '想练什么情境'),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          key: const Key('sentence-practice-topic'),
          controller: topicController,
          maxLength: sentencePracticeMaxTopicRunes,
          maxLines: 2,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(
            hintText: '可留空；例如：旅行住宿',
            helperText: '留空时优先使用当前学习词。',
          ),
          onChanged: onChanged,
        ),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (final suggestion in _topicSuggestions)
              ActionChip(
                label: Text(suggestion),
                onPressed: () => onSuggestion(suggestion),
              ),
          ],
        ),
      ],
    );
  }
}

class _DifficultyAndCountCard extends StatelessWidget {
  const _DifficultyAndCountCard({
    required this.state,
    required this.onDifficulty,
    required this.onQuestionCount,
  });

  final SentencePracticeConfigState state;
  final ValueChanged<SentencePracticeDifficulty> onDifficulty;
  final ValueChanged<int> onQuestionCount;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(eyebrow: '难度与题量', title: '控制练习强度'),
        const SizedBox(height: AppSpacing.md),
        Text('难度', style: AppType.label.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (final difficulty in SentencePracticeDifficulty.values)
              ChoiceChip(
                label: Text(difficulty.label),
                selected: state.config.difficulty == difficulty,
                onSelected: (_) => onDifficulty(difficulty),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        Text('题目数', style: AppType.label.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (
              var count = sentencePracticeMinQuestionCount;
              count <= sentencePracticeMaxQuestionCount;
              count++
            )
              ChoiceChip(
                label: Text('$count'),
                selected: state.config.questionCount == count,
                onSelected: (_) => onQuestionCount(count),
              ),
          ],
        ),
      ],
    );
  }
}

class _ModelReadinessCard extends StatelessWidget {
  const _ModelReadinessCard({
    required this.readiness,
    required this.onConfigure,
  });

  final AsyncValue<LlmTextReadiness> readiness;
  final VoidCallback onConfigure;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final value = readiness.valueOrNull;
    if (readiness.isLoading && value == null) {
      return Row(
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: AppSpacing.sm),
          Text(
            '正在检查文本模型…',
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
        ],
      );
    }
    if (value == LlmTextReadiness.ready) {
      return Row(
        children: [
          Icon(Icons.check_circle_outline, color: tokens.green),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              '文本模型已就绪',
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
          ),
        ],
      );
    }

    final message = value == LlmTextReadiness.unreadable
        ? '无法读取文本模型配置，请检查后重试。'
        : '生成练习前需要配置可用的文本模型和密钥。';
    return Container(
      decoration: BoxDecoration(
        color: tokens.paperMuted,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: tokens.line),
      ),
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, color: tokens.amber, size: 18),
              const SizedBox(width: AppSpacing.xs),
              Text('需要文本模型', style: AppType.label.copyWith(color: tokens.ink)),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(message, style: AppType.caption.copyWith(color: tokens.inkSoft)),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('sentence-practice-configure-model'),
              onPressed: onConfigure,
              icon: const Icon(Icons.tune, size: 18),
              label: const Text('配置文本模型'),
            ),
          ),
        ],
      ),
    );
  }
}

class _SetupErrorCard extends StatelessWidget {
  const _SetupErrorCard({required this.message});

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

String _modeLabel(SentencePracticeExerciseMode mode) {
  return switch (mode) {
    SentencePracticeExerciseMode.sentence => '造句',
    SentencePracticeExerciseMode.translation => '中译',
    SentencePracticeExerciseMode.mixed => '混合',
  };
}
