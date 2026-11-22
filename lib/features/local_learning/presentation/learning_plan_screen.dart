import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/state_views.dart';
import '../application/local_learning_providers.dart';
import '../data/learning_stats_repository.dart';
import '../domain/language_catalog.dart';
import '../domain/learning_errors.dart';
import '../domain/learning_models.dart';
import 'widgets/resource_material_selector.dart';

/// Edits the one current learning plan.
class LearningPlanScreen extends ConsumerWidget {
  const LearningPlanScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final languages = ref.watch(learningCatalogLanguagesProvider);
    final currentPlan = ref.watch(learningCurrentPlanProvider);

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => _leavePlan(context),
          icon: const Icon(Icons.arrow_back),
        ),
        title: const Text('修改学习计划'),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.lg,
                AppSpacing.lg,
                AppSpacing.md,
              ),
              child: Text(
                '选择语言并勾选一份或多份资源素材。'
                '修改后原有学习进度会按冻结日期保留。',
                style: AppType.body.copyWith(color: context.tokens.inkSoft),
              ),
            ),
            ...languages.when(
              loading: () => const [
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                  child: SkeletonCard(height: 320),
                ),
              ],
              error: (error, _) => [
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: ErrorView(
                    message: learningErrorCopy(error),
                    onRetry: () {
                      ref.read(learningCatalogBootstrapRetryProvider)();
                      ref.invalidate(learningCatalogLanguagesProvider);
                    },
                  ),
                ),
              ],
              data: (availableLanguages) => [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.lg,
                  ),
                  child: availableLanguages.isEmpty
                      ? const _MissingLanguagesCard()
                      : currentPlan.when(
                          loading: () => Column(
                            children: const [
                              SkeletonCard(height: 320),
                              SizedBox(height: AppSpacing.md),
                              LoadingHint(),
                            ],
                          ),
                          error: (error, _) => ErrorView(
                            message: learningErrorCopy(error),
                            onRetry: () {
                              ref.read(learningCatalogBootstrapRetryProvider)();
                              ref.invalidate(learningCurrentPlanProvider);
                            },
                          ),
                          data: (plan) => _PlanEditorCard(
                            key: ValueKey(
                              '${plan?.id ?? 'new'}:'
                              '${plan?.updatedAt.toIso8601String() ?? 'initial'}',
                            ),
                            initialPlan: plan,
                            availableLanguages: availableLanguages,
                          ),
                        ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MissingLanguagesCard extends StatelessWidget {
  const _MissingLanguagesCard();

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      spineColor: tokens.amber,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('还没有学习语言', style: AppType.headline.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '先添加一种学习语言，再导入资料并设置学习计划。',
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.lg),
          FilledButton.icon(
            key: const Key('plan-manage-languages'),
            onPressed: () => context.push('/learning/data/languages'),
            icon: const Icon(Icons.translate),
            label: const Text('前往语言管理'),
          ),
        ],
      ),
    );
  }
}

class _PlanEditorCard extends ConsumerStatefulWidget {
  const _PlanEditorCard({
    super.key,
    required this.initialPlan,
    required this.availableLanguages,
  });

  final LearningPlan? initialPlan;
  final List<LearningLanguage> availableLanguages;

  @override
  ConsumerState<_PlanEditorCard> createState() => _PlanEditorCardState();
}

class _PlanEditorCardState extends ConsumerState<_PlanEditorCard> {
  static const _countError = '每日新词数必须在 1–100 之间';

  late final TextEditingController _dailyCountController;
  String? _dailyCountError;
  bool _autoLanguageApplied = false;

  @override
  void initState() {
    super.initState();
    _dailyCountController = TextEditingController(
      text: '${widget.initialPlan?.dailyNewCount ?? 10}',
    );
  }

