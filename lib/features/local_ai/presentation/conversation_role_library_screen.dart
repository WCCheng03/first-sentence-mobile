import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/state/app_data_change.dart';
import '../../../core/theme.dart';
import '../../../core/ui/destructive_action.dart';
import '../../../core/ui/state_views.dart';
import '../application/conversation_role_library_controller.dart';
import '../application/local_ai_providers.dart';
import '../domain/conversation_role.dart';
import '../domain/space_id.dart';
import 'widgets/conversation_role_card.dart';
import 'widgets/conversation_role_template_sheet.dart';

/// “对话角色” library: every MiMo role lives in one recency-ordered list with a
/// template-first creation sheet. The legacy voice library is no longer the
/// primary route — /local-ai/voice redirects here.
class ConversationRoleLibraryScreen extends ConsumerStatefulWidget {
  const ConversationRoleLibraryScreen({super.key, this.space});

  final SpaceId? space;

  @override
  ConsumerState<ConversationRoleLibraryScreen> createState() =>
      _ConversationRoleLibraryScreenState();
}

class _ConversationRoleLibraryScreenState
    extends ConsumerState<ConversationRoleLibraryScreen> {
  late final SpaceId _space;

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref
            .read(conversationRoleLibraryControllerProvider(_space).notifier)
            .load();
      }
    });
  }

  ConversationRoleLibraryController get _controller =>
      ref.read(conversationRoleLibraryControllerProvider(_space).notifier);

  Future<void> _openTemplateSheet() async {
    final request =
        await showModalBottomSheet<ConversationRoleQuickCreateRequest>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          builder: (_) => const ConversationRoleTemplateSheet(),
        );
    if (request == null || !mounted) {
      return;
    }
    // The sheet only gathers the input; the screen owns the editor push so the
    // library can await editor completion and refresh the list afterward.
    await context.push(
      Uri(
        path: conversationRoleEditorRoute,
        queryParameters: {
          'templateId': request.templateId,
          'styleId': request.styleId,
          'name': request.name,
          'brief': request.brief,
          'customIdentity': request.customIdentity,
          'customStyle': request.customStyle,
          'tab': 'audition',
        },
      ).toString(),
    );
    if (mounted) {
      await _controller.load();
    }
  }

  Future<void> _openEditor({
    required String roleId,
    bool audition = false,
  }) async {
    await context.push(
      Uri(
        path: conversationRoleEditorRoute,
        queryParameters: {'roleId': roleId, if (audition) 'tab': 'audition'},
      ).toString(),
    );
    if (mounted) {
      await _controller.load();
    }
  }

  Future<void> _confirmDelete(ConversationRole role) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除角色？'),
        content: Text(
          '将删除“${role.name}”及其未被使用的克隆样本。',
        ),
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
      await _controller.delete(role.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final state = ref.watch(conversationRoleLibraryControllerProvider(_space));
    ref.listen(conversationRoleLibraryControllerProvider(_space), (
      previous,
      next,
    ) {
      final error = next.errorMessage;
      // With no visible roles the load failure is shown inline with a retry
      // button; the snackbar is for action failures on a populated list.
      if (error != null &&
          error != previous?.errorMessage &&
          next.roles.isNotEmpty &&
          mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error)));
      }
    });

    ref.listen<int>(appDataRevisionProvider, (previous, next) {
      if (previous == null || previous == next) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        ref
            .read(conversationRoleLibraryControllerProvider(_space).notifier)
            .load();
      });
    });

    return Scaffold(
      appBar: AppBar(title: const Text('对话角色')),
      body: SafeArea(
        child: state.loading
            ? const LoadingView(message: '正在加载数据…')
            : (state.roles.isEmpty && state.errorMessage != null)
            ? _LoadErrorView(
                message: state.errorMessage!,
                onRetry: _controller.load,
              )
            : ListView(
                padding: const EdgeInsets.all(AppSpacing.lg),
                children: [
                  const _MimoOnlyRoleNotice(),
                  const SizedBox(height: AppSpacing.md),
                  FilledButton.icon(
                    onPressed: _openTemplateSheet,
                    icon: const Icon(Icons.add),
                    label: const Text('新建对话角色'),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  for (final role in state.roles) ...[
                    ConversationRoleCard(
                      key: Key('conversation-role-card-${role.id}'),
                      role: role,
                      onEdit: () => _openEditor(roleId: role.id),
                      onAudition: () =>
                          _openEditor(roleId: role.id, audition: true),
                      onDelete: state.roles.length <= 1
                          ? null
                          : () => _confirmDelete(role),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                  if (state.errorMessage != null)
                    Text(
                      state.errorMessage!,
                      style: AppType.body.copyWith(color: tokens.redText),
                    ),
                ],
              ),
      ),
    );
  }
}

class _MimoOnlyRoleNotice extends StatelessWidget {
  const _MimoOnlyRoleNotice();

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      key: const Key('conversation-role-mimo-only-notice'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: tokens.primary.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 18, color: tokens.primary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              '对话角色仅用于 MiMo。Fish Audio 对话直接使用参考音频，不使用角色。',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ),
        ],
      ),
    );
  }
}

class _LoadErrorView extends StatelessWidget {
  const _LoadErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, style: AppType.body.copyWith(color: tokens.redText)),
            const SizedBox(height: AppSpacing.md),
            OutlinedButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}
