import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/state/app_data_change.dart';
import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/destructive_action.dart';
import '../../../core/ui/state_views.dart';
import '../application/llm_settings_controller.dart';
import '../application/local_ai_providers.dart';
import '../application/local_ai_home_controller.dart';
import '../domain/conversation_role.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import 'widgets/conversation_type_tag.dart';

enum _SessionMenuAction { rename, delete }

class LocalAiHomeScreen extends ConsumerStatefulWidget {
  const LocalAiHomeScreen({super.key, this.space});

  final SpaceId? space;

  @override
  ConsumerState<LocalAiHomeScreen> createState() => _LocalAiHomeScreenState();
}

class _LocalAiHomeScreenState extends ConsumerState<LocalAiHomeScreen> {
  late final SpaceId _space;
  bool _batchMode = false;
  final Set<String> _selectedSessionIds = {};

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(localAiHomeControllerProvider(_space).notifier).load();
        ref.read(llmSettingsControllerProvider(_space).notifier).load();
      }
    });
  }

  Future<void> _openConversation(String id) async {
    await context.push(
      '/local-ai/conversation?sessionId=${Uri.encodeQueryComponent(id)}',
    );
    if (mounted) {
      await ref.read(localAiHomeControllerProvider(_space).notifier).load();
    }
  }

  Future<void> _rename(LocalSession session) async {
    await showDialog<void>(
      context: context,
      builder: (context) => _RenameDialog(
        initialTitle: session.title,
        onSubmit: (title) => ref
            .read(localAiHomeControllerProvider(_space).notifier)
            .renameSession(session.id, title),
      ),
    );
  }

  Future<void> _delete(LocalSession session) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除对话？'),
        content: Text('将删除“${session.title}”及其本地音频缓存。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: destructiveFilledButtonStyle(context),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await ref
          .read(localAiHomeControllerProvider(_space).notifier)
          .deleteSession(session.id);
    }
  }

  void _toggleBatchMode() {
    setState(() {
      _batchMode = !_batchMode;
      _selectedSessionIds.clear();
    });
  }

  void _toggleSessionSelection(String sessionId) {
    setState(() {
      if (!_selectedSessionIds.remove(sessionId)) {
        _selectedSessionIds.add(sessionId);
      }
    });
  }

  void _selectAllSessions() {
    setState(() {
      final sessions = ref.read(localAiHomeControllerProvider(_space)).sessions;
      if (_selectedSessionIds.length == sessions.length) {
        _selectedSessionIds.clear();
      } else {
        _selectedSessionIds
          ..clear()
          ..addAll(sessions.map((session) => session.id));
      }
    });
  }

  Future<void> _deleteSelectedSessions() async {
    final count = _selectedSessionIds.length;
    if (count == 0) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('删除 $count 个对话？'),
        content: const Text('将删除选中的对话及其本地音频缓存，该操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('confirm-batch-delete'),
            style: destructiveFilledButtonStyle(context),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await ref
        .read(localAiHomeControllerProvider(_space).notifier)
        .deleteSessions(_selectedSessionIds);
    if (!mounted) {
      return;
    }
    setState(() {
      _batchMode = false;
      _selectedSessionIds.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final state = ref.watch(localAiHomeControllerProvider(_space));
    final readinessAsync = ref.watch(llmTextReadinessProvider(_space));
    final settingsState = ref.watch(llmSettingsControllerProvider(_space));
    ref.listen<int>(appDataRevisionProvider, (previous, next) {
      if (previous == null || previous == next) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        ref
            .read(localAiHomeControllerProvider(_space).notifier)
            .refreshFromDataChange();
      });
    });
    return Scaffold(
      backgroundColor: tokens.canvas,
      body: SafeArea(
        child: state.loading
            ? _buildLoadingSkeleton()
            : Column(
                children: [
                  Expanded(
                    child: RefreshIndicator(
                      onRefresh: ref
                          .read(localAiHomeControllerProvider(_space).notifier)
                          .load,
                      child: ListView.builder(
                        padding: const EdgeInsets.all(AppSpacing.lg),
                        itemCount: _itemCount(
                          state,
                          readinessAsync,
                          settingsState,
                        ),
                        itemBuilder: (context, index) {
                          final showVoiceHint = _showVoiceHint(
                            readinessAsync,
                            settingsState,
                          );
                          final startButtonIndex = 0;
                          final historyHeadingIndex =
                              startButtonIndex + (showVoiceHint ? 1 : 0) + 1;
                          final historyFirstIndex = historyHeadingIndex + 1;
                          final historyRowCount = state.sessions.isEmpty
                              ? 1
                              : state.sessions.length;
                          final errorIndex =
                              historyFirstIndex + historyRowCount;

                          if (index == startButtonIndex) {
                            return _buildStartButton(context, readinessAsync);
                          }
                          if (showVoiceHint && index == 1) {
                            return Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.md,
                              ),
                              child: _buildVoiceHint(),
                            );
                          }
                          if (index == historyHeadingIndex) {
                            return Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.md,
                                bottom: AppSpacing.md,
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '本地历史',
                                      style: AppType.headline,
                                    ),
                                  ),
                                  Text(
                                    '${state.sessions.length} 个会话',
                                    style: AppType.caption.copyWith(
                                      color: tokens.inkSoft,
                                    ),
                                  ),
                                  TextButton.icon(
                                    key: const Key('ai-home-batch-delete'),
                                    onPressed: state.sessions.isEmpty
                                        ? null
                                        : _toggleBatchMode,
                                    icon: const Icon(Icons.checklist, size: 18),
                                    label: Text(
                                      _batchMode ? '退出批量' : '批量删除',
                                      style: AppType.caption.copyWith(
                                        color: tokens.primary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }
                          if (index >= historyFirstIndex &&
                              index < historyFirstIndex + historyRowCount) {
                            final sessionIndex = index - historyFirstIndex;
                            if (state.sessions.isEmpty) {
                              return Padding(
                                padding: const EdgeInsets.only(
                                  top: AppSpacing.sm,
                                ),
                                child: Text(
                                  '还没有本地对话',
                                  style: AppType.body.copyWith(
                                    color: tokens.inkSoft,
                                  ),
                                ),
                              );
                            }
                            final session = state.sessions[sessionIndex];
                            return Padding(
                              padding: const EdgeInsets.only(
                                bottom: AppSpacing.sm,
                              ),
                              child: AppCard(
                                padding: EdgeInsets.zero,
                                child: _batchMode
                                    ? _batchHistoryTile(session)
                                    : _historyTile(session),
                              ),
                            );
                          }
                          if (index == errorIndex &&
                              state.errorMessage != null) {
                            return Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.sm,
                              ),
                              child: Text(
                                state.errorMessage!,
                                style: TextStyle(color: tokens.redText),
                              ),
                            );
                          }
                          return const SizedBox.shrink();
                        },
                      ),
                    ),
                  ),
                  if (_batchMode && state.sessions.isNotEmpty)
                    SafeArea(
                      top: false,
                      child: Container(
                        key: const Key('ai-home-batch-action-bar'),
                        padding: const EdgeInsets.all(AppSpacing.md),
                        decoration: BoxDecoration(
                          color: tokens.paper,
                          border: Border(top: BorderSide(color: tokens.line)),
                        ),
                        child: Row(
                          children: [
                            TextButton.icon(
                              key: const Key('ai-home-select-all'),
                              onPressed: _selectAllSessions,
                              icon: const Icon(Icons.select_all, size: 18),
                              label: Text(
                                _selectedSessionIds.length ==
                                        state.sessions.length
                                    ? '取消全选'
                                    : '全选',
                              ),
                            ),
                            const Spacer(),
                            FilledButton.icon(
                              key: const Key('ai-home-delete-selected'),
                              style: destructiveFilledButtonStyle(context),
                              onPressed: _selectedSessionIds.isEmpty
                                  ? null
                                  : _deleteSelectedSessions,
                              icon: const Icon(Icons.delete_outline, size: 18),
                              label: Text(
                                _selectedSessionIds.isEmpty
                                    ? '删除选中'
                                    : '删除 ${_selectedSessionIds.length} 个',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }

  /// Skeleton placeholder matching the page layout while sessions load, so
  /// the start card and history rows do not jump into place after loading.
  Widget _buildLoadingSkeleton() {
    return ListView(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        const SkeletonCard(height: 180),
        const SizedBox(height: AppSpacing.xl),
        const LoadingHint(key: Key('local-ai-home-loading-hint')),
        const SizedBox(height: AppSpacing.md),
        const SkeletonCard(height: 96),
        const SizedBox(height: AppSpacing.sm),
        const SkeletonCard(height: 96),
        const SizedBox(height: AppSpacing.sm),
        const SkeletonCard(height: 96),
      ],
    );
  }

  bool _showVoiceHint(
    AsyncValue<LlmTextReadiness> readiness,
    LlmSettingsState settings,
  ) {
    return readiness.valueOrNull == LlmTextReadiness.ready &&
        !settings.loading &&
        !settings.voiceConfigured;
  }

  int _itemCount(
    LocalAiHomeState state,
    AsyncValue<LlmTextReadiness> readiness,
    LlmSettingsState settings,
  ) {
    final historyRows = state.sessions.isEmpty ? 1 : state.sessions.length;
    return 1 +
        (_showVoiceHint(readiness, settings) ? 1 : 0) +
        1 +
        historyRows +
        (state.errorMessage == null ? 0 : 1);
  }

  Widget _buildStartButton(
    BuildContext context,
    AsyncValue<LlmTextReadiness> readiness,
  ) {
    final tokens = context.tokens;
    final unreadable = readiness.valueOrNull == LlmTextReadiness.unreadable;
    final busy = readiness.isLoading || unreadable;
    return OutlinedButton.icon(
      key: Key(
        readiness.valueOrNull == LlmTextReadiness.ready
            ? 'ai-home-start-new'
            : 'ai-home-config-cta',
      ),
      onPressed: readiness.valueOrNull == LlmTextReadiness.ready
          ? () => context.push('/local-ai/new')
          : busy
          ? null
          : _openSettings,
      style: OutlinedButton.styleFrom(
        backgroundColor: tokens.paper,
        minimumSize: const Size.fromHeight(52),
        side: BorderSide(color: tokens.line),
      ),
      icon: unreadable
          ? Icon(Icons.warning_amber_outlined, color: tokens.amber)
          : const Icon(Icons.add),
      label: Text(
        unreadable
            ? '无法确认 AI 配置，请检查设置'
            : readiness.valueOrNull == LlmTextReadiness.ready
            ? '开始新聊天'
            : readiness.isLoading
            ? '正在检查 AI 配置…'
            : '先配置 AI 服务',
        style: AppType.body.copyWith(color: tokens.ink),
      ),
    );
  }

  Widget _buildVoiceHint() {
    return AppCard(
      key: const Key('ai-home-voice-hint'),
      spineColor: context.tokens.amber,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('文字聊天可用，语音回复需配置 MiMo Key', style: AppType.body),
          const SizedBox(height: AppSpacing.xs),
          TextButton(
            key: const Key('ai-home-open-settings'),
            onPressed: _openSettings,
            child: const Text('去设置'),
          ),
        ],
      ),
    );
  }

  Future<void> _openSettings() async {
    await context.push('/local-ai/settings');
    if (!mounted) {
      return;
    }
    ref.invalidate(llmTextReadinessProvider(_space));
    await ref.read(llmSettingsControllerProvider(_space).notifier).load();
  }

  Widget _historyTile(LocalSession session) {
    final roleSnapshot = session.roleSnapshot;
    final roleLabel = roleSnapshot?.name ?? '旧版音色';
    return ListTile(
      isThreeLine: true,
      leading: CircleAvatar(child: Text(_roleInitial(roleSnapshot))),
      title: Text(session.title),
      subtitle: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ConversationTypeTag(
            label: session.mode == LocalChatMode.general ? '普通聊天' : '结构化',
          ),
          Text(roleLabel),
          Text(_timeLabel(session.updatedAt)),
        ],
      ),
      trailing: PopupMenuButton<_SessionMenuAction>(
        key: Key('history-more-${session.id}'),
        tooltip: '更多操作',
        onSelected: (action) {
          switch (action) {
            case _SessionMenuAction.rename:
              _rename(session);
            case _SessionMenuAction.delete:
              _delete(session);
          }
        },
        itemBuilder: (context) => [
          PopupMenuItem(
            key: Key('history-rename-${session.id}'),
            value: _SessionMenuAction.rename,
            child: const Text('重命名'),
          ),
          PopupMenuItem(
            key: Key('history-delete-${session.id}'),
            value: _SessionMenuAction.delete,
            child: Text('删除', style: TextStyle(color: context.tokens.redText)),
          ),
        ],
      ),
      onTap: () => _openConversation(session.id),
    );
  }

  Widget _batchHistoryTile(LocalSession session) {
    final selected = _selectedSessionIds.contains(session.id);
    return CheckboxListTile(
      key: Key('history-batch-${session.id}'),
      value: selected,
      onChanged: (_) => _toggleSessionSelection(session.id),
      controlAffinity: ListTileControlAffinity.leading,
      activeColor: context.tokens.primary,
      title: Text(session.title),
      subtitle: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ConversationTypeTag(
            label: session.mode == LocalChatMode.general ? '普通聊天' : '结构化',
          ),
          Text(_timeLabel(session.updatedAt)),
        ],
      ),
    );
  }

  String _roleInitial(ConversationRoleSnapshot? snapshot) {
    final name = snapshot?.name.trim();
    if (name == null || name.isEmpty) {
      return '旧';
    }
    return String.fromCharCode(name.runes.first);
  }

  String _timeLabel(DateTime value) {
    final local = value.toLocal();
    return '${local.month}/${local.day} ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initialTitle, required this.onSubmit});

  final String initialTitle;
  final Future<void> Function(String title) onSubmit;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialTitle,
  );
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final title = _controller.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '标题不能为空');
      return;
    }
    if (title.runes.length > 80) {
      setState(() => _error = '标题不能超过 80 个字');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSubmit(title);
      if (mounted) {
        Navigator.of(context).pop();
      }
    } on ArgumentError catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error.message?.toString() ?? '重命名失败，请重试';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '重命名失败，请重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('重命名对话'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(labelText: '标题', errorText: _error),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
