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
                  body:
                      '文本模型与语音识别、语音合成分开切换；新对话、造句和学习材料生成读取当前文本模型，已有会话继续使用自己的快照。',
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
              title: '云端语音',
              summary: '语音识别与语音合成独立切换，新建请求读取当前默认配置，已有对话保留自己的快照。',
              items: [
                _GuideItem(
                  title: '切换时机',
                  body:
                      '语音识别在开始录音时锁定，录音中切换从下一次录音生效；'
                      '语音合成在新建对话时锁定，已有对话继续使用原配置和音色。',
                ),
                _GuideItem(
                  title: '默认语音',
                  body:
                      'AI 对话语音和单词发音可分别设置；'
                      '新建对话直接使用 AI 对话默认语音，不再选择语音服务或语音配置；'
                      '对话内仍保留本次声音选择。',
                ),
                _GuideItem(
                  title: '录音接收方',
                  body:
                      '首次向一个完整地址上传前会显示接收方并请求确认；'
                      '当前版本只提供 MiMo 语音识别，以及 MiMo / Fish Audio 语音合成；'
                      '不开放自定义语音厂商，新增厂商随应用版本发布。',
                ),
                _GuideItem(
                  title: '试听与音色',
                  body:
                      '保留用户主动获取模型列表、MiMo 声音库和 Fish 声音试听；'
                      'Fish 配置可指定独立朗读默认音色，清除默认不会删除历史音色。',
                ),
                _GuideItem(
                  title: '失败与 Key',
                  body:
                      '前台请求不会自动重试或跨引擎回退；'
                      '缺少、清除或读取失败时会提示补齐凭证。'
                      'Key 默认不进入数据库、日志或普通备份，只有显式选择并加密后才随快照导出。',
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
                  body: '数据库快照可携带资料、进度、三类 AI 配置、激活项、角色、音色、语言和聊天记录；导入缺少密钥时只为地址与鉴权完全一致的本机配置保留凭证。',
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
