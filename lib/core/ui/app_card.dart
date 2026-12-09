import 'package:flutter/material.dart';

import '../theme.dart';

/// The app's base surface: a paper card on the canvas.
class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(AppSpacing.lg),
    this.muted = false,
    this.backgroundColor,
    this.borderColor,
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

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
        child: Padding(padding: padding, child: child),
      ),
    );
    if (onTap == null) {
      return card;
    }
    return Semantics(button: true, container: true, child: card);
  }
}
