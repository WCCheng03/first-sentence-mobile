import 'package:flutter/material.dart';

import '../theme.dart';
import 'app_card.dart';

/// Shared loading / error / empty states so every screen fails and empties the
/// same way. Errors always surface the `requestId` — it is the thread that ties
/// a client failure to a server log line.

class LoadingView extends StatelessWidget {
  const LoadingView({super.key, this.message = '加载中…'});

  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
          const SizedBox(height: AppSpacing.md),
          Text(message, style: AppType.body.copyWith(color: tokens.inkSoft)),
        ],
      ),
    );
  }
}

/// Inline "loading data" hint shown next to or under skeleton placeholders.
class LoadingHint extends StatelessWidget {
  const LoadingHint({super.key, this.message = '正在加载数据…'});

  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        const SizedBox(width: AppSpacing.sm),
        Flexible(
          child: Text(
            message,
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
        ),
      ],
    );
  }
}

/// Inline footer spinner for "load more" pagination.
class LoadingMoreView extends StatelessWidget {
  const LoadingMoreView({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: tokens.inkSoft,
          ),
        ),
      ),
    );
  }
}

class ErrorView extends StatelessWidget {
  const ErrorView({
    super.key,
    required this.message,
    this.requestId,
    this.onRetry,
    this.retryLabel = '重试',
    this.upgradeRequired = false,
    this.hint,
  });

  final String message;
  final String? requestId;
  final VoidCallback? onRetry;
  final String retryLabel;

  /// True when the failure is the server retiring the API version this build
  /// speaks (HTTP 410). Retrying such a request can never succeed until the app
  /// is upgraded, so the retry button is dropped rather than offered and failing
  /// again — [onRetry] is deliberately ignored in that case.
  final bool upgradeRequired;

  /// What the user can do about it, in the app's own words.
  ///
  /// For failures whose message states a fact but not a next step — a used-up quota is the one
  /// today — the server's text alone leaves the user with nothing to press. Kept separate from
  /// [message] so the server's wording stays verbatim and this can say what the app expects the
  /// user to do about it.
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  upgradeRequired
                      ? Icons.system_update_alt
                      : Icons.error_outline,
                  size: 32,
                  color: upgradeRequired ? tokens.primary : tokens.red,
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: AppType.body.copyWith(color: tokens.ink),
                ),
                if (hint != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    hint!,
                    textAlign: TextAlign.center,
                    style: AppType.caption.copyWith(color: tokens.inkSoft),
                  ),
                ],
                if (upgradeRequired) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    '当前客户端版本已停止服务，请升级到最新版本后重试。',
                    textAlign: TextAlign.center,
                    style: AppType.caption.copyWith(color: tokens.inkSoft),
                  ),
                ],
                if (requestId != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  SelectableText(
                    'requestId: $requestId',
                    textAlign: TextAlign.center,
                    style: AppType.caption.copyWith(
                      color: tokens.inkSoft,
                      fontFeatures: AppType.numeric,
                    ),
                  ),
                ],
                if (onRetry != null && !upgradeRequired) ...[
                  const SizedBox(height: AppSpacing.lg),
                  OutlinedButton(onPressed: onRetry, child: Text(retryLabel)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class EmptyView extends StatelessWidget {
  const EmptyView({
    super.key,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
    this.icon = Icons.inbox_outlined,
  });

  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 34, color: tokens.inkSoft),
                const SizedBox(height: AppSpacing.md),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
                if (message != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    message!,
                    textAlign: TextAlign.center,
                    style: AppType.body.copyWith(color: tokens.inkSoft),
                  ),
                ],
                if (actionLabel != null && onAction != null) ...[
                  const SizedBox(height: AppSpacing.lg),
                  FilledButton(onPressed: onAction, child: Text(actionLabel!)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A card-shaped skeleton used while a section loads, to avoid a bare spinner
/// jumping the layout.
class SkeletonCard extends StatelessWidget {
  const SkeletonCard({super.key, this.height = 72});

  final double height;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: tokens.paperMuted,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: tokens.line),
      ),
    );
  }
}

/// Reusable "no plan yet" prompt, used by home and stats.
class NoPlanCard extends StatelessWidget {
  const NoPlanCard({super.key, required this.onCreate});

  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(eyebrow: '开始', title: '还没有学习计划'),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '选择语言和资源素材，设置每天想学的新词数量，就能生成今日任务。',
            style: AppType.body.copyWith(color: context.tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.lg),
          FilledButton(onPressed: onCreate, child: const Text('创建学习计划')),
        ],
      ),
    );
  }
}
