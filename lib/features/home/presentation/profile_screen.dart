import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/app_info.dart';
import '../../../core/diagnostics/diagnostics_export.dart';
import '../../../core/state/app_theme_mode.dart';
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
    final theme = ref.watch(appThemeModeProvider);
    final themeMode = theme.valueOrNull ?? ThemeMode.system;
    final reminderConfig = ref
        .watch(learningReminderConfigProvider)
        .asData
        ?.value;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.xxl,
      ),
      children: [
        _EntryGroup(
          entries: [
            _Entry(
              icon: Icons.insights_outlined,
              label: '学习统计',
              onTap: () => context.push('/stats'),
            ),
            _Entry(
              icon: Icons.notifications_outlined,
              label: '学习提醒',
              subtitle: _reminderSummary(reminderConfig),
              onTap: () => context.push('/learning/reminder'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        _EntryGroup(
          entries: [
            _Entry(
              icon: Icons.palette_outlined,
              label: '界面风格',
              subtitle: _themeName(themeMode),
              onTap: theme.isLoading
                  ? null
                  : () => _chooseTheme(context, ref, themeMode),
            ),
            _Entry(
              icon: Icons.chat_bubble_outline,
              label: '对话角色',
              onTap: () => context.push('/local-ai/conversation-roles'),
            ),
            _Entry(
              icon: Icons.text_fields,
              label: '文本模型',
              subtitle: '用于对话、造句与学习材料生成',
              onTap: () => context.push('/local-ai/settings?tab=text'),
            ),
            _Entry(
              icon: Icons.mic_none,
              label: '语音识别',
              subtitle: '录音上传时生效',
              onTap: () =>
                  context.push('/local-ai/settings/voice?modality=asr'),
            ),
            _Entry(
              icon: Icons.volume_up_outlined,
              label: '语音合成',
              subtitle: '新对话与单词发音',
              onTap: () =>
                  context.push('/local-ai/settings/voice?modality=tts'),
            ),
            _Entry(
              icon: Icons.translate,
              label: '学习语言',
              onTap: () => context.push('/learning/data/languages'),
            ),
            _Entry(
              icon: Icons.tune,
              label: '数据管理',
              onTap: () => context.push('/learning/data'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        _EntryGroup(
          entries: [
            _Entry(
              icon: Icons.menu_book_outlined,
              label: '功能说明',
              onTap: () => context.push('/features'),
            ),
            if (kDebugMode ||
                const bool.fromEnvironment(
                  'LANGRAGE_ENABLE_DIAGNOSTICS_EXPORT',
                ))
              _Entry(
                icon: Icons.bug_report_outlined,
                label: '导出诊断信息',
                onTap: () => exportDiagnostics(context, ref),
              ),
          ],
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

String _themeName(ThemeMode mode) => switch (mode) {
  ThemeMode.system => '跟随系统',
  ThemeMode.light => '浅色',
  ThemeMode.dark => '深色',
};

Future<void> _chooseTheme(
  BuildContext context,
  WidgetRef ref,
  ThemeMode current,
) async {
  final mode = await showDialog<ThemeMode>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('界面风格'),
      scrollable: true,
      contentPadding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      content: SizedBox(
        width: 320,
        child: RadioGroup<ThemeMode>(
          groupValue: current,
          onChanged: (mode) => Navigator.of(dialogContext).pop(mode),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final mode in ThemeMode.values)
                RadioListTile<ThemeMode>(
                  value: mode,
                  selected: mode == current,
                  title: Text(_themeName(mode)),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xl,
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('取消'),
        ),
      ],
    ),
  );
  if (mode == null || !context.mounted) return;

  try {
    await ref.read(appThemeModeProvider.notifier).select(mode);
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('界面风格保存失败，请重试')));
  }
}

class _EntryGroup extends StatelessWidget {
  const _EntryGroup({required this.entries});

  final List<Widget> entries;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var index = 0; index < entries.length; index++) ...[
            if (index > 0)
              const Divider(indent: AppSpacing.lg, endIndent: AppSpacing.lg),
            entries[index],
          ],
        ],
      ),
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry({
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return ListTile(
      onTap: onTap,
      enabled: onTap != null,
      minTileHeight: 56,
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      leading: Icon(icon, size: 22, color: tokens.primaryText),
      title: Text(
        label,
        style: AppType.body.copyWith(
          color: tokens.ink,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
      trailing: Icon(Icons.chevron_right, size: 20, color: tokens.inkSoft),
    );
  }
}

String _reminderSummary(LearningReminderConfig? config) {
  if (config == null || !config.enabled) return '关闭';
  final hour = (config.minuteOfDay ~/ 60).toString().padLeft(2, '0');
  final minute = (config.minuteOfDay % 60).toString().padLeft(2, '0');
  return '每天 $hour:$minute';
}
