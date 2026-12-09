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
              summary: '导入资料并设定计划，学习、复习和统计都在本机完成。',
              items: [
                _GuideItem(
                  title: '学习计划',
                  body:
                      '选择一种学习语言和一份或多份资源素材，设置每日新词数；'
                      '修改计划不会清空已有学习进度。',
                ),
                _GuideItem(
                  title: '每日学习',
                  body: '新词和到期复习自动排入当天任务；答错题回到队尾，当天可分次完成。',
                ),
                _GuideItem(
                  title: '资源准备',
                  body:
                      '支持 JSON / SQLite 导入，也可用 AI 从 PDF / TXT / Markdown 生成；'
                      '导入后仍需在学习计划中选择。',
                ),
                _GuideItem(
                  title: '学习提醒',
                  body:
                      '当天没有学习计划时，只在尚未对话时提醒；'
                      '有学习任务时，先提醒未完成的学习，学习完成后，再提醒当天尚未进行的 AI 对话。',
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            const _FeatureCard(
              icon: Icons.auto_awesome_outlined,
              title: 'AI 造句专项',
              summary: '独立于每日任务的短练习，自动使用当前学习语言，可设置题型、场景、难度和题量。',
              items: [
                _GuideItem(title: '独立边界', body: '不进入每日任务，也不进入现有统计或提醒；不是连续聊天。'),
                _GuideItem(title: '作答方式', body: '文字/语音均可作答；语音只评转写内容，不保存录音。'),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            const _FeatureCard(
              icon: Icons.forum_outlined,
              title: 'AI 对话',
              summary: '用自带文本模型进行普通聊天或结构化场景练习。',
              items: [
                _GuideItem(
                  title: '模型配置',
                  body: '支持 OpenAI / Anthropic 兼容端点；没有已选文本模型时，文本 AI 会停用。',
                ),
                _GuideItem(
                  title: '两种模式',
                  body: '普通聊天自由交流；结构化聊天按语言、水平和话题生成场景后再开始。',
                ),
                _GuideItem(
                  title: '对话角色',
                  body:
                      '角色人设和上下文会用于对话；'
                      'MiMo 会使用角色的 MiMo 音色配置，'
                      'Fish Audio 不使用角色的 MiMo 音色配置。',
                ),
                _GuideItem(
                  title: '历史与翻译',
                  body: '对话保存在本机，可按需生成中文翻译；删除会话会同时清理本地音频缓存。',
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            const _FeatureCard(
              icon: Icons.graphic_eq,
              title: '语音服务',
              summary: '语音输入使用 MiMo；回复朗读按会话选择 MiMo 或 Fish Audio。',
              items: [
                _GuideItem(
                  title: '选择服务',
                  body: '新建对话时固定选择 MiMo 或 Fish Audio；已有对话不会自动切换服务。',
                ),
                _GuideItem(
                  title: 'MiMo',
                  body:
                      'MiMo 使用对话角色；系统预设和自定义声音都可在管理和新建对话时试听。'
                      '语音 Key 用于合成、识别和声音克隆，不影响文本模型。',
                ),
                _GuideItem(
                  title: 'Fish Audio',
                  body:
                      'Fish 与 MiMo 使用一致的声音卡片、试听、空态和更多菜单；'
                      'Fish 声音可命名并独立保存，新建 Fish 对话时从声音库选择，'
                      '选择后的 reference_id 和名称会固定在对话中。'
                      'Fish Key 读取失败不会隐藏声音列表，但会禁用试听和继续创建对话。',
                ),
                _GuideItem(
                  title: '失败与 Key',
                  body:
                      '服务失败时不会自动改用另一个服务；'
                      '缺少或无法读取 MiMo / Fish Key 时，对应语音对话会在选择声音步骤被阻止；'
                      'Key 默认不进入数据库、日志或学习备份，迁移时需显式导出并加密。',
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
                _GuideItem(
                  title: 'AI 生成资料',
                  body:
                      '文件内容会发送给当前文本模型；'
                      '原文、分段和草稿只保存在本机加密临时文件，完成或取消后清理。',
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
