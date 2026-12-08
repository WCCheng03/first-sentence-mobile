import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/pills.dart';
import '../../../core/ui/state_views.dart';
import '../application/local_learning_providers.dart';
import '../domain/learning_progress_models.dart';
import 'widgets/learning_month_calendar.dart';

/// Full monthly learning history with day-level word groups.
class LearningActivityScreen extends ConsumerStatefulWidget {
  const LearningActivityScreen({super.key, this.initialDate});

  static const route = '/learning/records';

  final DateTime? initialDate;

  @override
  ConsumerState<LearningActivityScreen> createState() =>
      _LearningActivityScreenState();
}

class _LearningActivityScreenState
    extends ConsumerState<LearningActivityScreen> {
  late DateTime _month;
  late String _selectedDate;
  late bool _selectionTouched;

  @override
  void initState() {
    super.initState();
    final clock = ref.read(learningClockProvider);
    final now = DateTime.parse(clock.localDate(clock.nowUtc()));
    final requested = widget.initialDate;
    final initial = requested == null || requested.isAfter(now)
        ? now
        : requested;
    _month = DateTime(initial.year, initial.month);
    _selectedDate = _isoDate(initial);
    _selectionTouched = requested != null && !requested.isAfter(now);
  }

  @override
  Widget build(BuildContext context) {
    final clock = ref.watch(learningClockProvider);
    final now = DateTime.parse(clock.localDate(clock.nowUtc()));
    final currentMonth = DateTime(now.year, now.month);
    final activity = ref.watch(learningActivityProvider(_month));

    return Scaffold(
      appBar: AppBar(title: const Text('学习记录')),
      body: activity.when(
        skipLoadingOnReload: true,
        skipLoadingOnRefresh: true,
        loading: () => const Center(child: Text('正在读取学习记录…')),
        error: (error, _) => ErrorView(
          message: '学习记录暂时无法读取',
          onRetry: () => ref.invalidate(learningActivityProvider(_month)),
        ),
        data: (data) => data == null
            ? const EmptyView(title: '还没有学习计划', message: '创建本地学习计划后，这里会显示学习记录。')
            : _buildBody(context, data, now, currentMonth),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    LearningActivityData data,
    DateTime now,
    DateTime currentMonth,
  ) {
    final tokens = context.tokens;
    final days = {for (final day in data.days) day.localDate: day};
    final selectedDate = _effectiveSelectedDate(data, now);
    final selectedDay = days[selectedDate];
    final nextDisabled = !_month.isBefore(currentMonth);
    final selectedTitle = _dayTitle(selectedDate);

    return ListView(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.xxl + MediaQuery.viewPaddingOf(context).bottom,
      ),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${_month.year} 年 ${_month.month} 月',
                style: AppType.title.copyWith(color: tokens.ink),
              ),
            ),
            IconButton(
              key: const Key('records-previous-month'),
              tooltip: '上个月',
              onPressed: () => _changeMonth(-1),
              icon: const Icon(Icons.chevron_left),
            ),
            IconButton(
              key: const Key('records-next-month'),
              tooltip: '下个月',
              onPressed: nextDisabled ? null : () => _changeMonth(1),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        AppCard(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LearningMonthCalendar(
                month: _month,
                days: days,
                todayDate: now,
                selectedDate: selectedDate,
                activeDatesOnly: false,
                onDateTap: (localDate) {
                  setState(() {
                    _selectedDate = localDate;
                    _selectionTouched = true;
                  });
                },
              ),
              const SizedBox(height: AppSpacing.md),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  0,
                  AppSpacing.lg,
                  AppSpacing.lg,
                ),
                child: Wrap(
                  spacing: AppSpacing.lg,
                  runSpacing: AppSpacing.sm,
                  children: [
                    Text(
                      '学习 ${data.activeDayCount} 天',
                      style: AppType.label.copyWith(color: tokens.ink),
                    ),
                    Text(
                      '新学 ${data.newWordCount} 词',
                      style: AppType.label.copyWith(color: tokens.ink),
                    ),
                    Text(
                      '复习 ${data.reviewEventCount} 次',
                      style: AppType.label.copyWith(color: tokens.ink),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: Text(
            selectedTitle,
            style: AppType.headline.copyWith(color: tokens.ink),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (selectedDay == null || !selectedDay.hasActivity)
          AppCard(
            child: Text(
              data.days.isEmpty ? '这个月还没有学习记录' : '这一天没有学习记录',
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
          )
        else ...[
          if (selectedDay.newWords.isNotEmpty) ...[
            _WordGroup(
              title: '新学',
              words: selectedDay.newWords,
              planId: data.plan.id,
              isNew: true,
            ),
            const SizedBox(height: AppSpacing.md),
          ],
          if (selectedDay.reviewedWords.isNotEmpty)
            _WordGroup(
              title: '复习',
              words: selectedDay.reviewedWords,
              planId: data.plan.id,
              isNew: false,
            ),
        ],
      ],
    );
  }

  String _effectiveSelectedDate(LearningActivityData data, DateTime now) {
    if (_selectionTouched) return _selectedDate;
    if (_sameMonth(_month, now)) return _isoDate(now);
    final activeDates = data.days.map((day) => day.localDate).toList()..sort();
    return activeDates.isEmpty ? _firstDay(_month) : activeDates.last;
  }

  void _changeMonth(int delta) {
    final next = DateTime(_month.year, _month.month + delta);
    final clock = ref.read(learningClockProvider);
    final now = DateTime.parse(clock.localDate(clock.nowUtc()));
    if (next.isAfter(DateTime(now.year, now.month))) return;
    setState(() {
      _month = next;
      _selectedDate = _firstDay(next);
      _selectionTouched = false;
    });
  }

  static bool _sameMonth(DateTime left, DateTime right) =>
      left.year == right.year && left.month == right.month;

  static String _firstDay(DateTime month) =>
      _isoDate(DateTime(month.year, month.month));

  static String _isoDate(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }

  static String _dayTitle(String localDate) {
    final date = DateTime.parse(localDate);
    final weekday = const ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return '${date.month} 月 ${date.day} 日 · ${weekday[date.weekday - 1]}';
  }
}

class _WordGroup extends StatelessWidget {
  const _WordGroup({
    required this.title,
    required this.words,
    required this.planId,
    required this.isNew,
  });

  final String title;
  final List<LearningActivityWord> words;
  final String planId;
  final bool isNew;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: Text(title, style: AppType.label.copyWith(color: tokens.ink)),
        ),
        const SizedBox(height: AppSpacing.sm),
        for (final word in words) ...[
          AppCard(
            key: Key('activity-word-${word.wordKey}'),
            muted: true,
            padding: const EdgeInsets.all(AppSpacing.md),
            onTap: word.word == null
                ? null
                : () => context.push(
                    '/word?planId=${Uri.encodeQueryComponent(planId)}'
                    '&wordId=${Uri.encodeQueryComponent(word.wordKey)}',
                  ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        word.word?.headword ?? '已删除词条',
                        style: AppType.headline.copyWith(color: tokens.ink),
                      ),
                      if (word.word?.definitions.isNotEmpty ?? false) ...[
                        const SizedBox(height: 2),
                        Text(
                          word.word!.definitions.first,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppType.caption.copyWith(
                            color: tokens.inkSoft,
                          ),
                        ),
                      ],
                      const SizedBox(height: AppSpacing.xs),
                      Pill(
                        label: isNew ? '新学' : '复习 ${word.reviewCount} 次',
                        color: isNew ? tokens.primary : tokens.amber,
                        dense: true,
                      ),
                    ],
                  ),
                ),
                if (word.word != null)
                  Icon(Icons.chevron_right, color: tokens.inkSoft),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
      ],
    );
  }
}
