import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';

/// The text-only 试演 tab: one sample line in, one character reply out.
class ConversationRoleAuditionView extends StatefulWidget {
  const ConversationRoleAuditionView({
    super.key,
    required this.disabledReason,
    required this.running,
    required this.text,
    required this.error,
    required this.onRun,
    this.showSettingsAction = false,
    this.onOpenSettings,
  });

  final String? disabledReason;
  final bool running;
  final String? text;
  final String? error;
  final ValueChanged<String> onRun;
  final bool showSettingsAction;
  final VoidCallback? onOpenSettings;

  @override
  State<ConversationRoleAuditionView> createState() =>
      _ConversationRoleAuditionViewState();
}

class _ConversationRoleAuditionViewState
    extends State<ConversationRoleAuditionView> {
  late final TextEditingController _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final disabledReason = widget.disabledReason?.trim();
    final auditionDisabled =
        disabledReason != null && disabledReason.isNotEmpty;
    final hasResult = widget.text != null || widget.error != null;
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('试演台词', style: AppType.headline.copyWith(color: tokens.ink)),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '说一句话，角色会用文字回你一段。',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
              if (auditionDisabled) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  disabledReason,
                  key: const Key('audition-disabled-reason'),
                  style: AppType.caption.copyWith(color: tokens.amberText),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              TextField(
                key: const Key('audition-input'),
                controller: _input,
                onChanged: (_) => setState(() {}),
                minLines: 2,
                maxLines: 4,
                maxLength: 300,
                decoration: const InputDecoration(
                  labelText: '输入一句话',
                  alignLabelWithHint: true,
                  hintText: '例如：你好，今天想聊点什么？',
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              FilledButton.icon(
                key: const Key('audition-run'),
                onPressed:
                    auditionDisabled ||
                        widget.running ||
                        _input.text.trim().isEmpty
                    ? null
                    : () => widget.onRun(_input.text.trim()),
                icon: widget.running
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        hasResult ? Icons.refresh : Icons.chat_bubble_outline,
                      ),
                label: Text(
                  widget.running
                      ? '生成中…'
                      : hasResult
                      ? '重新试演'
                      : '开始试演',
                ),
              ),
              if (widget.error != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  widget.error!,
                  style: AppType.caption.copyWith(color: tokens.redText),
                ),
                if (widget.showSettingsAction && widget.onOpenSettings != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const Key('audition-open-settings'),
                      onPressed: widget.onOpenSettings,
                      icon: const Icon(Icons.settings_outlined, size: 18),
                      label: const Text('前往设置'),
                    ),
                  ),
              ],
            ],
          ),
        ),
        if (widget.running) ...[
          const SizedBox(height: AppSpacing.md),
          const LinearProgressIndicator(),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '正在生成试演…',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
        if (widget.text != null) ...[
          const SizedBox(height: AppSpacing.md),
          AppCard(
            muted: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '角色回复',
                  style: AppType.eyebrow.copyWith(color: tokens.inkSoft),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  widget.text!,
                  key: const Key('audition-text'),
                  style: AppType.body.copyWith(color: tokens.ink),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