  @override
  void dispose() {
    _dailyCountController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final count = int.tryParse(_dailyCountController.text.trim());
    if (count == null || count < 1 || count > 100) {
      setState(() => _dailyCountError = _countError);
      return;
    }
    setState(() => _dailyCountError = null);

    final editorProvider = learningPlanEditorProvider(widget.initialPlan);
    final saved = await ref
        .read(editorProvider.notifier)
        .save(dailyNewCount: count);
    if (!mounted || saved == null) {
      return;
    }

    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('学习计划已保存')));
    _leavePlan(context);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final editorProvider = learningPlanEditorProvider(widget.initialPlan);
    final state = ref.watch(editorProvider);
    final controller = ref.read(editorProvider.notifier);

    final catalogLanguages = {
      for (final language in widget.availableLanguages)
        language.code: language.name,
    };
    final languageOptions = <String>{
      if (state.languageCode.isNotEmpty) state.languageCode,
      ...catalogLanguages.keys,
    }.toList(growable: false);

    if (widget.initialPlan == null &&
        !_autoLanguageApplied &&
        state.languageCode.isEmpty &&
        languageOptions.length == 1) {
      _autoLanguageApplied = true;
      final languageCode = languageOptions.single;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(editorProvider.notifier).selectLanguage(languageCode);
        }
      });
    }

    final materials = state.languageCode.isEmpty
        ? const AsyncValue<List<ResourceMaterialSummary>>.data([])
        : ref.watch(learningMaterialsForLanguageProvider(state.languageCode));
    final hasMaterials = (materials.asData?.value.length ?? 0) > 0;
    final hasSelection = state.materialIds.isNotEmpty;
    final scope = state.languageCode.isEmpty || !hasSelection
        ? null
        : ref.watch(learningPlanScopeProvider(state.draftPlan));

    return AppCard(
      spineColor: tokens.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(eyebrow: '当前计划', title: '筛选学习范围'),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '所有修改都会保存到同一个学习计划。'
            '已完成的复习记录和统计不会被清空。',
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.xl),
          KeyedSubtree(
            key: ValueKey('plan-language-${state.languageCode}'),
            child: DropdownButtonFormField<String>(
              key: const Key('plan-language'),
              initialValue: languageOptions.contains(state.languageCode)
                  ? state.languageCode
                  : null,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: '语言',
                hintText: '选择语言',
                errorText: state.languageError,
              ),
              items: [
                for (final language in languageOptions)
                  DropdownMenuItem<String>(
                    value: language,
                    child: Text(
                      catalogLanguages[language] ??
                          (presetLanguageName(language) ??
                              language.toUpperCase()),
                    ),
                  ),
              ],
              onChanged: state.busy
                  ? null
                  : (value) {
                      if (value != null) controller.selectLanguage(value);
                    },
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Text('资源素材', style: AppType.label.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          ResourceMaterialSelector(
            key: ValueKey('plan-materials-${state.languageCode}'),
            languageCode: state.languageCode,
            selectedIds: state.materialIds,
            onChanged: controller.selectMaterials,
            onNoMaterial: () => context.push('/learning/data'),
          ),
          if (state.languageCode.isNotEmpty &&
              hasMaterials &&
              !hasSelection) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              '至少选择一份资源素材',
              key: const Key('plan-material-required'),
              style: AppType.caption.copyWith(color: tokens.amberText),
            ),
          ],
          if (state.materialError != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              state.materialError!,
              style: AppType.caption.copyWith(color: tokens.redText),
            ),
          ],
          const SizedBox(height: AppSpacing.xl),
          TextField(
            key: const Key('daily-new-count'),
            controller: _dailyCountController,
            enabled: !state.busy,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: InputDecoration(
              labelText: '每日新词数',
              helperText: '范围 1–100，默认 10',
              errorText: _dailyCountError,
            ),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: AppSpacing.xl),
          _ScopePreview(scope: scope),
          if (state.saveError != null) ...[
            const SizedBox(height: AppSpacing.md),
            Text(
              state.saveError!,
              style: AppType.caption.copyWith(color: tokens.redText),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const Key('save-learning-plan'),
              onPressed: state.busy || !hasSelection ? null : _save,
              child: const Text('保存计划'),
            ),
          ),
        ],
      ),
    );
  }
}

void _leavePlan(BuildContext context) {
  final navigator = Navigator.of(context);
  if (navigator.canPop()) {
    navigator.maybePop();
  } else {
    context.go('/home');
  }
}

class _ScopePreview extends StatelessWidget {
  const _ScopePreview({required this.scope});

  final AsyncValue<LearningOverview>? scope;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final value = scope;
    if (value == null) {
      return Text(
        '选择资源素材后显示匹配范围',
        style: AppType.caption.copyWith(color: tokens.inkSoft),
      );
    }
    return value.when(
      loading: () =>
          const LinearProgressIndicator(key: Key('plan-scope-loading')),
      error: (error, _) => Text(
        '无法读取当前筛选范围，请稍后重试。',
        style: AppType.caption.copyWith(color: tokens.redText),
      ),
      data: (overview) {
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: tokens.primary.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('当前筛选', style: AppType.label.copyWith(color: tokens.ink)),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.lg,
                runSpacing: AppSpacing.sm,
                children: [
                  Text(
                    '${overview.totalCount} 个匹配单词',
                    key: const Key('plan-matching-count'),
                    style: AppType.body.copyWith(color: tokens.ink),
                  ),
                  Text(
                    '${overview.dueCount} 个待复习',
                    key: const Key('plan-due-count'),
                    style: AppType.body.copyWith(color: tokens.inkSoft),
                  ),
                ],
              ),
              if (overview.totalCount == 0) ...[
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: [
                    Icon(Icons.info_outline, size: 18, color: tokens.amber),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Text(
                        '当前筛选没有匹配单词',
                        style: AppType.caption.copyWith(
                          color: tokens.amberText,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
