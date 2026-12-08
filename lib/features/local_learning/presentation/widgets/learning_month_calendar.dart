import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../domain/learning_progress_models.dart';

/// A Monday-first month grid shared by the home card and records screen.
class LearningMonthCalendar extends StatelessWidget {
  const LearningMonthCalendar({
    super.key,
    required this.month,
    required this.days,
    this.selectedDate,
    this.todayDate,
    this.onDateTap,
    this.activeDatesOnly = false,
    this.compact = false,
  });

  final DateTime month;
  final Map<String, LearningDayActivity> days;
  final String? selectedDate;
  final DateTime? todayDate;
  final ValueChanged<String>? onDateTap;
  final bool activeDatesOnly;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final first = DateTime(month.year, month.month);
    final leading = (first.weekday - DateTime.monday) % 7;
    final dayCount = DateTime(month.year, month.month + 1, 0).day;
    final cellCount = ((leading + dayCount + 6) ~/ 7) * 7;
    final today = _isoDate(todayDate ?? DateTime.now());

    return Column(
      children: [
        Row(
          children: [
            for (final label in const ['一', '二', '三', '四', '五', '六', '日'])
              Expanded(
                child: Center(
                  child: Text(
                    label,
                    style: AppType.caption.copyWith(
                      color: context.tokens.inkSoft,
                    ),
                  ),
                ),
              ),
          ],
        ),
        SizedBox(height: compact ? 4 : AppSpacing.sm),
        for (var rowStart = 0; rowStart < cellCount; rowStart += 7) ...[
          if (rowStart > 0) SizedBox(height: compact ? 4 : 6),
          Row(
            children: [
              for (var column = 0; column < 7; column++)
                Expanded(
                  child: _buildCell(
                    context,
                    rowStart + column - leading + 1,
                    today,
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildCell(BuildContext context, int day, String today) {
    if (day < 1 || day > DateTime(month.year, month.month + 1, 0).day) {
      return SizedBox(height: compact ? 44 : 48);
    }
    final localDate = _isoDate(DateTime(month.year, month.month, day));
    final activity = days[localDate];
    final hasActivity = activity?.hasActivity ?? false;
    final enabled = onDateTap != null && (!activeDatesOnly || hasActivity);
    final selected = selectedDate == localDate;
    final tokens = context.tokens;
    final color = _activityColor(tokens, activity?.uniqueWordCount ?? 0);
    final textColor = selected ? tokens.onPrimary : tokens.ink;

    final cell = Container(
      height: compact ? 44 : 48,
      margin: EdgeInsets.all(compact ? 1.5 : 2),
      decoration: BoxDecoration(
        color: selected ? tokens.primary : color,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: localDate == today && !selected
            ? Border.all(color: tokens.primary)
            : null,
      ),
      alignment: Alignment.center,
      child: Text(
        '$day',
        style: AppType.caption.copyWith(
          color: textColor,
          fontWeight: hasActivity ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );

    final isToday = localDate == today;
    return Semantics(
      key: Key('activity-day-$localDate'),
      button: enabled,
      enabled: enabled,
      selected: selected,
      label: [
        localDate,
        if (isToday) '今天',
        if (selected) '已选中',
        if (hasActivity) '学习 ${activity!.uniqueWordCount} 个词' else '无学习记录',
      ].join('，'),
      child: enabled
          ? InkWell(
              onTap: () => onDateTap!(localDate),
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: cell,
            )
          : cell,
    );
  }

  static Color _activityColor(AppTokens tokens, int count) {
    if (count <= 0) return tokens.paperMuted;
    if (count <= 2) return tokens.primary.withValues(alpha: 0.12);
    if (count <= 5) return tokens.primary.withValues(alpha: 0.24);
    return tokens.primary.withValues(alpha: 0.38);
  }

  static String _isoDate(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }
}
