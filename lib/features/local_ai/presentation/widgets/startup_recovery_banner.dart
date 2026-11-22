import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/diagnostics/diagnostics_export.dart';
import '../../../../core/theme.dart';
import '../../application/local_ai_providers.dart';

/// Non-blocking visible surface for a failed local-AI startup recovery.
class StartupRecoveryBanner extends ConsumerWidget {
  const StartupRecoveryBanner({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bootstrap = ref.watch(localAiStartupRecoveryProvider);
    if (!bootstrap.hasError) {
      return child;
    }

    // Exported bundles contain device-local details; hide the entry point
    // from release builds unless it is explicitly re-enabled.
    final tokens = context.tokens;
    return Column(
      children: [
        Material(
          color: tokens.paper,
          child: SafeArea(
            bottom: false,
            child: Semantics(
              liveRegion: true,
              container: true,
              child: Container(
                key: const Key('startup-recovery-banner'),
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.lg,
                  AppSpacing.sm,
                ),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: tokens.line)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.sync_problem_outlined,
                          size: 20,
                          color: tokens.amber,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '本地 AI 恢复未完成',
                                style: AppType.label.copyWith(
                                  color: tokens.ink,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '学习功能仍可使用；历史会话可能需要重试后才能恢复。',
                                style: AppType.caption.copyWith(
                                  color: tokens.inkSoft,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Wrap(
                        spacing: AppSpacing.sm,
                        children: [
                          if (kDebugMode ||
                              const bool.fromEnvironment(
                                'LANGRAGE_ENABLE_DIAGNOSTICS_EXPORT',
                              ))
                            TextButton(
                              key: const Key('startup-recovery-diagnostics'),
                              onPressed: () =>
                                  unawaited(exportDiagnostics(context, ref)),
                              child: const Text('导出诊断'),
                            ),
                          TextButton(
                            key: const Key('startup-recovery-retry'),
                            onPressed: () {
                              ref.invalidate(localAiStartupRecoveryProvider);
                              ref.invalidate(localAiBootstrapProvider);
                            },
                            child: const Text('重试'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: true,
            child: child,
          ),
        ),
      ],
    );
  }
}
