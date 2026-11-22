import 'package:flutter/material.dart';

import '../domain/enums.dart';
import '../theme.dart';
import 'format.dart';
import 'labels.dart';

/// A tinted pill. Color is passed in from a structural mapping (state, rating,
/// status) so the same word always wears the same color.
class Pill extends StatelessWidget {
  const Pill({
    super.key,
    required this.label,
    required this.color,
    this.icon,
    this.filled = false,
    this.dense = false,
  });

  final String label;
  final Color color;
  final IconData? icon;

  /// Solid fill (used for the active state); otherwise a soft tint.
  final bool filled;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final background = filled ? color : color.withValues(alpha: 0.12);
    final foreground = filled
        ? _onColor(color)
        : context.tokens.semanticTextFor(color);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: dense ? AppSpacing.sm : AppSpacing.md,
        vertical: dense ? 3 : 5,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: dense ? 12 : 14, color: foreground),
            const SizedBox(width: AppSpacing.xs),
          ],
          Text(
            label,
            style: (dense ? AppType.caption : AppType.label).copyWith(
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }

  static Color _onColor(Color background) {
    final darkInkContrast = _contrastRatio(AppTokens.inkOnLight, background);
    final whiteContrast = _contrastRatio(Colors.white, background);
    return whiteContrast >= darkInkContrast
        ? Colors.white
        : AppTokens.inkOnLight;
  }

  static double _contrastRatio(Color foreground, Color background) {
    final foregroundLuminance = foreground.computeLuminance();
    final backgroundLuminance = background.computeLuminance();
    final lighter = foregroundLuminance > backgroundLuminance
        ? foregroundLuminance
        : backgroundLuminance;
    final darker = foregroundLuminance > backgroundLuminance
        ? backgroundLuminance
        : foregroundLuminance;
    return (lighter + 0.05) / (darker + 0.05);
  }
}

class StateChip extends StatelessWidget {
  const StateChip(this.state, {super.key, this.filled = false});

  final CardState state;
  final bool filled;

  @override
  Widget build(BuildContext context) => Pill(
    label: state.label,
    color: cardStateColor(state, context.tokens),
    filled: filled,
    dense: true,
  );
}

class RatingChip extends StatelessWidget {
  const RatingChip(this.rating, {super.key});

  final Rating rating;

  @override
  Widget build(BuildContext context) => Pill(
    label: rating.label,
    color: ratingColor(rating, context.tokens),
    dense: true,
  );
}

/// Due chip: the memory interval made legible ("3 天后" / "已到期").
class DueChip extends StatelessWidget {
  const DueChip(this.dueAt, {super.key, this.now});

  final DateTime? dueAt;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final overdue = dueAt != null && dueAt!.isBefore(now ?? DateTime.now());
    return Pill(
      label: formatDue(dueAt, now: now),
      color: overdue ? tokens.red : tokens.inkSoft,
      icon: overdue ? Icons.notifications_active_outlined : Icons.schedule,
      dense: true,
    );
  }
}
