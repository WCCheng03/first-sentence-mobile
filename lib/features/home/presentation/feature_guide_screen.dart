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
              '学习记录保存在本机；只有你主动使用 AI 生成、对话或语音时才会联网。',
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.lg),
            const _FeatureCard(
              icon: Icons.school_outlined,
              title: '本地学习',
              summary: '用本机资料完成每日新词、到期复习、发音练习和统计。',
              items: [
                _GuideItem(
                  title: '学习准备',
                  body:
                      '默认提供英语，也可以添加其他语言；'
                      '可导入 JSON / SQLite 资料，或用 AI 从 PDF / TXT / Markdown 生成。',
                ),
                _GuideItem(
                  title: '每日学习',
                  body:
                      '按计划学习新词和到期复习，三种题型自动判题；'
                      '当天未完成可继续，并支持标记已掌握和朗读单词。',
                ),
                _GuideItem(
                  title: '排程与统计',
                  body: 'FSRS 在本机安排复习；结算页和学习统计展示新学、复习、已掌握与待复习情况。',
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            const _FeatureCard(
              icon: Icons.forum_outlined,
              title: 'AI 对话',
              summary: '用自带模型和可复用角色进行聊天或口语场景练习。',
              items: [
                _GuideItem(
                  title: '模型配置',
                  body: '支持 OpenAI / Anthropic 兼容端点，回复流式显示；API Key 保存在设备安全存储。',
                ),
                _GuideItem(
                  title: '对话角色',
                  body: '按身份和说话风格两步创建角色，可编辑导演设定、音色并试演，也能设为默认。',
                ),
                _GuideItem(
                  title: '两种模式',
                  body: '普通聊天自由交流；结构化模式先设定语言和水平，再生成场景并开始对话。',
                ),
                _GuideItem(
                  title: '消息与语音',
                  body: '可按需翻译成中文；配置 MiMo Key 后支持按住说话、语音回复和文字同步高亮。',
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            const _FeatureCard(
              icon: Icons.notifications_outlined,
              title: '学习提醒',
              summary: '每天在设定时间提醒未完成的学习或对话。',
              items: [
                _GuideItem(
                  title: '提醒规则',
                  body: '先提醒当天未完成的学习；学习完成后，再提醒尚未进行的 AI 对话。',
                ),
                _GuideItem(
                  title: '本地调度',
                  body: '使用系统定时和通知，不依赖业务服务器；可检查通知权限与后台送达状态。',
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            const _FeatureCard(
              icon: Icons.inventory_2_outlined,
              title: '数据与隐私',
              summary: '学习资料、进度、角色、模型和聊天记录默认保存在本机。',
              items: [
                _GuideItem(
                  title: '本地优先',
                  body: '学习、判题、排程、统计、导入导出和备份都不需要账号或业务服务器。',
                ),
                _GuideItem(
                  title: '统一迁移',
                  body: '数据库快照支持整库或按类别导出与恢复，可携带资料、进度、模型配置、角色、音色、语言和聊天记录。',
                ),
                _GuideItem(
                  title: '密钥保护',
                  body: 'API Key 默认不写入快照；需要迁移时可设置口令加密密钥信封。',
                ),
                _GuideItem(
                  title: '主动联网',
                  body: 'AI 对话、生成资料、翻译和语音只在你发起时访问外部服务。',
                ),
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
