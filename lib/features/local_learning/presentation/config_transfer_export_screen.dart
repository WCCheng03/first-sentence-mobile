import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/database_snapshot_providers.dart';
import '../../../core/db/database_snapshot_service.dart';
import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../local_ai/application/local_ai_providers.dart';
import '../application/config_transfer_providers.dart';
import 'widgets/config_transfer_ui.dart';

/// Exports a database snapshot with an optional category subset.
class ConfigTransferExportScreen extends ConsumerStatefulWidget {
  const ConfigTransferExportScreen({super.key});

  @override
  ConsumerState<ConfigTransferExportScreen> createState() =>
      _ConfigTransferExportScreenState();
}

class _ConfigTransferExportScreenState
    extends ConsumerState<ConfigTransferExportScreen> {
  late final TextEditingController _apiKeyPasswordController;
  late final TextEditingController _apiKeyPasswordConfirmationController;
  final Set<_ExportDetail> _expandedDetails = <_ExportDetail>{};
  Set<SnapshotSection> _snapshotSections = Set<SnapshotSection>.of(
    configurationSnapshotSections,
  );
  _ExportScope _scope = _ExportScope.all;
  bool _includeApiKeys = false;
  int? _cloneVoiceCount;
  String? _cloneVoiceCountError;
  bool _loadingCloneVoiceCount = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadCloneVoiceCount();
    });
    _apiKeyPasswordController = TextEditingController();
    _apiKeyPasswordConfirmationController = TextEditingController();
    _apiKeyPasswordController.addListener(_onPasswordChanged);
    _apiKeyPasswordConfirmationController.addListener(_onPasswordChanged);
  }

  Future<void> _loadCloneVoiceCount() async {
    if (mounted) {
      setState(() {
        _loadingCloneVoiceCount = true;
        _cloneVoiceCountError = null;
      });
    }
    try {
      final count = await ref
          .read(databaseSnapshotServiceProvider)
          .countCloneVoicesForExport();
      if (mounted) {
        setState(() {
          _cloneVoiceCount = count;
          _loadingCloneVoiceCount = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingCloneVoiceCount = false;
          _cloneVoiceCountError = '无法统计本机克隆音色，请重试。';
        });
      }
    }
  }

  @override
  void dispose() {
    _apiKeyPasswordController.removeListener(_onPasswordChanged);
    _apiKeyPasswordConfirmationController.removeListener(_onPasswordChanged);
    _apiKeyPasswordController.clear();
    _apiKeyPasswordConfirmationController.clear();
    _apiKeyPasswordController.dispose();
    _apiKeyPasswordConfirmationController.dispose();
    super.dispose();
  }

  void _onPasswordChanged() {
    if (mounted) setState(() {});
  }

  bool get _exportPartial => _scope == _ExportScope.partial;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(databaseSnapshotControllerProvider);
    final tokens = context.tokens;
    final password = _apiKeyPasswordController.text.trim();
    final confirmation = _apiKeyPasswordConfirmationController.text.trim();
    final passwordRequired = _includeApiKeysForActiveScope;
    final passwordValid =
        !passwordRequired || (password.length >= 8 && password == confirmation);
    final canSubmit =
        !state.busy &&
        !_loadingCloneVoiceCount &&
        _cloneVoiceCount != null &&
        _cloneVoiceCountError == null &&
        (!_exportPartial || _snapshotSections.isNotEmpty) &&
        passwordValid;

    return Scaffold(
      appBar: AppBar(title: const Text('导出配置')),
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
              title: '导出本机数据',
              description: '选择导出范围并生成数据库快照；文件只在本机生成。',
            ),
            const SizedBox(height: AppSpacing.lg),
            Text('导出范围', style: AppType.headline.copyWith(color: tokens.ink)),
            const SizedBox(height: AppSpacing.md),
            TransferScopeSelector(
              keyValue: 'export-scope-mode',
              partial: _exportPartial,
              onChanged: state.busy ? null : _setPartial,
            ),
            const SizedBox(height: AppSpacing.lg),
            Text('导出方式', style: AppType.headline.copyWith(color: tokens.ink)),
            const SizedBox(height: AppSpacing.sm),
            _buildMethodDisplay(),
            const SizedBox(height: AppSpacing.lg),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '导出内容',
                    key: const Key('export-content-heading'),
                    style: AppType.headline.copyWith(color: tokens.ink),
                  ),
                ),
                Text(
                  '${_exportPartial ? _snapshotSections.length : configurationSnapshotSections.length} / '
                  '${configurationSnapshotSections.length} 类',
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            if (_exportPartial)
              _buildPartialContent(state.busy)
            else
              _buildFullSummary(state.busy),
            const SizedBox(height: AppSpacing.md),
            _buildCloneExclusionSummary(),
            if (state.busy)
              const TransferProgressCard(
                keyValue: 'export-key-progress',
                message: '正在派生密钥，可能需要几秒',
              ),
            if (state.errorMessage != null) ...[
              const SizedBox(height: AppSpacing.md),
              TransferStatusCard(message: state.errorMessage!, success: false),
            ] else if (state.successMessage != null) ...[
              const SizedBox(height: AppSpacing.md),
              TransferStatusCard(message: state.successMessage!, success: true),
            ],
            const SizedBox(height: AppSpacing.lg),
            TransferActionButton(
              keyValue: 'export-submit',
              label: '导出数据库快照',
              busyLabel: '正在导出…',
              icon: Icons.storage_outlined,
              busy: state.busy,
              onPressed: canSubmit ? _exportSnapshot : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMethodDisplay() {
    final tokens = context.tokens;
    return AppCard(
      child: Row(
        children: [
          Icon(Icons.storage_outlined, color: tokens.primary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('DB', style: AppType.headline.copyWith(color: tokens.ink)),
                Text(
                  '数据库配置快照，不含聊天记录和语音音频',
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCloneExclusionSummary() {
    if (_loadingCloneVoiceCount) {
      return const TransferProgressCard(
        keyValue: 'export-clone-count-loading',
        message: '正在统计将排除的克隆音色',
      );
    }
    final error = _cloneVoiceCountError;
    if (error != null) {
      return AppCard(
        key: const Key('export-clone-count-error'),
        child: Row(
          children: [
            Expanded(
              child: Text(
                error,
                style: AppType.body.copyWith(color: context.tokens.redText),
              ),
            ),
            TextButton(
              onPressed: _loadCloneVoiceCount,
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    final count = _cloneVoiceCount ?? 0;
    return AppCard(
      key: const Key('export-clone-exclusion'),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.content_copy_outlined, color: context.tokens.primary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '将排除 $count 个克隆音色',
                  style: AppType.body.copyWith(
                    color: context.tokens.ink,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '克隆音频不会包含在快照中，导入时会保留本机克隆声音及音频。',
                  style: AppType.caption.copyWith(
                    color: context.tokens.inkSoft,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFullSummary(bool activeBusy) {
    final tokens = context.tokens;
    return AppCard(
      key: const Key('export-full-summary'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.done_all, size: 20, color: tokens.primary),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  '将导出全部配置内容',
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '包含当前数据库的全部配置类别。',
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.sm),
          SwitchListTile(
            key: const Key('export-include-api-keys'),
            contentPadding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            controlAffinity: ListTileControlAffinity.leading,
            value: _includeApiKeys,
            onChanged: activeBusy ? null : _setIncludeApiKeys,
            title: const Text('包含 API Key'),
            subtitle: const Text('默认不包含；导出时使用你设置的口令加密。'),
          ),
          if (_includeApiKeys) _buildApiKeyPasswordFields(),
        ],
      ),
    );
  }

  Widget _buildPartialContent(bool activeBusy) {
    return AppCard(
      key: const Key('export-partial-content'),
      child: Column(
        children: [
          for (
            var index = 0;
            index < configurationSnapshotSections.length;
            index++
          ) ...[
            _buildSnapshotCategoryRow(
              configurationSnapshotSections[index],
              activeBusy,
            ),
            if (index < configurationSnapshotSections.length - 1)
              const Divider(height: 1),
          ],
        ],
      ),
    );
  }

  Widget _buildSnapshotCategoryRow(SnapshotSection section, bool activeBusy) {
    final showApiKeys = section == SnapshotSection.aiServices;
    final enabled = _snapshotSections.contains(section);
    return TransferCategoryRow(
      title: section.label,
      description: _snapshotDescription(section),
      value: enabled,
      controlKey: Key('snapshot-section-${section.name}'),
      onChanged: activeBusy
          ? null
          : (selected) => setState(() {
              if (selected) {
                _snapshotSections.add(section);
              } else {
                _snapshotSections.remove(section);
                if (showApiKeys) {
                  _includeApiKeys = false;
                  _clearApiKeyPassword();
                }
              }
            }),
      details: showApiKeys && enabled ? _buildApiKeyDetails(activeBusy) : null,
      expanded:
          showApiKeys &&
          enabled &&
          _expandedDetails.contains(_ExportDetail.aiServices),
      expandKey: showApiKeys ? const Key('export-expand-ai-services') : null,
      onExpansionChanged: showApiKeys && enabled && !activeBusy
          ? () => _toggleDetail(_ExportDetail.aiServices)
          : null,
    );
  }

  Widget _buildApiKeyDetails(bool activeBusy) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const Key('export-include-api-keys'),
          contentPadding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          controlAffinity: ListTileControlAffinity.leading,
          value: _includeApiKeys,
          onChanged: activeBusy ? null : _setIncludeApiKeys,
          title: const Text('包含 API Key'),
          subtitle: const Text('默认不包含；导出时使用你设置的口令加密。'),
        ),
        if (_includeApiKeys) _buildApiKeyPasswordFields(),
      ],
    );
  }

  Widget _buildApiKeyPasswordFields() {
    final confirmation = _apiKeyPasswordConfirmationController.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TransferPasswordField(
          keyValue: 'export-config-api-key-password',
          label: '加密口令',
          controller: _apiKeyPasswordController,
          helperText: '至少 8 个字符；口令错误将无法还原 API Key。',
        ),
        const SizedBox(height: AppSpacing.sm),
        TransferPasswordField(
          keyValue: 'export-config-api-key-password-confirm',
          label: '确认加密口令',
          controller: _apiKeyPasswordConfirmationController,
          errorText:
              confirmation.isNotEmpty &&
                  confirmation != _apiKeyPasswordController.text.trim()
              ? '两次输入的口令不一致。'
              : null,
        ),
      ],
    );
  }

  bool get _includeApiKeysForActiveScope =>
      _includeApiKeys &&
      (!_exportPartial ||
          _snapshotSections.contains(SnapshotSection.aiServices));

  String _snapshotDescription(SnapshotSection section) {
    return switch (section) {
      SnapshotSection.learningMaterials => '资料、计划、进度和提醒设置',
      SnapshotSection.languageCatalog => '语言目录',
      SnapshotSection.aiServices => '模型配置和当前启用模型',
      SnapshotSection.conversationRoles => '角色定义与管理',
      SnapshotSection.voicePreferences => '预设覆盖和启用音色',
      SnapshotSection.chatRecords => '聊天会话与消息记录',
    };
  }

  void _setPartial(bool partial) {
    setState(() {
      _scope = partial ? _ExportScope.partial : _ExportScope.all;
      _expandedDetails.clear();
      if (partial) {
        _snapshotSections = Set<SnapshotSection>.of(
          configurationSnapshotSections,
        );
        _expandedDetails.add(_ExportDetail.aiServices);
      }
    });
  }

  void _setIncludeApiKeys(bool include) {
    if (!include) _clearApiKeyPassword();
    setState(() => _includeApiKeys = include);
  }

  void _clearApiKeyPassword() {
    _apiKeyPasswordController.clear();
    _apiKeyPasswordConfirmationController.clear();
  }

  void _toggleDetail(_ExportDetail detail) {
    setState(() {
      if (!_expandedDetails.add(detail)) {
        _expandedDetails.remove(detail);
      }
    });
  }

  Future<void> _exportSnapshot() async {
    final includeApiKeys = _includeApiKeysForActiveScope;
    final password = _apiKeyPasswordController.text;
    final confirmation = _apiKeyPasswordConfirmationController.text;
    if (includeApiKeys &&
        (password.trim().length < 8 ||
            confirmation.trim() != password.trim())) {
      throw const FormatException('export password is invalid');
    }
    _clearApiKeyPassword();
    await ref
        .read(databaseSnapshotControllerProvider.notifier)
        .exportSnapshot(
          sections: _exportPartial
              ? Set<SnapshotSection>.unmodifiable(_snapshotSections)
              : null,
          prepareEncryptedApiKeys: () async {
            if (!includeApiKeys) return null;
            return ref
                .read(configTransferServiceProvider)
                .encryptApiKeysForSnapshot(
                  ref.read(spaceIdProvider),
                  password: password,
                );
          },
        );
  }
}

enum _ExportDetail { aiServices }

enum _ExportScope { all, partial }
