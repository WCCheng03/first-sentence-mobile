import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/diagnostics/diagnostics_providers.dart';
import '../../../core/io/device_file_gateway.dart';
import '../../../core/io/transfer_file_limits.dart';
import '../../../core/theme.dart';
import '../../../core/ui/state_views.dart';
import '../../local_ai/domain/llm_provider_models.dart';
import '../../local_learning/application/local_learning_providers.dart';
import '../../local_learning/domain/learning_models.dart';
import '../../local_learning/presentation/widgets/add_learning_language_dialog.dart';
import '../../local_learning/presentation/widgets/learning_language_picker_sheet.dart';
import '../application/generation_source_matcher.dart';
import '../application/learning_generation_preflight.dart';
import '../application/learning_generation_providers.dart';
import '../application/learning_generation_task_controller.dart';
import '../application/learning_generation_task_providers.dart';
import '../domain/generation_retry_policy.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/learning_material_models.dart';
import 'widgets/generation_source_match_sheet.dart';

/// Source-file entry for AI generation: model check, file pick and consent.
class LearningMaterialSourceScreen extends ConsumerWidget {
  const LearningMaterialSourceScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(learningGuestLlmProfileProvider);
    final tokens = context.tokens;

    return Scaffold(
      appBar: AppBar(title: const Text('AI 生成学习资料')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.xxl,
          ),
          children: [
            _ModelReadyBody(profile: profile),
            const SizedBox(height: AppSpacing.lg),
            Text(
              '文件内容会发送给当前文本模型；请勿上传包含敏感个人信息的文件。',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModelReadyBody extends ConsumerStatefulWidget {
  const _ModelReadyBody({required this.profile});

  final AsyncValue<LlmProfile?> profile;

  @override
  ConsumerState<_ModelReadyBody> createState() => _ModelReadyBodyState();
}

class _ModelReadyBodyState extends ConsumerState<_ModelReadyBody> {
  LearningLanguage? _selectedLanguage;
  bool _isPickingFile = false;
  bool _isPreparing = false;
  bool _isStarting = false;
  int _preparationRun = 0;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    if (widget.profile.isLoading && !widget.profile.hasValue) {
      return const LoadingView(message: '正在检查模型配置…');
    }
    final active = widget.profile.valueOrNull;
    if (active == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('请先配置文本模型', style: AppType.title.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '生成学习资料需要一个可用的文本模型。',
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.lg),
          FilledButton.icon(
            onPressed: () async {
              await context.push('/local-ai/settings');
              if (context.mounted) {
                ref.invalidate(learningGuestLlmProfileProvider);
              }
            },
            icon: const Icon(Icons.tune_outlined),
            label: const Text('前往 AI 服务设置'),
          ),
        ],
      );
    }

    final languagesAsync = ref.watch(learningCatalogLanguagesProvider);
    final languages = languagesAsync.valueOrNull ?? const <LearningLanguage>[];
    final explicitSelected =
        _selectedLanguage != null &&
            languages.any(
              (language) => language.code == _selectedLanguage!.code,
            )
        ? _selectedLanguage
        : null;
    final selected =
        explicitSelected ?? (languages.length == 1 ? languages.single : null);
    final autoSelected = explicitSelected == null && selected != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('从文件生成学习资料', style: AppType.title.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '支持 PDF、TXT 和 Markdown 文件',
          style: AppType.body.copyWith(color: tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '文件内容仅用于生成学习资料',
          style: AppType.body.copyWith(color: tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          '当前模型：${active.displayName}',
          style: AppType.caption.copyWith(color: tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.lg),
        Text('目标语言', style: AppType.label.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '只显示语言管理中已有的语言。所选语言会固定用于全部生成分段。',
          style: AppType.caption.copyWith(color: tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (languagesAsync.isLoading) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '正在读取语言目录…',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ] else if (languagesAsync.hasError) ...[
          Text(
            '无法读取语言目录。',
            style: AppType.body.copyWith(color: tokens.redText),
          ),
          const SizedBox(height: AppSpacing.xs),
          OutlinedButton.icon(
            onPressed: () {
              ref.read(learningCatalogBootstrapRetryProvider)();
              ref.invalidate(learningCatalogLanguagesProvider);
            },
            icon: const Icon(Icons.refresh_outlined),
            label: const Text('重试'),
          ),
        ] else if (languages.isEmpty) ...[
          Text(
            '语言目录为空。请先在语言管理中添加语言。',
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.sm),
          OutlinedButton.icon(
            key: const Key('manage-languages-for-generation'),
            onPressed: _addLanguage,
            icon: const Icon(Icons.translate),
            label: const Text('添加语言'),
          ),
        ] else if (languages.length == 1) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: tokens.primary.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${selected!.name} (${selected.code})',
                  style: AppType.title.copyWith(color: tokens.ink),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  autoSelected ? '已自动选择唯一语言' : '当前目标语言',
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
              ],
            ),
          ),
        ] else ...[
          OutlinedButton.icon(
            key: const Key('generate-learning-language'),
            onPressed: _isPickingFile || _isPreparing || _isStarting
                ? null
                : _chooseLanguage,
            icon: const Icon(Icons.translate),
            label: const Text('选择语言'),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        if (_isPickingFile) ...[
          const _LocalPreparationCard(
            key: Key('picking-file-state'),
            title: '正在读取所选文件…',
            description: '文件选择完成后会在本机读取，内容尚未发送。',
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        if (_isPreparing) ...[
          _LocalPreparationCard(onCancel: _cancelLocalPreparation),
          const SizedBox(height: AppSpacing.md),
        ],
        if (_isStarting) ...[
          const _LocalPreparationCard(
            key: Key('starting-generation-state'),
            title: '正在启动生成任务…',
            description: '正在加密保存任务并启动后台生成，请稍候。',
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        FilledButton.icon(
          key: const Key('pick-learning-material'),
          onPressed:
              selected == null || _isPickingFile || _isPreparing || _isStarting
              ? null
              : () => _pickAndConsent(context, active, selected),
          icon: const Icon(Icons.file_open_outlined),
          label: const Text('选择文件'),
        ),
        if (selected == null &&
            languages.isNotEmpty &&
            !languagesAsync.isLoading)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Text(
              '请先选择目标语言。',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ),
      ],
    );
  }

  Future<void> _chooseLanguage() async {
    final languages =
        ref.read(learningCatalogLanguagesProvider).valueOrNull ??
        const <LearningLanguage>[];
    if (languages.isEmpty) {
      return;
    }
    final selected = await showLearningLanguagePickerSheet(
      context: context,
      languages: languages,
      title: '选择目标语言',
      description: '生成提示词和所有分段都会使用该语言。',
      selected: _selectedLanguage,
      onCreateLanguage: () => showAddLearningLanguageDialog(context, ref),
    );
    if (!mounted || selected == null) {
      return;
    }
    setState(() => _selectedLanguage = selected);
  }

  Future<void> _addLanguage() async {
    final created = await showAddLearningLanguageDialog(context, ref);
    if (!mounted || created == null) {
      return;
    }
    setState(() => _selectedLanguage = created);
  }

  void _cancelLocalPreparation() {
    if (!_isPreparing) {
      return;
    }
    _preparationRun++;
    setState(() => _isPreparing = false);
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已取消本地准备')));
  }

  Future<void> _pickAndConsent(
    BuildContext context,
    LlmProfile active,
    LearningLanguage language,
  ) async {
    if (_isPickingFile || _isPreparing || _isStarting) {
      return;
    }

    final gateway = ref.read(learningMaterialFileGatewayProvider);
    final PickedDeviceFile? file;
    setState(() => _isPickingFile = true);
    try {
      file = await gateway.pickLearningMaterialFile();
    } on TransferFileTooLargeException catch (error, stackTrace) {
      ref
          .read(appDiagnosticsProvider)
          .record(error, stackTrace, source: 'learning-generation');
      if (context.mounted) {
        _showMessage(
          context,
          learningGenerationSafeMessage(
            LearningGenerationFailureKind.fileTooLarge,
          ),
        );
      }
      return;
    } on Object catch (error, stackTrace) {
      // Keep the raw error for diagnostics; the user only ever sees the
      // fixed safe copy.
      ref
          .read(appDiagnosticsProvider)
          .record(error, stackTrace, source: 'learning-generation');
      if (context.mounted) {
        _showMessage(
          context,
          learningGenerationSafeMessage(LearningGenerationFailureKind.unknown),
        );
      }
      return;
    } finally {
      if (mounted) {
        setState(() => _isPickingFile = false);
      }
    }
    if (file == null || !context.mounted) {
      return;
    }
    final selectedFile = file;

    final run = ++_preparationRun;
    setState(() => _isPreparing = true);
    try {
      final preflight = await ref
          .read(learningGenerationPreflightProvider)
          .prepare(selectedFile, language);
      if (!mounted || run != _preparationRun) {
        return;
      }
      setState(() => _isPreparing = false);

      final taskController = ref.read(
        learningGenerationTaskControllerProvider.notifier,
      );
      await taskController.bootstrap();
      if (!mounted || run != _preparationRun) {
        return;
      }

      final candidate = await ref
          .read(generationSourceMatcherProvider)
          .find(
            preflight: preflight,
            language: language,
            activeTask: ref.read(learningGenerationActiveTaskSnapshotProvider),
          );
      if (!context.mounted || run != _preparationRun) {
        return;
      }

      var regenerateWarning = false;
      if (candidate != null) {
        final matchDecision = await GenerationSourceMatchSheet.show(
          context,
          candidate,
        );
        if (!context.mounted || run != _preparationRun) {
          return;
        }
        switch (matchDecision) {
          case GenerationSourceMatchDecision.openExisting:
            _openExisting(candidate);
            return;
          case GenerationSourceMatchDecision.regenerate:
            regenerateWarning = true;
            break;
          case GenerationSourceMatchDecision.cancel:
          case null:
            return;
        }
      }

      final retryPreference = await _readRetryPreference();
      if (!context.mounted || run != _preparationRun) {
        return;
      }
      final consent = await showModalBottomSheet<GenerationConsentDecision>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (sheetContext) => _ConsentSheet(
          file: selectedFile,
          profile: active,
          language: language,
          preflight: preflight,
          initialNetworkAutoRetryEnabled: retryPreference,
          regenerateWarning: regenerateWarning,
          onNetworkAutoRetryChanged: _persistRetryPreference,
        ),
      );
      if (consent == null || !context.mounted) {
        return;
      }

      setState(() => _isStarting = true);
      // The confirmed value is used directly below. Preference persistence is
      // best-effort and must never delay the actual task start.
      unawaited(_persistRetryPreference(consent.networkAutoRetryEnabled));
      try {
        await _startAndHandleAlreadyActive(
          context: context,
          file: selectedFile,
          profile: active,
          language: language,
          retryPolicy: GenerationRetryPolicy(
            networkAutoRetryEnabled: consent.networkAutoRetryEnabled,
          ),
          onStartFinished: () {
            if (mounted && run == _preparationRun) {
              setState(() => _isStarting = false);
            }
          },
        );
      } finally {
        if (mounted && run == _preparationRun) {
          setState(() => _isStarting = false);
        }
      }
    } on LearningGenerationException catch (error) {
      if (context.mounted && run == _preparationRun) {
        _showMessage(context, error.safeMessage);
      }
    } on Object catch (error, stackTrace) {
      ref
          .read(appDiagnosticsProvider)
          .record(error, stackTrace, source: 'learning-generation');
      if (context.mounted && run == _preparationRun) {
        _showMessage(
          context,
          learningGenerationSafeMessage(LearningGenerationFailureKind.unknown),
        );
      }
    } finally {
      if (mounted && run == _preparationRun && _isPreparing) {
        setState(() => _isPreparing = false);
      }
    }
  }

  Future<bool> _readRetryPreference() async {
    try {
      return await ref
          .read(generationPreferencesRepositoryProvider)
          .readNetworkAutoRetryEnabled();
    } on Object {
      return true;
    }
  }

  Future<void> _persistRetryPreference(bool enabled) async {
    try {
      await ref
          .read(generationPreferencesRepositoryProvider)
          .writeNetworkAutoRetryEnabled(enabled);
    } on Object {
      // Preference persistence must not block starting the confirmed task.
    }
  }

  void _openExisting(GeneratedSourceCandidate candidate) {
    switch (candidate.type) {
      case GeneratedSourceCandidateType.importedPack:
        context.go('/learning/data');
        return;
      case GeneratedSourceCandidateType.activeTask:
        context.go('/learning/generate/progress');
        return;
      case GeneratedSourceCandidateType.readyDraft:
        context.go('/learning/generate/confirm');
        return;
    }
  }

  Future<void> _startAndHandleAlreadyActive({
    required BuildContext context,
    required PickedDeviceFile file,
    required LlmProfile profile,
    required LearningLanguage language,
    required GenerationRetryPolicy retryPolicy,
    VoidCallback? onStartFinished,
  }) async {
    final taskController = ref.read(
      learningGenerationTaskControllerProvider.notifier,
    );
    var result = await taskController.start(
      file: file,
      profile: profile,
      language: language,
      retryPolicy: retryPolicy,
    );
    onStartFinished?.call();
    if (!context.mounted) {
      return;
    }

    while (true) {
      switch (result) {
        case LearningGenerationStartResult.started:
          // Navigating straight to the progress screen is the start feedback;
          // a second snackbar here only duplicates it on the next page.
          _goToProgress(context);
          return;
        case LearningGenerationStartResult.alreadyActive:
          final choice = await _showActiveTaskDialog(context);
          if (!context.mounted) {
            return;
          }
          if (choice == null) {
            _showMessage(context, '已取消，当前任务保持不变');
            return;
          }
          if (choice == _ActiveTaskChoice.continueTask) {
            _goToProgress(context);
            return;
          }
          final discarded = await taskController.discardActiveTask();
          if (!context.mounted) {
            return;
          }
          if (!discarded) {
            _showMessage(context, '无法放弃当前任务，请稍后再试');
            return;
          }
          // A competing start can recreate an active task between discard and
          // this call. Loop back to an explicit choice instead of silently
          // leaving the source screen.
          result = await taskController.start(
            file: file,
            profile: profile,
            language: language,
            retryPolicy: retryPolicy,
          );
          onStartFinished?.call();
          if (!context.mounted) {
            return;
          }
          break;
        case LearningGenerationStartResult.failed:
          final failure = taskController.failure;
          _showMessage(
            context,
            failure?.safeMessage ??
                learningGenerationSafeMessage(
                  LearningGenerationFailureKind.unknown,
                ),
          );
          return;
      }
    }
  }

  void _showMessage(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _goToProgress(BuildContext context) {
    context.go('/learning/generate/progress');
  }
}

/// Explicit continuation choice for an already-active generation task.
enum _ActiveTaskChoice { continueTask, discard }

class GenerationConsentDecision {
  const GenerationConsentDecision({required this.networkAutoRetryEnabled});

  final bool networkAutoRetryEnabled;
}

class _LocalPreparationCard extends StatelessWidget {
  const _LocalPreparationCard({
    super.key,
    this.title = '正在本地准备资料…',
    this.description = '正在本地读取、校验并分段，文件内容尚未发送。',
    this.onCancel,
  });

  final String title;
  final String description;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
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
          Row(
            children: [
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(title, style: AppType.title.copyWith(color: tokens.ink)),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            description,
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          if (onCancel != null)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const Key('cancel-local-preparation'),
                onPressed: onCancel,
                child: const Text('取消准备'),
              ),
            ),
        ],
      ),
    );
  }
}

class _ConsentSheet extends StatefulWidget {
  const _ConsentSheet({
    required this.file,
    required this.profile,
    required this.language,
    required this.preflight,
    required this.initialNetworkAutoRetryEnabled,
    required this.onNetworkAutoRetryChanged,
    required this.regenerateWarning,
  });

