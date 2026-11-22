import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../application/conversation_role_editor_controller.dart';

/// The 试演 tab: one sample line in, per-segment speech out, replayable.
/// Audition audio lives only in temporary files managed by the controller.
class ConversationRoleAuditionView extends StatefulWidget {
  const ConversationRoleAuditionView({
    super.key,
    required this.draftReady,
    required this.running,
    required this.segments,
    required this.playingSegmentIndex,
    required this.error,
    required this.onRun,
    required this.onPlaySegment,
    this.showSettingsAction = false,
    this.onOpenSettings,
  });

  final bool draftReady;
  final bool running;
  final List<RoleAuditionSegmentPlayback> segments;
  final int? playingSegmentIndex;
  final String? error;
  final ValueChanged<String> onRun;
  final ValueChanged<int> onPlaySegment;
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
    if (!widget.draftReady) {
      return ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          AppCard(
            child: Text(
              '请先生成角色初稿，再开始试演',
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
          ),
        ],
      );
    }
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
                '说一句话，角色会用它的声音和表演回一段给你。',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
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
                onPressed: widget.running || _input.text.trim().isEmpty
                    ? null
                    : () => widget.onRun(_input.text.trim()),
                icon: widget.running
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_arrow),
                label: Text(widget.running ? '生成中…' : '开始试演'),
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
        if (widget.segments.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          Text(
            '共 ${widget.segments.length} 段',
            style: AppType.eyebrow.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.sm),
          for (var index = 0; index < widget.segments.length; index++) ...[
            _AuditionSegmentCard(
              segment: widget.segments[index],
              playing: widget.playingSegmentIndex == index,
              onPlay: () => widget.onPlaySegment(index),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
        ],
      ],
    );
  }
}

class _AuditionSegmentCard extends StatelessWidget {
  const _AuditionSegmentCard({
    required this.segment,
    required this.playing,
    required this.onPlay,
  });

  final RoleAuditionSegmentPlayback segment;
  final bool playing;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      muted: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              segment.displayText,
              style: AppType.body.copyWith(color: tokens.ink),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          TextButton.icon(
            onPressed: onPlay,
            icon: Icon(playing ? Icons.graphic_eq : Icons.play_arrow, size: 18),
            label: Text(playing ? '正在播放' : '播放'),
          ),
        ],
      ),
    );
  }
}
