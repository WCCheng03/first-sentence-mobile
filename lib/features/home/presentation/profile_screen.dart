import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/app_info.dart';
import '../../../core/diagnostics/diagnostics_export.dart';
import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../local_learning/application/learning_reminder_providers.dart';
import '../../local_learning/domain/learning_reminder.dart';

/// Local data/profile hub. There is no account identity or sign-out action.
class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final reminderConfig = ref
        .watch(learningReminderConfigProvider)
        .asData
        ?.value;
    return ListView(
      padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.lg,
            0,
          ),
          child: Column(
            children: [
              _Entry(
                icon: Icons.insights_outlined,
                label: '学习统计',
                onTap: () => context.push('/stats'),
              ),
              const SizedBox(height: AppSpacing.md),
              _Entry(
                icon: Icons.notifications_outlined,
                label: '学习提醒',
                trailing: _reminderSummary(reminderConfig),
                onTap: () => context.push('/learning/reminder'),
              ),
              const SizedBox(height: AppSpacing.md),
              _Entry(
                icon: Icons.record_voice_over_outlined,
                label: '对话角色',
                onTap: () => context.push('/local-ai/voice'),
              ),
              const SizedBox(height: AppSpacing.md),
              _Entry(
                icon: Icons.key_outlined,
                label: 'AI 服务设置',
                onTap: () => context.push('/local-ai/settings'),
              ),
              const SizedBox(height: AppSpacing.md),
              _Entry(
                icon: Icons.translate,
                label: '学习语言',
                onTap: () => context.push('/learning/data/languages'),
              ),
              const SizedBox(height: AppSpacing.md),
              _Entry(
                icon: Icons.tune,
                label: '数据管理',
                onTap: () => context.push('/learning/data'),
              ),
              const SizedBox(height: AppSpacing.md),
              _Entry(
                icon: Icons.menu_book_outlined,
                label: '功能说明',
                onTap: () => context.push('/features'),
              ),
              if (kDebugMode ||
                  const bool.fromEnvironment(
                    'LANGRAGE_ENABLE_DIAGNOSTICS_EXPORT',
                  )) ...[
                const SizedBox(height: AppSpacing.md),
                _Entry(
                  icon: Icons.bug_report_outlined,
                  label: '导出诊断信息',
                  onTap: () => exportDiagnostics(context, ref),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.xl),
        Center(
          child: Text(
            '版本 $appVersion',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ),
      ],
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry({
    required this.icon,
    required this.label,
    required this.onTap,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      onTap: onTap,
      child: Row(
        children: [
          Icon(icon, color: tokens.primary),
          const SizedBox(width: AppSpacing.lg),
          Expanded(
            child: Text(
              label,
              style: AppType.headline.copyWith(color: tokens.ink),
            ),
          ),
          if (trailing != null) ...[
            Text(
              trailing!,
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(width: AppSpacing.xs),
          ],
          Icon(Icons.chevron_right, color: tokens.inkSoft),
        ],
      ),
    );
  }
}

String _reminderSummary(LearningReminderConfig? config) {
  if (config == null || !config.enabled) return '关闭';
  final hour = (config.minuteOfDay ~/ 60).toString().padLeft(2, '0');
  final minute = (config.minuteOfDay % 60).toString().padLeft(2, '0');
  return '每天 $hour:$minute';
}
