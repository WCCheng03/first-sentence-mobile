import 'package:flutter/material.dart';

import '../theme.dart';

/// Lays out statistics in one row when there is room, and in two columns when
/// large text or a narrow width would make the labels collide.
class StatTileGrid extends StatelessWidget {
  const StatTileGrid({
    super.key,
    required this.children,
    this.spacing = AppSpacing.md,
  });

  final List<Widget> children;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) {
      return const SizedBox.shrink();
    }
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth;
        final columns = textScale >= 1.6 || available < 320
            ? 2
            : children.length;
        final width = (available - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: AppSpacing.md,
          children: [
            for (final child in children) SizedBox(width: width, child: child),
          ],
        );
      },
    );
  }
}

/// A single headline number with its label. Used in the progress overview.
class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.label,
    required this.value,
    this.accent,
    this.unit,
    this.onTap,
  });

  final String label;
  final String value;
  final Color? accent;
  final String? unit;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Flexible(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppType.display.copyWith(
                  color: accent ?? tokens.ink,
                  fontFeatures: AppType.numeric,
                ),
              ),
            ),
            if (unit != null) ...[
              const SizedBox(width: 2),
              Text(
                unit!,
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
            ],
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(label, style: AppType.caption.copyWith(color: tokens.inkSoft)),
      ],
    );
    if (onTap == null) return content;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        child: content,
      ),
    );
  }
}

/// Completion bar for the current plan.
///
/// `learned` is the filled portion; `mastered` is the solid core inside it, so
/// one bar answers "how far along" and "how solid" at once.
class CompletionBar extends StatelessWidget {
  const CompletionBar({
    super.key,
    required this.percent,
    required this.learned,
    required this.mastered,
    required this.total,
  });

  final double percent;
  final int learned;
  final int mastered;
  final int total;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final learnedFraction = total == 0
        ? 0.0
        : (learned / total).clamp(0.0, 1.0);
    final masteredFraction = total == 0
        ? 0.0
        : (mastered / total).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '${percent.toStringAsFixed(percent % 1 == 0 ? 0 : 1)}%',
              style: AppType.title.copyWith(
                color: tokens.ink,
                fontFeatures: AppType.numeric,
              ),
            ),
            Text(
              '已完成 · $learned / $total 词',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: SizedBox(
            height: 10,
            child: Stack(
              children: [
                Container(color: tokens.line),
                FractionallySizedBox(
                  widthFactor: learnedFraction,
                  child: Container(
                    color: tokens.primary.withValues(alpha: 0.4),
                  ),
                ),
                FractionallySizedBox(
                  widthFactor: masteredFraction,
                  child: Container(color: tokens.primary),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
