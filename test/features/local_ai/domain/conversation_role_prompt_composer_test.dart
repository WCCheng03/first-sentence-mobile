import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role_prompt_composer.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_style.dart';

void main() {
  test('template default styles match the confirmed mapping', () {
    expect(
      defaultConversationStyleIdForTemplate('patient_tutor'),
      relaxedCasualStyleId,
    );
    expect(
      defaultConversationStyleIdForTemplate('strict_interviewer'),
      'pressure_strict',
    );
    expect(
      defaultConversationStyleIdForTemplate('peer_roommate'),
      relaxedCasualStyleId,
    );
    expect(
      defaultConversationStyleIdForTemplate('storyteller'),
      'dramatic_expressive',
    );
    expect(
      defaultConversationStyleIdForTemplate(customIdentityTemplateId),
      relaxedCasualStyleId,
    );
  });

  test('composeDraft permits a blank custom identity draft', () {
    final result = const RolePromptComposer().composeDraft(
      templateId: customIdentityTemplateId,
      name: '',
    );
    expect(result.directorFields.identity, isEmpty);
    expect(result.tagline, isEmpty);
  });

  test('explicit tagline overrides the template and may be cleared', () {
    for (final tagline in ['伦敦设计学生', '']) {
      final result = const RolePromptComposer().compose(
        templateId: 'peer_roommate',
        styleId: relaxedCasualStyleId,
        name: 'Mia',
        tagline: tagline,
      );
      expect(result.tagline, tagline);
    }
  });

  group('RolePromptComposer.compose', () {
    test('composes a built-in identity and style', () {
      final result = RolePromptComposer().compose(
        templateId: 'peer_roommate',
        styleId: 'humorous_banter',
        name: 'Mia',
      );

      final template = conversationRoleTemplateById('peer_roommate')!;
      final style = conversationStyleTemplateById('humorous_banter')!;
      expect(result.directorFields.identity, template.identity);
      expect(result.directorFields.stylePresetId, 'humorous_banter');
      expect(result.directorFields.expressionStyle, style.prompt);
      expect(result.directorFields.conversationStyle, isEmpty);
      expect(result.tagline, template.tagline);
      expect(result.directorPrompt, contains('【表达方式】'));
      expect(result.directorPrompt, contains(style.prompt));
    });

    test('all built-in identity and style combinations are valid', () {
      const composer = RolePromptComposer();

      for (final template in conversationRoleTemplates) {
        for (final style in conversationStyleTemplates) {
          final composed = composer.compose(
            templateId: template.id,
            styleId: style.id,
            name: 'Mia',
          );

          expect(
            composer.validateRoleDraft(
              name: 'Mia',
              tagline: composed.tagline,
              directorPrompt: composed.directorPrompt,
            ),
            isNull,
            reason: '${template.id} with ${style.id} should be valid',
          );
        }
      }
    });

    test('built-in templates seed only text-level role guidance', () {
      const deliveryTerms = [
        '播音',
        '朗读',
        '语速',
        '音色',
        '停顿',
        '重音',
        '吐字',
        '低音',
        '情绪',
      ];
      const composer = RolePromptComposer();

      for (final template in conversationRoleTemplates) {
        final composed = composer.compose(
          templateId: template.id,
          styleId: relaxedCasualStyleId,
          name: 'Mia',
        );
        for (final term in deliveryTerms) {
          expect(
            composed.directorPrompt,
            isNot(contains(term)),
            reason: '${template.id} should not seed audio wording: $term',
          );
        }
      }
    });

    test('preset styles seed consistent structured instructions', () {
      const composer = RolePromptComposer();
      const expected =
          <
            String,
            ({
              RoleResponseLength responseLength,
              RoleInitiative initiative,
              RoleFollowUp followUp,
              RoleHumor humor,
              RoleCorrection correction,
            })
          >{
            'humorous_banter': (
              responseLength: RoleResponseLength.balanced,
              initiative: RoleInitiative.balanced,
              followUp: RoleFollowUp.balanced,
              humor: RoleHumor.light,
              correction: RoleCorrection.gentle,
            ),
            'pressure_strict': (
              responseLength: RoleResponseLength.concise,
              initiative: RoleInitiative.leading,
              followUp: RoleFollowUp.frequent,
              humor: RoleHumor.none,
              correction: RoleCorrection.direct,
            ),
            'relaxed_casual': (
              responseLength: RoleResponseLength.balanced,
              initiative: RoleInitiative.balanced,
              followUp: RoleFollowUp.rare,
              humor: RoleHumor.none,
              correction: RoleCorrection.gentle,
            ),
            'gentle_encouragement': (
              responseLength: RoleResponseLength.balanced,
              initiative: RoleInitiative.balanced,
              followUp: RoleFollowUp.balanced,
              humor: RoleHumor.none,
              correction: RoleCorrection.gentle,
            ),
            'calm_analytical': (
              responseLength: RoleResponseLength.concise,
              initiative: RoleInitiative.balanced,
              followUp: RoleFollowUp.rare,
              humor: RoleHumor.none,
              correction: RoleCorrection.balanced,
            ),
            'enthusiastic_support': (
              responseLength: RoleResponseLength.balanced,
              initiative: RoleInitiative.leading,
              followUp: RoleFollowUp.balanced,
              humor: RoleHumor.light,
              correction: RoleCorrection.gentle,
            ),
            'dramatic_expressive': (
              responseLength: RoleResponseLength.detailed,
              initiative: RoleInitiative.leading,
              followUp: RoleFollowUp.balanced,
              humor: RoleHumor.light,
              correction: RoleCorrection.balanced,
            ),
          };

      for (final entry in expected.entries) {
        final composed = composer.compose(
          templateId: 'peer_roommate',
          styleId: entry.key,
          name: 'Mia',
        );
        final fields = composed.directorFields;
        expect(
          fields.responseLength,
          entry.value.responseLength,
          reason: '${entry.key} response length',
        );
        expect(
          fields.initiative,
          entry.value.initiative,
          reason: '${entry.key} initiative',
        );
        expect(
          fields.followUp,
          entry.value.followUp,
          reason: '${entry.key} follow-up',
        );
        expect(fields.humor, entry.value.humor, reason: '${entry.key} humor');
        expect(
          fields.correction,
          entry.value.correction,
          reason: '${entry.key} correction',
        );
      }
    });

    test('brief affects userBrief but no longer replaces tagline', () {
      final result = const RolePromptComposer().compose(
        templateId: 'peer_roommate',
        styleId: relaxedCasualStyleId,
        name: 'Mia',
        brief: '在伦敦读设计',
      );
      expect(result.directorFields.userBrief, '在伦敦读设计');
      expect(
        result.tagline,
        conversationRoleTemplateById('peer_roommate')!.tagline,
      );
    });

    test('custom expression style is compiled into the text prompt', () {
      final result = const RolePromptComposer().compose(
        templateId: customIdentityTemplateId,
        styleId: customStyleTemplateId,
        name: 'Mia',
        customIdentity: '独立书店老板',
        customStyle: '先接住对方，再给一个具体表达',
      );

      expect(result.directorFields.stylePresetId, customStyleTemplateId);
      expect(result.directorFields.expressionStyle, '先接住对方，再给一个具体表达');
      expect(result.directorPrompt, contains('【表达方式】'));
      expect(result.directorPrompt, contains('先接住对方'));
    });

    test(
      'composes custom identity and style without legacy filler sections',
      () {
        final custom = RolePromptComposer().compose(
          templateId: customIdentityTemplateId,
          styleId: customStyleTemplateId,
          name: 'Mia',
          customIdentity: '一位在伦敦生活的独立书店老板。',
          customStyle: '像老朋友一样直接，偶尔冷幽默。',
        );

        expect(custom.directorFields.identity, '一位在伦敦生活的独立书店老板。');
        expect(custom.tagline, isEmpty);
        expect(custom.directorPrompt, isNot(contains('补充设定')));
      },
    );

    test('maps a legacy brief to userBrief for a custom identity', () {
      final custom = RolePromptComposer().compose(
        templateId: customIdentityTemplateId,
        styleId: 'calm_analytical',
        name: 'Mia',
        brief: '在伦敦读设计',
        customIdentity: '一位独立书店老板。',
      );

      expect(custom.directorFields.identity, '一位独立书店老板。');
      expect(custom.directorFields.userBrief, '在伦敦读设计');
      expect(custom.directorPrompt, contains('用户补充：在伦敦读设计'));
    });
  });

  group('RolePromptComposer.validateCreationInput', () {
    const composer = RolePromptComposer();

    test('accepts valid built-in, custom, and upper-bound inputs', () {
      expect(
        composer.validateCreationInput(
          templateId: 'patient_tutor',
          styleId: 'relaxed_casual',
          brief: List.filled(300, '补').join(),
        ),
        isNull,
      );
      expect(
        composer.validateCreationInput(
          templateId: customIdentityTemplateId,
          styleId: customStyleTemplateId,
          customIdentity: List.filled(300, '身').join(),
          customStyle: List.filled(300, '风').join(),
        ),
        isNull,
      );
    });

    test('rejects empty, whitespace-only, or overlong custom identity', () {
      for (final customIdentity in ['', '   ', List.filled(301, '身').join()]) {
        expect(
          composer.validateCreationInput(
            templateId: customIdentityTemplateId,
            styleId: 'calm_analytical',
            customIdentity: customIdentity,
          ),
          isNotNull,
          reason:
              'custom identity should be invalid: ${customIdentity.runes.length}',
        );
      }
    });

    test('allows blank custom style but rejects an overlong one', () {
      for (final customStyle in ['', '   ']) {
        expect(
          composer.validateCreationInput(
            templateId: 'peer_roommate',
            styleId: customStyleTemplateId,
            customStyle: customStyle,
          ),
          isNull,
          reason: 'advanced custom fields may all use defaults',
        );
      }
      expect(
        composer.validateCreationInput(
          templateId: 'peer_roommate',
          styleId: customStyleTemplateId,
          customStyle: List.filled(301, '风').join(),
        ),
        isNotNull,
      );
    });

    test('rejects an identity brief longer than 300 runes', () {
      expect(
        composer.validateCreationInput(
          templateId: 'peer_roommate',
          styleId: 'humorous_banter',
          brief: List.filled(301, '补').join(),
        ),
        isNotNull,
      );
    });

    test('rejects an overlong legacy brief for a custom identity', () {
      expect(
        composer.validateCreationInput(
          templateId: customIdentityTemplateId,
          styleId: relaxedCasualStyleId,
          customIdentity: '独立书店老板',
          brief: List.filled(301, '补').join(),
        ),
        isNotNull,
      );
    });

    test('rejects unknown identity and style ids', () {
      expect(
        composer.validateCreationInput(
          templateId: 'missing_identity',
          styleId: 'humorous_banter',
        ),
        isNotNull,
      );
      expect(
        composer.validateCreationInput(
          templateId: 'peer_roommate',
          styleId: 'missing_style',
        ),
        isNotNull,
      );
    });

    test('compose rejects unknown ids and accepts empty custom style', () {
      expect(
        () => composer.compose(
          templateId: 'missing_identity',
          styleId: 'humorous_banter',
          name: 'Mia',
        ),
        throwsArgumentError,
      );
      expect(
        () => composer.compose(
          templateId: 'peer_roommate',
          styleId: 'missing_style',
          name: 'Mia',
        ),
        throwsArgumentError,
      );
      final result = composer.compose(
        templateId: 'peer_roommate',
        styleId: customStyleTemplateId,
        name: 'Mia',
        customStyle: '   ',
      );
      expect(result.directorFields.expressionStyle, isEmpty);
      expect(result.directorFields.responseLength, RoleResponseLength.balanced);
    });
  });

  group('RolePromptComposer.buildDirectorPrompt', () {
    test('compiles structured sections in the required order', () {
      const fields = DirectorFields(
        identity: '一位独立书店老板。',
        stylePresetId: 'custom_style',
        relationship: '平等的老朋友',
        personality: '好奇心强，坦率',
        tone: '轻松自然',
        expressionStyle: '少用感叹句，描述具体',
        responseLength: RoleResponseLength.detailed,
        initiative: RoleInitiative.leading,
        followUp: RoleFollowUp.frequent,
        humor: RoleHumor.light,
        correction: RoleCorrection.gentle,
        correctionNote: '先复述再给自然说法',
        boundaries: '不评价外貌',
        speechHabits: '短句，先回应再追问。',
        performance: '语速自然，句尾轻。',
        languagePractice: '每次纠一个表达。',
        conversationStyle: '像老朋友一样直接。',
        userBrief: '喜欢讨论小说。',
      );

      final prompt = RolePromptComposer().buildDirectorPrompt(
        name: 'Mia',
        fields: fields,
      );

      expect(
        prompt,
        '【角色】\n'
        'Mia\n'
        '一位独立书店老板。\n'
        '\n'
        '【与用户的关系】\n'
        '平等的老朋友\n'
        '\n'
        '【性格与整体语气】\n'
        '性格：好奇心强，坦率\n'
        '语气：轻松自然\n'
        '\n'
        '【表达方式】\n'
        '少用感叹句，描述具体\n'
        '\n'
        '【回复长度】\n'
        '充分\n'
        '\n'
        '【主动程度】\n'
        '主动推进\n'
        '\n'
        '【追问频率】\n'
        '多\n'
        '\n'
        '【幽默程度】\n'
        '偶尔\n'
        '\n'
        '【纠错方式】\n'
        '温和\n'
        '补充说明：先复述再给自然说法\n'
        '\n'
        '【表达边界】\n'
        '不评价外貌\n'
        '\n'
        '【补充设定】\n'
        '旧版对话风格：像老朋友一样直接。\n'
        '说话习惯：短句，先回应再追问。\n'
        '表演：语速自然，句尾轻。\n'
        '语言练习：每次纠一个表达。\n'
        '用户补充：喜欢讨论小说。',
      );
    });

    test('legacy fields are preserved as final supplements', () {
      const fields = DirectorFields(
        identity: '一位在中国生活的朋友。',
        speechHabits: '短句，先回应再追问。',
        performance: '语速自然，句尾轻。',
        languagePractice: '用目标语言，每次纠一个表达。',
        conversationStyle: '直接，偶尔冷幽默。',
        userBrief: '喜欢讨论小说。',
      );

      final prompt = RolePromptComposer().buildDirectorPrompt(
        name: 'Mia',
        fields: fields,
      );

      expect(prompt, contains('【角色】'));
      expect(prompt, isNot(contains('【表达方式】')));
      expect(prompt, contains('【补充设定】'));
      expect(prompt, contains('旧版对话风格：直接，偶尔冷幽默。'));
      expect(prompt, contains('说话习惯：短句，先回应再追问。'));
      expect(prompt, contains('表演：语速自然，句尾轻。'));
      expect(prompt, contains('语言练习：用目标语言，每次纠一个表达。'));
      expect(prompt, contains('用户补充：喜欢讨论小说。'));
      expect(prompt.indexOf('【表达边界】'), lessThan(prompt.indexOf('【补充设定】')));
      expect(prompt.indexOf('【补充设定】'), greaterThan(-1));
    });
  });

  group('RolePromptComposer.validateRoleDraft', () {
    const composer = RolePromptComposer();

    test('accepts every field at its upper boundary', () {
      expect(
        composer.validateRoleDraft(
          name: List.filled(40, '名').join(),
          tagline: List.filled(80, '简').join(),
          directorPrompt: List.filled(1200, '导').join(),
        ),
        isNull,
      );
    });

    test('accepts an empty optional tagline', () {
      expect(
        composer.validateRoleDraft(
          name: 'Mia',
          tagline: '',
          directorPrompt: '导演',
        ),
        isNull,
      );
    });

    test('rejects an empty or whitespace-only name', () {
      expect(
        composer.validateRoleDraft(
          name: '',
          tagline: '简介',
          directorPrompt: '导演',
        ),
        isNotNull,
      );
      expect(
        composer.validateRoleDraft(
          name: '   ',
          tagline: '简介',
          directorPrompt: '导演',
        ),
        isNotNull,
      );
    });

    test('rejects a name longer than 40 runes', () {
      expect(
        composer.validateRoleDraft(
          name: List.filled(41, '名').join(),
          tagline: '简介',
          directorPrompt: '导演',
        ),
        isNotNull,
      );
    });

    test('rejects a tagline longer than 80 runes', () {
      expect(
        composer.validateRoleDraft(
          name: 'Mia',
          tagline: List.filled(81, '简').join(),
          directorPrompt: '导演',
        ),
        isNotNull,
      );
    });

    test('rejects empty, whitespace-only, or overlong director prompts', () {
      for (final prompt in ['', '   ', List.filled(1201, '导').join()]) {
        expect(
          composer.validateRoleDraft(
            name: 'Mia',
            tagline: '简介',
            directorPrompt: prompt,
          ),
          isNotNull,
          reason: 'director prompt should be invalid: ${prompt.runes.length}',
        );
      }
    });
  });
}
