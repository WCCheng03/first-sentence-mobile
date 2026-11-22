import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../domain/conversation_role.dart';

/// Display names for the built-in role templates, keyed by template id.
const Map<String, String> conversationRoleTemplateTitles = {
  'patient_tutor': '耐心语伴',
  'strict_interviewer': '严格面试官',
  'peer_roommate': '同龄室友',
  'storyteller': '故事讲述者',
};

/// Global role-name constraint, shared with the editor and repositories.
const int conversationRoleNameMaxLength = 40;

/// Editor route for a role that does not exist yet. The editor screen lands in
/// a later task; navigating by route string keeps this task compiling.
const String conversationRoleEditorRoute = '/local-ai/conversation-role-editor';

/// The quick-create input gathered by [ConversationRoleTemplateSheet]. The
/// screen owns the navigation so it can await the editor and reload afterward.
class ConversationRoleQuickCreateRequest {
  const ConversationRoleQuickCreateRequest({
    required this.templateId,
    required this.name,
    required this.brief,
  });

  final String templateId;
  final String name;
  final String brief;
}

/// Template-first creation flow: pick one of the four templates, then confirm
/// a role name and a one-sentence “你想和谁聊？” brief. Completes with the
/// request; the caller pushes the editor route.
class ConversationRoleTemplateSheet extends StatefulWidget {
  const ConversationRoleTemplateSheet({super.key});

  @override
  State<ConversationRoleTemplateSheet> createState() =>
      _ConversationRoleTemplateSheetState();
}

class _ConversationRoleTemplateSheetState
    extends State<ConversationRoleTemplateSheet> {
  ConversationRoleTemplate? _template;
  late final TextEditingController _name = TextEditingController();
  late final TextEditingController _brief = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _brief.dispose();
    super.dispose();
  }

  void _selectTemplate(ConversationRoleTemplate template) {
    setState(() {
      _template = template;
      _name.text = conversationRoleTemplateTitles[template.id] ?? template.id;
      _brief.text = template.tagline;
    });
  }

  /// Rune-safe: the global constraint counts characters, not UTF-16 units.
  bool get _nameIsValid {
    final length = _name.text.trim().runes.length;
    return length >= 1 && length <= conversationRoleNameMaxLength;
  }

  void _submit() {
    final template = _template;
    if (template == null || !_nameIsValid) {
      return;
    }
    Navigator.of(context).pop(
      ConversationRoleQuickCreateRequest(
        templateId: template.id,
        name: _name.text.trim(),
        brief: _brief.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final nameTooLong =
        _name.text.trim().runes.length > conversationRoleNameMaxLength;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _template == null ? '从模板开始' : '角色信息',
                    style: AppType.title.copyWith(color: tokens.ink),
                  ),
                ),
                if (_template != null)
                  TextButton(
                    onPressed: () => setState(() => _template = null),
                    child: const Text('返回'),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            if (_template == null)
              for (final template in conversationRoleTemplates) ...[
                _TemplateTile(
                  template: template,
                  title:
                      conversationRoleTemplateTitles[template.id] ??
                      template.id,
                  onTap: () => _selectTemplate(template),
                ),
                const SizedBox(height: AppSpacing.sm),
              ]
            else ...[
              AppCard(
                muted: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      conversationRoleTemplateTitles[_template!.id] ??
                          _template!.id,
                      style: AppType.headline.copyWith(color: tokens.ink),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    TextField(
                      key: const Key('role-template-name'),
                      controller: _name,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        labelText: '角色名称',
                        errorText: nameTooLong ? '角色名称不能超过 40 个字' : null,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    TextField(
                      key: const Key('role-template-brief'),
                      controller: _brief,
                      minLines: 2,
                      maxLines: 4,
                      decoration: const InputDecoration(
                        labelText: '你想和谁聊？',
                        alignLabelWithHint: true,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              FilledButton(
                onPressed: _nameIsValid ? _submit : null,
                child: const Text('继续'),
              ),
            ],
            const SizedBox(height: AppSpacing.lg),
          ],
        ),
      ),
    );
  }
}

class _TemplateTile extends StatelessWidget {
  const _TemplateTile({
    required this.template,
    required this.title,
    required this.onTap,
  });

  final ConversationRoleTemplate template;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      onTap: onTap,
      spineColor: tokens.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: AppType.headline.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            template.tagline,
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
        ],
      ),
    );
  }
}
