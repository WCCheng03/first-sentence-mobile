import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../domain/structured_chat.dart';

/// Independent scene card for a structured conversation. It is rendered above
/// the message bubbles (never as a normal message), starts expanded while the
/// scene is unconfirmed, and collapses when the persisted confirmation lands.
/// The user can always toggle it with `scene-card-toggle`.
class StructuredSceneCard extends StatefulWidget {
  const StructuredSceneCard({
    super.key,
    required this.scene,
    required this.confirmed,
    required this.showRetryOpening,
    this.onConfirm,
    this.onRetryOpening,
  });

  final StructuredChatScene scene;

  /// Whether the scene confirmation has been persisted.
  final bool confirmed;

  /// True only for the missing-opening recovery state of a confirmed
  /// assistant-first scene; retry otherwise stays hidden.
  final bool showRetryOpening;
  final VoidCallback? onConfirm;
  final VoidCallback? onRetryOpening;

  @override
  State<StructuredSceneCard> createState() => _StructuredSceneCardState();
}

class _StructuredSceneCardState extends State<StructuredSceneCard> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = !widget.confirmed;
  }

  @override
  void didUpdateWidget(covariant StructuredSceneCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Collapse once the persisted confirmation lands; re-entry with an
    // already-confirmed scene starts collapsed through initState.
    if (!oldWidget.confirmed && widget.confirmed) {
      _expanded = false;
    }
  }

  void _toggle() {
    setState(() => _expanded = !_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final scene = widget.scene;
    final userFirst = scene.openingParty == StructuredChatOpeningParty.user;
    return AppCard(
      key: const Key('structured-scene-card'),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.theater_comedy, size: 16, color: tokens.primary),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  '场景设定',
                  style: AppType.label.copyWith(fontSize: 14),
                ),
              ),
              IconButton(
                key: const Key('scene-card-toggle'),
                tooltip: _expanded ? '收起场景' : '展开场景',
                onPressed: _toggle,
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                iconSize: 20,
                icon: Icon(
                  _expanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                ),
              ),
            ],
          ),
          if (_expanded) ...[
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _field('情境', scene.situation),
                    _field('AI 角色', scene.assistantRole),
                    _field('你的角色', scene.userRole),
                    _field('目标', scene.goal),
                    _field('开场', userFirst ? '你先开口' : 'AI 先开口'),
                    if (userFirst && scene.userOpeningHint != null)
                      _field('开场提示', scene.userOpeningHint!),
                  ],
                ),
              ),
            ),
          ],
          if (!widget.confirmed && widget.onConfirm != null) ...[
            const SizedBox(height: AppSpacing.sm),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const Key('confirm-scene'),
                onPressed: widget.onConfirm,
                child: const Text('确认场景，开始对话'),
              ),
            ),
          ],
          if (widget.showRetryOpening && widget.onRetryOpening != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const Key('retry-opening'),
                onPressed: widget.onRetryOpening,
                icon: const Icon(Icons.refresh),
                label: const Text('重试 AI 开场'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _field(String label, String value) {
    final tokens = context.tokens;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              value,
              style: AppType.body.copyWith(fontSize: 13, height: 1.3),
            ),
          ),
        ],
      ),
    );
  }
}
