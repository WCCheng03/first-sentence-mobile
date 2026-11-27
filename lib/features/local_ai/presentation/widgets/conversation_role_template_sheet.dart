import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../domain/conversation_role.dart';
import '../../domain/conversation_style.dart';

/// Global role-name constraint, shared with the editor and repositories.
const int conversationRoleNameMaxLength = 40;

/// Maximum rune count for custom identity, custom style, and identity brief.
const int conversationRoleCreationTextMaxLength = 300;

/// Editor route for a role that does not exist yet.
const String conversationRoleEditorRoute = '/local-ai/conversation-role-editor';

/// The quick-create input gathered by [ConversationRoleTemplateSheet]. The
/// screen owns the navigation so it can await the editor and reload afterward.
class ConversationRoleQuickCreateRequest {
  const ConversationRoleQuickCreateRequest({
    required this.templateId,
    required this.styleId,
    required this.name,
    required this.brief,
    required this.customIdentity,
    required this.customStyle,
  });

  final String templateId;
  final String styleId;
  final String name;
  final String brief;
  final String customIdentity;
  final String customStyle;
}

/// Two-stage creation flow: choose an identity, then choose how the role talks.
/// The sheet owns only input gathering; the caller owns navigation.
class ConversationRoleTemplateSheet extends StatefulWidget {
  const ConversationRoleTemplateSheet({super.key});

  @override
  State<ConversationRoleTemplateSheet> createState() =>
      _ConversationRoleTemplateSheetState();
}