  final PickedDeviceFile file;
  final LlmProfile profile;
  final LearningLanguage language;
  final LearningGenerationPreflightResult preflight;
  final bool initialNetworkAutoRetryEnabled;
  final Future<void> Function(bool enabled) onNetworkAutoRetryChanged;
  final bool regenerateWarning;

  @override
  State<_ConsentSheet> createState() => _ConsentSheetState();
}

class _ConsentSheetState extends State<_ConsentSheet> {
  late bool _networkAutoRetryEnabled;

  @override
  void initState() {
    super.initState();
    _networkAutoRetryEnabled = widget.initialNetworkAutoRetryEnabled;
  }

  void _setNetworkAutoRetry(bool enabled) {
    setState(() => _networkAutoRetryEnabled = enabled);
    unawaited(widget.onNetworkAutoRetryChanged(enabled));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final preflight = widget.preflight;
    final chunks = preflight.chunks.length;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '开始生成前请确认',
              style: AppType.headline.copyWith(color: tokens.ink),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              widget.file.fileName,
              style: AppType.title.copyWith(color: tokens.ink),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '文件类型：${_fileTypeLabel(widget.file.fileName)}',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '文件大小：${_formatFileSize(widget.file.bytes.length)}',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '当前模型：${widget.profile.displayName}',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '目标语言：${widget.language.name} (${widget.language.code})',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.md),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: tokens.primary.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '本地提取字符数：${preflight.source.text.length}',
                    style: AppType.body.copyWith(color: tokens.ink),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '分段数：$chunks',
                    style: AppType.body.copyWith(color: tokens.ink),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '正常至少 ${preflight.minimumModelRequests} 次模型请求'
                    '（每段 1 次提取单词；无词段落不再调用）',
                    style: AppType.body.copyWith(color: tokens.ink),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '极端上限约 ${preflight.maximumRequestsWithNetworkRetry} 次'
                    '（开启自动重试：每段 1 次提取 + 20 词 × 生成与校对'
                    ' + 网络重试；不含输出修复重试）；关闭自动重试时约 '
                    '${preflight.maximumRequestsWithoutNetworkRetry} 次'
                    '（每段 1 次提取 + 20 词 × 生成与校对；'
                    '不含输出修复重试）。',
                    style: AppType.body.copyWith(color: tokens.ink),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              '400/422 JSON-only 兼容回退和格式修复可能增加请求次数；'
              '实际计费由模型服务商决定。',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '文件内容将发送给当前文本模型分析，可能产生费用。'
              '请勿上传包含敏感个人信息的文件。',
              style: AppType.body.copyWith(color: tokens.ink),
            ),
            if (widget.regenerateWarning) ...[
              const SizedBox(height: AppSpacing.sm),
              Container(
                key: const Key('regenerate-warning'),
                width: double.infinity,
                padding: const EdgeInsets.all(AppSpacing.sm),
                decoration: BoxDecoration(
                  color: tokens.red.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: Text(
                  '重新生成会新增资料包；相同义项共享学习进度。',
                  style: AppType.caption.copyWith(color: tokens.redText),
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.sm),
            SwitchListTile(
              key: const Key('network-auto-retry-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('网络中断时自动重试'),
              subtitle: const Text('仅用于确定请求尚未发出的连接失败；每个分段最多自动重试 1 次。'),
              value: _networkAutoRetryEnabled,
              onChanged: _setNetworkAutoRetry,
            ),
            const SizedBox(height: AppSpacing.lg),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  key: const Key('generation-consent-cancel'),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                const SizedBox(width: AppSpacing.sm),
                FilledButton(
                  key: const Key('generation-consent-start'),
                  onPressed: () => Navigator.of(context).pop(
                    GenerationConsentDecision(
                      networkAutoRetryEnabled: _networkAutoRetryEnabled,
                    ),
                  ),
                  child: const Text('开始生成'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

String _fileTypeLabel(String fileName) {
  return switch (LearningMaterialKind.fromFileName(fileName)) {
    LearningMaterialKind.pdf => 'PDF',
    LearningMaterialKind.txt => 'TXT',
    LearningMaterialKind.markdown => 'Markdown',
    null => '未知',
  };
}

String _formatFileSize(int bytes) {
  const kib = 1024;
  const mib = 1024 * 1024;
  if (bytes >= mib) {
    return '${(bytes / mib).toStringAsFixed(1)} MiB';
  }
  if (bytes >= kib) {
    return '${(bytes / kib).toStringAsFixed(1)} KiB';
  }
  return '$bytes B';
}

Future<_ActiveTaskChoice?> _showActiveTaskDialog(BuildContext context) {
  return showDialog<_ActiveTaskChoice>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        title: const Text('已有进行中的生成任务'),
        content: const Text('当前正在后台生成学习资料。可以继续当前任务，或放弃后用新文件重新开始。'),
        actions: [
          TextButton(
            key: const Key('active-task-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            key: const Key('active-task-continue'),
            onPressed: () =>
                Navigator.of(dialogContext).pop(_ActiveTaskChoice.continueTask),
            child: const Text('继续当前任务'),
          ),
          FilledButton(
            key: const Key('active-task-discard'),
            onPressed: () =>
                Navigator.of(dialogContext).pop(_ActiveTaskChoice.discard),
            child: const Text('放弃并重新开始'),
          ),
        ],
      );
    },
  );
}
