import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/state_views.dart';
import '../application/learning_reminder_providers.dart';
import '../application/learning_reminder_coordinator.dart';
import '../application/local_learning_providers.dart';
import '../domain/learning_reminder.dart';

class LearningReminderSettingsScreen extends ConsumerStatefulWidget {
  const LearningReminderSettingsScreen({super.key});

  @override
  ConsumerState<LearningReminderSettingsScreen> createState() =>
      _LearningReminderSettingsScreenState();
}

class _LearningReminderSettingsScreenState
    extends ConsumerState<LearningReminderSettingsScreen>
    with WidgetsBindingObserver {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _refreshPermissions();
    }
  }

  Future<void> _setEnabled(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(learningReminderControllerProvider).setEnabled(enabled);
      ref.invalidate(learningReminderCapabilitiesProvider);
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('学习提醒保存失败，请重试')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickTime(LearningReminderConfig config) async {
    final selected = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: config.minuteOfDay ~/ 60,
        minute: config.minuteOfDay % 60,
      ),
    );
    if (selected == null) return;
    try {
      await ref
          .read(learningReminderControllerProvider)
          .setMinuteOfDay(selected.hour * 60 + selected.minute);
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('提醒时间保存失败，请重试')));
      }
    }
  }

  Future<void> _refreshPermissions() async {
    ref.invalidate(learningReminderCapabilitiesProvider);
    await ref.read(learningReminderCapabilitiesProvider.future);
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(learningReminderConfigProvider);
    final tokens = context.tokens;
    return Scaffold(
      appBar: AppBar(title: const Text('学习提醒')),
      body: SafeArea(
        child: config.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => ErrorView(
            message: '学习提醒加载失败，请重试。',
            onRetry: () => ref.invalidate(learningReminderConfigProvider),
          ),
          data: (value) => ListView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            children: [
              AppCard(
                spineColor: value.enabled ? tokens.green : tokens.inkSoft,
                child: Column(
                  children: [
                    SwitchListTile(
                      key: const Key('learning-reminder-toggle'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('开启学习提醒'),
                      value: value.enabled,
                      onChanged: _busy ? null : _setEnabled,
                    ),
                    const Divider(),
                    ListTile(
                      key: const Key('learning-reminder-time'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('提醒时间'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _formatMinuteOfDay(value.minuteOfDay),
                            style: AppType.body.copyWith(color: tokens.ink),
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Icon(Icons.chevron_right, color: tokens.inkSoft),
                        ],
                      ),
                      enabled: !_busy,
                      onTap: () => _pickTime(value),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                child: Text(
                  '当天没有学习计划时，只在尚未进行 AI 对话时提醒。\n'
                  '有学习计划时，先提醒未完成的学习任务；学习完成后，再提醒当天尚未进行的 AI 对话。',
                  style: AppType.body.copyWith(color: tokens.inkSoft),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              AppCard(
                child: Column(
                  children: [
                    _StatusRow(
                      label: '通知权限',
                      value: ref
                          .watch(learningReminderCapabilitiesProvider)
                          .when(
                            loading: () => '检查中',
                            error: (_, __) => '不可用',
                            data: (capabilities) =>
                                capabilities.notificationsEnabled
                                ? '已开启'
                                : '未开启',
                          ),
                      onTap: () async {
                        await ref
                            .read(learningReminderControllerProvider)
                            .openNotificationSettings();
                        await _refreshPermissions();
                      },
                    ),
                    const Divider(),
                    _StatusRow(
                      label: '后台送达',
                      value: ref
                          .watch(learningReminderCapabilitiesProvider)
                          .when(
                            loading: () => '检查中',
                            error: (_, __) => '不可用',
                            data: (capabilities) =>
                                capabilities.batteryOptimizationsIgnored
                                ? '已允许'
                                : '可能受限',
                          ),
                      onTap: () async {
                        await ref
                            .read(learningReminderControllerProvider)
                            .openBatteryOptimizationSettings();
                        await _refreshPermissions();
                      },
                    ),
                    const Divider(),
                    _StatusRow(label: '下次提醒', value: _nextReminderLabel(value)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _nextReminderLabel(LearningReminderConfig config) {
    if (!config.enabled) {
      return '提醒已关闭';
    }
    final capabilities = ref
        .watch(learningReminderCapabilitiesProvider)
        .asData
        ?.value;
    final runtime = ref.read(learningReminderRuntimeStatusProvider).value;
    if (capabilities?.notificationsEnabled == false ||
        runtime.phase == LearningReminderRuntimePhase.permissionDenied) {
      return '等待通知权限';
    }
    if (runtime.phase == LearningReminderRuntimePhase.unavailable) {
      return '未安排';
    }
    final decision = ref
        .watch(learningReminderDecisionProvider)
        .asData
        ?.value
        ?.nextNotification;
    if (decision == null) {
      return '等待计算';
    }
    final clock = ref.watch(learningClockProvider);
    final today = clock.localDate(clock.nowUtc());
    final prefix = decision.firstLocalDate == today ? '今天' : '明天';
    return '$prefix ${_formatMinuteOfDay(decision.minuteOfDay)}';
  }
}

class _StatusRow extends StatelessWidget {
  const _StatusRow({required this.label, required this.value, this.onTap});

  final String label;
  final String value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(value, style: AppType.body.copyWith(color: tokens.inkSoft)),
          if (onTap != null) ...[
            const SizedBox(width: AppSpacing.xs),
            Icon(Icons.chevron_right, color: tokens.inkSoft),
          ],
        ],
      ),
      onTap: onTap,
    );
  }
}

String _formatMinuteOfDay(int minuteOfDay) {
  final hour = (minuteOfDay ~/ 60).toString().padLeft(2, '0');
  final minute = (minuteOfDay % 60).toString().padLeft(2, '0');
  return '$hour:$minute';
}
