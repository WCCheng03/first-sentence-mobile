import 'package:flutter/material.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';

/// A single place for explaining what the app can do. Day-to-day screens keep
/// only state, actions, and constraints; product explanations live here.
class FeatureGuideScreen extends StatelessWidget {
  const FeatureGuideScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Scaffold(
      appBar: AppBar(title: const Text('功能说明')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.xxl,
          ),
          children: [
            Text(
              '学习记录保存在本机，AI 只在你主动使用时联网。',
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.lg),
            const _FeatureCard(
              icon: Icons.school_outlined,
              title: '本地学习',
              summary: '用本机资料完成每日新词、到期复习和学习统计。',
              items: [
                _GuideItem(title: '每日学习', body: '新词学习后立即练习，部分完成后可从原位置继续。'),
                _GuideItem(title: '到期复习', body: '旧词只在到期时进入强化，答错的题会回到队尾。'),
                _GuideItem(title: '资料与统计', body: '导入或生成学习资料，并查看已学、已掌握和待复习数量。'),
                _GuideItem(
                  title: '资料入口',
                  body:
                      '“导入学习资料”添加单词和题目；'
                      '“AI 生成学习资料”从文本或 PDF 生成；'
                      '“导入配置”迁移整套本机设置。',
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            const _FeatureCard(
              icon: Icons.forum_outlined,
              title: 'AI 对话',
              summary: '每个新对话选择 MiMo 或 Fish Audio，再用普通聊天或结构化场景练习。',
              items: [
                _GuideItem(
                  title: '对话服务',
                  body: 'MiMo 使用对话角色；Fish Audio 使用已保存的参考音频，不使用角色。',
                ),
                _GuideItem(
                  title: '对话角色',
                  body: '仅用于 MiMo，可在新建对话的 MiMo 角色步骤进入管理。',
                ),
                _GuideItem(title: '两种模式', body: '普通聊天自由交流；结构化模式先生成场景，再开始对话。'),
                _GuideItem(
                  title: '语音',
                  body: '语音输入使用 MiMo ASR（需 MiMo Key）；回复朗读按会话选择 MiMo 或 Fish Audio。',
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            const _FeatureCard(
              icon: Icons.inventory_2_outlined,
              title: '数据与隐私',
              summary: '学习资料、进度、角色和设置都保存在本机。',
              items: [
                _GuideItem(title: '本地优先', body: '学习、复习、统计和备份不需要账号或业务服务器。'),
                _GuideItem(
                  title: '统一迁移',
                  body: '数据库快照可携带资料、进度、AI 设置、角色、音色、语言和聊天记录。',
                ),
                _GuideItem(title: '主动联网', body: 'AI 对话、生成资料和语音只在你发起时访问外部服务。'),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _FeatureCard extends StatelessWidget {
  const _FeatureCard({
    required this.icon,
    required this.title,
    required this.summary,
    required this.items,
  });

  final IconData icon;
  final String title;
  final String summary;
  final List<_GuideItem> items;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: tokens.primary),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  title,
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(summary, style: AppType.body.copyWith(color: tokens.inkSoft)),
          const SizedBox(height: AppSpacing.md),
          for (var index = 0; index < items.length; index++) ...[
            if (index > 0) const SizedBox(height: AppSpacing.md),
            items[index],
          ],
        ],
      ),
    );
  }
}

class _GuideItem extends StatelessWidget {
  const _GuideItem({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 7),
          child: Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: tokens.primary,
              shape: BoxShape.circle,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: AppType.label.copyWith(color: tokens.ink)),
              const SizedBox(height: 2),
              Text(body, style: AppType.body.copyWith(color: tokens.inkSoft)),
            ],
          ),
        ),
      ],
    );
  }
}
