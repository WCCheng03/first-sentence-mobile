import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/database_snapshot_providers.dart';
import '../../../core/db/database_snapshot_service.dart';
import '../../../core/io/device_file_gateway_provider.dart';
import '../../../core/io/transfer_file_format.dart';
import '../../../core/io/transfer_file_limits.dart';
import '../../../core/theme.dart';
import '../../../core/ui/destructive_action.dart';
import '../../local_ai/application/local_ai_providers.dart';
import '../application/config_transfer_providers.dart';
import '../domain/config_transfer.dart';
import 'widgets/config_transfer_ui.dart';

const String _practiceRestoreCopy = '造句练习记录（会话、题目和尝试）';

/// Selects, previews, and restores a database snapshot.
class ConfigTransferImportScreen extends ConsumerStatefulWidget {
  const ConfigTransferImportScreen({super.key});

  @override
  ConsumerState<ConfigTransferImportScreen> createState() =>
      _ConfigTransferImportScreenState();
}

class _ConfigTransferImportScreenState
    extends ConsumerState<ConfigTransferImportScreen> {
  late final TextEditingController _passwordController;
  bool _importPartial = false;
  bool _snapshotKeyBusy = false;
  String? _pickError;
  Set<SnapshotSection> _snapshotSections = <SnapshotSection>{};

  @override
  void initState() {
    super.initState();
    _passwordController = TextEditingController();
    _passwordController.addListener(_onPasswordChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(databaseSnapshotControllerProvider.notifier).reset();
      }
    });
  }

  @override
  void dispose() {
    _passwordController.removeListener(_onPasswordChanged);
    _passwordController.clear();
    _passwordController.dispose();
    super.dispose();
  }

  void _onPasswordChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final snapshotState = ref.watch(databaseSnapshotControllerProvider);
    final preview = snapshotState.preview;
    final activeBusy = snapshotState.busy || _snapshotKeyBusy;
    final controlsLocked = !_importPartial || activeBusy;
    final passwordRequired =
        preview != null &&
        preview.hasEncryptedApiKeys &&
        (!_importPartial ||
            _snapshotSections.contains(SnapshotSection.aiServices));
    final passwordReady =
        !passwordRequired || _passwordController.text.trim().isNotEmpty;
    final canSubmit =
        preview != null &&
        !activeBusy &&
        passwordReady &&
        (!_importPartial || _snapshotSections.isNotEmpty);

    return Scaffold(
      appBar: AppBar(title: const Text('导入配置')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.xxl,
          ),
          children: [
            const TransferPageIntro(
              title: '导入本机数据',
              description: '选择数据库快照文件，确认内容范围后再恢复。',
            ),
            const SizedBox(height: AppSpacing.lg),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                key: const Key('import-pick-file'),
                onPressed: activeBusy ? null : _pickSnapshotFile,
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(activeBusy ? '正在预检…' : '选择数据库快照文件'),
              ),
            ),
            if (_pickError != null || snapshotState.errorMessage != null) ...[
              const SizedBox(height: AppSpacing.md),
              TransferStatusCard(
                message: _pickError ?? snapshotState.errorMessage ?? '',
                success: false,
              ),
            ],
            if (preview != null) ...[
              const SizedBox(height: AppSpacing.lg),
              TransferPreviewCard(
                title: '文件预览',
                fileName: preview.fileName,
                metaLines: [
                  '格式：数据库快照（.sqlite）',
                  '${_formatBytes(preview.byteLength)} · schema v'
                      '${preview.schemaVersion}',
                  if (preview.hasEncryptedApiKeys) 'API Key 受口令保护',
                ],
                sections: preview.availableSections
                    .map((section) => section.label)
                    .toList(),
              ),
              if (preview.excludedCloneVoiceCount > 0) ...[
                const SizedBox(height: AppSpacing.sm),
                Row(
                  key: const Key('import-clone-warning'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 20,
                      color: context.tokens.inkSoft,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        '快照中的 ${preview.excludedCloneVoiceCount} 个克隆音色'
                        '不会导入；本机克隆音色及音频会保留。',
                        style: AppType.body.copyWith(
                          color: context.tokens.inkSoft,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              if (preview.isCompleteConfiguration)
                TransferScopeSelector(
                  keyValue: 'import-scope-mode',
                  fullLabel: '完整配置',
                  partialLabel: '部分类别',
                  partial: _importPartial,
                  onChanged: activeBusy ? null : _setPartial,
                )
              else
                Text(
                  '此快照仅包含部分配置，将按清单恢复。',
                  key: const Key('import-partial-manifest-notice'),
                  style: AppType.body.copyWith(color: context.tokens.inkSoft),
                ),
              const SizedBox(height: AppSpacing.sm),
              for (final section in preview.availableSections)
                TransferSelectionCard(
                  keyValue: 'import-snapshot-section-${section.name}',
                  title: section.label,
                  description: _importPartial ? '恢复该类别的全部数据' : '完整配置恢复',
                  enabled: _snapshotSections.contains(section),
                  onChanged: controlsLocked
                      ? null
                      : (value) => setState(() {
                          if (value) {
                            _snapshotSections.add(section);
                          } else {
                            _snapshotSections.remove(section);
                          }
                        }),
                ),
              if (passwordRequired) ...[
                const SizedBox(height: AppSpacing.md),
                TransferPasswordField(
                  keyValue: 'import-config-api-key-password',
                  label: '解密口令',
                  controller: _passwordController,
                  helperText: '口令错误时整次导入会被取消。',
                ),
              ],
              if (_snapshotKeyBusy)
                const TransferProgressCard(
                  keyValue: 'import-key-progress',
                  message: '正在派生密钥，可能需要几秒',
                ),
            ],
            if (snapshotState.successMessage != null) ...[
              const SizedBox(height: AppSpacing.md),
              TransferStatusCard(
                message: snapshotState.successMessage!,
                success: true,
              ),
            ],
            if (preview != null) ...[
              const SizedBox(height: AppSpacing.lg),
              TransferActionButton(
                keyValue: 'import-snapshot-submit',
                label: _importPartial ? '恢复所选类别' : '恢复完整配置快照',
                busyLabel: '正在恢复…',
                icon: Icons.restore_outlined,
                busy: activeBusy,
                onPressed: canSubmit ? _confirmSnapshotRestore : null,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _pickSnapshotFile() async {
    setState(() => _pickError = null);
    try {
      final picked = await ref
          .read(transferFilePickerProvider)
          .pickTransferFile();
      if (picked == null || !mounted) return;

      ref.read(databaseSnapshotControllerProvider.notifier).reset();
      final format = detectTransferFileFormat(picked.bytes);
      if (format != TransferFileFormat.sqlite) {
        setState(() {
          _pickError = '配置迁移仅支持数据库快照文件。';
        });
        return;
      }
      if (!mounted) return;
      setState(() {
        _snapshotSections = <SnapshotSection>{};
      });
      final previewed = await ref
          .read(databaseSnapshotControllerProvider.notifier)
          .previewSnapshot(picked);
      if (!mounted || !previewed) return;
      final availableSections =
          ref
              .read(databaseSnapshotControllerProvider)
              .preview
              ?.availableSections ??
          const <SnapshotSection>{};
      setState(() {
        _importPartial = !isCompleteConfigurationScope(availableSections);
        _snapshotSections = Set<SnapshotSection>.of(availableSections);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _pickError = error is TransferFileTooLargeException
            ? error.toString()
            : '读取快照文件失败，请重试。';
      });
    }
  }

  void _setPartial(bool partial) {
    setState(() {
      final preview = ref.read(databaseSnapshotControllerProvider).preview;
      if (!partial && (preview == null || !preview.isCompleteConfiguration)) {
        _importPartial = true;
        return;
      }
      _importPartial = partial;
      final availableSections =
          ref
              .read(databaseSnapshotControllerProvider)
              .preview
              ?.availableSections ??
          const <SnapshotSection>{};
      _snapshotSections = Set<SnapshotSection>.of(availableSections);
    });
  }

  Future<void> _confirmSnapshotRestore() async {
    setState(() => _pickError = null);
    final preview = ref.read(databaseSnapshotControllerProvider).preview;
    if (preview == null) return;
    final space = ref.read(spaceIdProvider);
    final sections = _importPartial
        ? _snapshotSections.intersection(preview.availableSections)
        : <SnapshotSection>{};
    if (_importPartial && sections.isEmpty) return;

    final restoresApiKeys =
        !_importPartial || sections.contains(SnapshotSection.aiServices);
    var previousKeyProfileIds = const <String>{};
    if (restoresApiKeys) {
      try {
        previousKeyProfileIds = await ref
            .read(configTransferServiceProvider)
            .snapshotApiKeyProfileIds(space);
      } on Object {
        setState(() => _pickError = '读取本机 API Key 配置失败，请重试。');
        return;
      }
    }
    final needsPassword = preview.hasEncryptedApiKeys && restoresApiKeys;
    final envelope = preview.encryptedApiKeyEnvelopeJson;
    String? password;
    if (needsPassword && envelope != null) {
      password = _passwordController.text.trim();
      if (password.isEmpty) {
        setState(() => _pickError = '请输入 API Key 解密口令。');
        return;
      }
      _passwordController.clear();
      setState(() => _snapshotKeyBusy = true);
      try {
        await ref
            .read(configTransferServiceProvider)
            .decryptApiKeysFromSnapshot(envelope, password: password);
      } on Object {
        if (!mounted) return;
        setState(() {
          _pickError = 'API Key 解密失败，请检查口令或文件是否损坏。';
        });
        return;
      } finally {
        if (mounted) setState(() => _snapshotKeyBusy = false);
      }
    }

    final restoreLabels = sections
        .map(
          (section) => section == SnapshotSection.learningMaterials
              ? '${section.label}，并同时替换$_practiceRestoreCopy'
              : section.label,
        )
        .join('、');
    final confirmed = await _confirm(
      title: _importPartial ? '确认恢复所选类别' : '确认恢复完整配置',
      message: _importPartial
          ? '将完全替换 $restoreLabels，操作无法撤销。'
          : '将覆盖五项非聊天配置；“学习资料与进度”会同时替换'
                '$_practiceRestoreCopy；本机聊天记录和语音音频会保留。操作无法撤销。',
      confirmLabel: _importPartial ? '确认恢复类别' : '确认覆盖配置',
      key: 'import-snapshot-confirm',
    );
    if (!confirmed || !mounted) return;

    final controller = ref.read(databaseSnapshotControllerProvider.notifier);
    setState(() => _snapshotKeyBusy = restoresApiKeys);
    var restoredSuccessfully = false;
    String? keyErrorMessage;
    try {
      final restored = _importPartial
          ? await controller.restorePreviewedPartialSnapshot(sections)
          : await controller.restorePreviewedFullSnapshot();
      if (!restored) return;
      await ref
          .read(localAiSnapshotRepairerProvider)
          .repairAfterImport(
            _importPartial ? sections : preview.availableSections,
            sourceLackedFishVoicesTable: preview.sourceLackedFishVoicesTable,
          );
      restoredSuccessfully = true;
      ref.invalidate(configTransferServiceProvider);

      if (restoresApiKeys) {
        try {
          final configService = ref.read(configTransferServiceProvider);
          await configService.clearApiKeysForSnapshot(
            space,
            profileIds: previousKeyProfileIds,
          );
          final keys = envelope == null
              ? const TransferApiKeys()
              : await configService.decryptApiKeysFromSnapshot(
                  envelope,
                  password: password!,
                );
          await configService.restoreApiKeysForSnapshot(
            space,
            keys: keys,
            mode: TransferConflictMode.replaceCategory,
          );
        } on Object catch (error) {
          keyErrorMessage =
              error is ConfigTransferServiceException &&
                  error.code ==
                      ConfigTransferServiceException.apiKeyStorageFailedCode
              ? '数据库已恢复，但 API Key 写入失败。'
              : '快照已恢复，但 API Key 处理失败。';
        }
      }
    } on Object {
      if (!mounted) return;
      setState(() {
        _pickError = '快照恢复失败，请重试。';
      });
    } finally {
      if (mounted) setState(() => _snapshotKeyBusy = false);
    }

    if (!restoredSuccessfully || !mounted) return;
    try {
      await ref.read(configTransferPostImportRefreshProvider)();
    } on Object {
      if (keyErrorMessage == null && mounted) {
        setState(() => _pickError = '数据库已恢复，但刷新失败。');
      }
    }
    if (keyErrorMessage != null && mounted) {
      setState(() => _pickError = keyErrorMessage);
    }
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String confirmLabel,
    required String key,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: Key(key),
            style: destructiveFilledButtonStyle(dialogContext),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