class _ConversationRoleTemplateSheetState
    extends State<ConversationRoleTemplateSheet> {
  String? _identityId;
  String? _styleId;
  bool _showStyleStep = false;

  final TextEditingController _name = TextEditingController();
  final TextEditingController _brief = TextEditingController();
  final TextEditingController _customIdentity = TextEditingController();
  final TextEditingController _customStyle = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _brief.dispose();
    _customIdentity.dispose();
    _customStyle.dispose();
    super.dispose();
  }

  bool get _isCustomIdentity => _identityId == customIdentityTemplateId;

  bool get _isCustomStyle => _styleId == customStyleTemplateId;

  bool _hasTextWithinLimit(TextEditingController controller) {
    final text = controller.text;
    return text.trim().isNotEmpty &&
        text.runes.length <= conversationRoleCreationTextMaxLength;
  }

  bool get _identityIsValid {
    final identityId = _identityId;
    if (identityId == null) {
      return false;
    }
    if (identityId == customIdentityTemplateId) {
      return _hasTextWithinLimit(_customIdentity);
    }
    return conversationRoleTemplateById(identityId) != null;
  }

  bool get _nameIsValid {
    final length = _name.text.trim().runes.length;
    return length > 0 && length <= conversationRoleNameMaxLength;
  }

  bool get _briefIsValid =>
      _brief.text.runes.length <= conversationRoleCreationTextMaxLength;

  bool get _customStyleIsValid {
    if (!_isCustomStyle) {
      return true;
    }
    return _hasTextWithinLimit(_customStyle);
  }

  bool get _canContinue =>
      _identityIsValid &&
      _styleId != null &&
      _nameIsValid &&
      (_isCustomIdentity || _briefIsValid) &&
      _customStyleIsValid;

  void _selectIdentity(String identityId) {
    final identity = conversationRoleTemplateById(identityId);
    setState(() {
      _identityId = identityId;
      _name.text = identity?.title ?? '';
    });
  }

  void _selectStyle(String styleId) {
    setState(() => _styleId = styleId);
  }

  void _next() {
    if (!_identityIsValid) {
      return;
    }
    setState(() => _showStyleStep = true);
  }

  void _back() {
    setState(() => _showStyleStep = false);
  }

  void _submit() {
    final identityId = _identityId;
    final styleId = _styleId;
    if (identityId == null || styleId == null || !_canContinue) {
      return;
    }
    Navigator.of(context).pop(
      ConversationRoleQuickCreateRequest(
        templateId: identityId,
        styleId: styleId,
        name: _name.text.trim(),
        brief: _isCustomIdentity ? '' : _brief.text.trim(),
        customIdentity: _isCustomIdentity ? _customIdentity.text.trim() : '',
        customStyle: _isCustomStyle ? _customStyle.text.trim() : '',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!_showStyleStep)
              ..._buildIdentityStep(tokens)
            else
              ..._buildStyleStep(tokens),
            const SizedBox(height: AppSpacing.lg),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildIdentityStep(AppTokens tokens) {
    final customIdentityLength = _customIdentity.text.runes.length;
    final customIdentityTooLong =
        customIdentityLength > conversationRoleCreationTextMaxLength;

    return [
      Text('先选身份', style: AppType.title.copyWith(color: tokens.ink)),
      const SizedBox(height: AppSpacing.xs),
      Text(
        '你想让 TA 以什么身份陪你聊？',
        style: AppType.caption.copyWith(color: tokens.inkSoft),
      ),
      const SizedBox(height: AppSpacing.md),
      for (final identity in conversationRoleTemplates) ...[
        SizedBox(
          width: double.infinity,
          child: _ChoiceCard(
            key: Key('role-identity-${identity.id}'),
            title: identity.title,
            tagline: identity.tagline,
            selected: _identityId == identity.id,
            onTap: () => _selectIdentity(identity.id),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
      SizedBox(
        width: double.infinity,
        child: _ChoiceCard(
          key: const Key('role-identity-custom_identity'),
          title: '自定义身份',
          tagline: '自己定义 TA 是谁、和你是什么关系。',
          selected: _isCustomIdentity,
          onTap: () => _selectIdentity(customIdentityTemplateId),
        ),
      ),
      if (_isCustomIdentity) ...[
        const SizedBox(height: AppSpacing.md),
        TextField(
          key: const Key('role-template-custom-identity'),
          controller: _customIdentity,
          minLines: 2,
          maxLines: 4,
          maxLength: conversationRoleCreationTextMaxLength,
          maxLengthEnforcement: MaxLengthEnforcement.none,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: '自定义身份',
            alignLabelWithHint: true,
            errorText: customIdentityTooLong ? '自定义身份不能超过 300 个字' : null,
          ),
        ),
      ],
      const SizedBox(height: AppSpacing.md),
      SizedBox(
        width: double.infinity,
        child: FilledButton(
          key: const Key('role-template-next'),
          onPressed: _identityIsValid ? _next : null,
          child: const Text('下一步'),
        ),
      ),
    ];
  }

  List<Widget> _buildStyleStep(AppTokens tokens) {
    final nameTooLong =
        _name.text.trim().runes.length > conversationRoleNameMaxLength;
    final briefTooLong =
        _brief.text.runes.length > conversationRoleCreationTextMaxLength;
    final customIdentityLength = _customIdentity.text.runes.length;
    final customStyleLength = _customStyle.text.runes.length;
    final customStyleTooLong =
        customStyleLength > conversationRoleCreationTextMaxLength;

    return [
      Row(
        children: [
          Expanded(
            child: Text(
              'TA 怎么和你说话？',
              style: AppType.title.copyWith(color: tokens.ink),
            ),
          ),
          TextButton(
            key: const Key('role-template-back'),
            onPressed: _back,
            child: const Text('返回'),
          ),
        ],
      ),
      const SizedBox(height: AppSpacing.xs),
      Text(
        '身份确定后，再选一种说话方式。',
        style: AppType.caption.copyWith(color: tokens.inkSoft),
      ),
      const SizedBox(height: AppSpacing.md),
      LayoutBuilder(
        builder: (context, constraints) {
          final styleWidth = (constraints.maxWidth - AppSpacing.sm) / 2;
          return Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final style in conversationStyleTemplates)
                SizedBox(
                  key: Key('role-style-${style.id}'),
                  width: styleWidth,
                  child: _ChoiceCard(
                    title: style.title,
                    tagline: style.tagline,
                    selected: _styleId == style.id,
                    compact: true,
                    onTap: () => _selectStyle(style.id),
                  ),
                ),
              SizedBox(
                key: const Key('role-style-custom_style'),
                width: constraints.maxWidth,
                child: _ChoiceCard(
                  title: '自定义风格',
                  tagline: '自己描述 TA 的语气、节奏和相处方式。',
                  selected: _isCustomStyle,
                  compact: true,
                  onTap: () => _selectStyle(customStyleTemplateId),
                ),
              ),
            ],
          );
        },
      ),
      const SizedBox(height: AppSpacing.md),
      TextField(
        key: const Key('role-template-name'),
        controller: _name,
        maxLength: conversationRoleNameMaxLength,
        maxLengthEnforcement: MaxLengthEnforcement.none,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: '角色名称',
          errorText: nameTooLong ? '角色名称不能超过 40 个字' : null,
        ),
      ),
      if (!_isCustomIdentity) ...[
        const SizedBox(height: AppSpacing.md),
        TextField(
          key: const Key('role-template-brief'),
          controller: _brief,
          minLines: 2,
          maxLines: 4,
          maxLength: conversationRoleCreationTextMaxLength,
          maxLengthEnforcement: MaxLengthEnforcement.none,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: '身份补充',
            hintText: '例如：在伦敦读设计',
            alignLabelWithHint: true,
            errorText: briefTooLong ? '身份补充不能超过 300 个字' : null,
          ),
        ),
      ],
      if (_isCustomIdentity) ...[
        const SizedBox(height: AppSpacing.md),
        TextField(
          key: const Key('role-template-custom-identity'),
          controller: _customIdentity,
          minLines: 2,
          maxLines: 4,
          maxLength: conversationRoleCreationTextMaxLength,
          maxLengthEnforcement: MaxLengthEnforcement.none,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: '自定义身份',
            alignLabelWithHint: true,
            errorText:
                customIdentityLength > conversationRoleCreationTextMaxLength
                ? '自定义身份不能超过 300 个字'
                : null,
          ),
        ),
      ],
      if (_isCustomStyle) ...[
        const SizedBox(height: AppSpacing.md),
        TextField(
          key: const Key('role-template-custom-style'),
          controller: _customStyle,
          minLines: 2,
          maxLines: 4,
          maxLength: conversationRoleCreationTextMaxLength,
          maxLengthEnforcement: MaxLengthEnforcement.none,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: '自定义风格',
            hintText: '例如：偶尔冷幽默，但先认真接住我的话',
            alignLabelWithHint: true,
            errorText: customStyleTooLong ? '自定义风格不能超过 300 个字' : null,
          ),
        ),
      ],
      const SizedBox(height: AppSpacing.md),
      SizedBox(
        width: double.infinity,
        child: FilledButton(
          onPressed: _canContinue ? _submit : null,
          child: const Text('继续'),
        ),
      ),
    ];
  }
}

class _ChoiceCard extends StatelessWidget {
  const _ChoiceCard({
    super.key,
    required this.title,
    required this.tagline,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });

  final String title;
  final String tagline;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      onTap: onTap,
      padding: EdgeInsets.all(compact ? AppSpacing.md : AppSpacing.lg),
      spineColor: selected ? tokens.primary : null,
      borderColor: selected ? tokens.primary : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
              ),
              if (selected)
                Icon(Icons.check_circle, size: 18, color: tokens.primary),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            tagline,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
      ),
    );
  }
}
