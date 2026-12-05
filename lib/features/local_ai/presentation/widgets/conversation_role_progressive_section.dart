import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';

/// A card-shaped disclosure that keeps optional role details out of the way.
///
/// The summary remains visible while collapsed; expanded content should use
/// plain group headings instead of nesting additional disclosure widgets.
class ConversationRoleProgressiveSection extends StatelessWidget {
  const ConversationRoleProgressiveSection({
    super.key,
    required this.title,
    required this.summary,
    required this.children,
    this.controller,
    this.initiallyExpanded = false,
    this.tileKey,
  });

  final String title;
  final String summary;
  final List<Widget> children;

  // The task-level public API predates Flutter's ExpansibleController rename.
  // ignore: deprecated_member_use
  final ExpansionTileController? controller;
  final bool initiallyExpanded;
  final Key? tileKey;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      padding: EdgeInsets.zero,
      child: ExpansionTile(
        key: tileKey,
        controller: controller,
        initiallyExpanded: initiallyExpanded,
        maintainState: false,
        tilePadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.sm,
        ),
        childrenPadding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        backgroundColor: tokens.paper,
        collapsedBackgroundColor: tokens.paper,
        iconColor: tokens.primary,
        collapsedIconColor: tokens.inkSoft,
        textColor: tokens.ink,
        collapsedTextColor: tokens.ink,
        shape: const Border(),
        collapsedShape: const Border(),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: AppType.headline.copyWith(color: tokens.ink)),
            const SizedBox(height: AppSpacing.xs),
            Text(
              summary,
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ],
        ),
        children: children,
      ),
    );
  }
}
