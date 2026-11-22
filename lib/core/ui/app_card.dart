import 'package:flutter/material.dart';

import '../theme.dart';

/// The app's base surface: a paper card on the canvas, with an optional left
/// "spine" whose color carries state (the one recurring structural device).
class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(AppSpacing.lg),
    this.spineColor,
    this.muted = false,
    this.backgroundColor,
    this.borderColor,
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  /// When set, a 4px vertical bar is drawn down the left edge.
  final Color? spineColor;

  /// Uses the muted surface instead of the paper surface (for nested blocks).
  final bool muted;

  /// Optional surface override for selection and inline status states.
  final Color? backgroundColor;

  /// Optional border override; defaults to the hairline token.
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final background =
        backgroundColor ?? (muted ? tokens.paperMuted : tokens.paper);
    final card = Material(
      color: background,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        side: BorderSide(color: borderColor ?? tokens.line),
      ),
      child: InkWell(
        onTap: onTap,
        child: Stack(
          children: [
            // The spine is painted from the card's own size, so it works even
            // when the card sits in a list with unbounded height.
            if (spineColor != null)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 4,
                child: ColoredBox(color: spineColor!),
              ),
            Padding(padding: padding, child: child),
          ],
        ),
      ),
    );
    if (onTap == null) {
      return card;
    }
    return Semantics(button: true, container: true, child: card);
  }
}

/// A small eyebrow + title heading used to introduce a section.
class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    this.eyebrow,
    this.trailing,
  });

  final String title;
  final String? eyebrow;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (eyebrow != null) ...[
                Text(
                  eyebrow!.toUpperCase(),
                  style: AppType.eyebrow.copyWith(color: tokens.inkSoft),
                ),
                const SizedBox(height: AppSpacing.xs),
              ],
              Text(title, style: AppType.headline.copyWith(color: tokens.ink)),
            ],
          ),
        ),
        if (trailing != null) trailing!,
      ],
    );
  }
}
