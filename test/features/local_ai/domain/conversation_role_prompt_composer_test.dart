import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role_prompt_composer.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_style.dart';

void main() {
  group('RolePromptComposer.compose', () {
    test('composes a built-in identity and style', () {
      final result = RolePromptComposer().compose(
        templateId: 'peer_roommate',
        styleId: 'humorous_banter',
        name: 'Mia',
      );

      final template = conversationRoleTemplateById('peer_roommate')!;
      final style = conversationStyleTemplateById('humorous_banter')!;
      expect(result.directorFields.identity, contains('同龄朋友'));
      expect(result.directorFields.identity, template.identity);
      expect(result.directorFields.conversationStyle, style.prompt);
      expect(result.tagline, '同龄室友 · 幽默打趣');
      expect(result.voiceDesignPrompt, template.voiceSeed);
      expect(result.directorPrompt, contains('【对话风格】'));
      expect(
        result.directorPrompt,
        contains('以下风格优先于其他段落中关于语气、节奏、幽默、施压、纠错和追问的描述。'),
      );
      expect(
        result.directorPrompt.indexOf('【角色】'),
        lessThan(result.directorPrompt.indexOf('【对话风格】')),
      );
      expect(
        result.directorPrompt.indexOf('【对话风格】'),
        lessThan(result.directorPrompt.indexOf('【说话习惯】')),
      );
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
              voiceDesignPrompt: composed.voiceDesignPrompt,
              directorPrompt: composed.directorPrompt,
            ),
            isNull,
            reason: '${template.id} with ${style.id} should be valid',
          );
        }
      }
    });

    test('uses a built-in identity brief and truncates its tagline', () {
      final template = conversationRoleTemplateById('peer_roommate')!;
      final brief = List.filled(81, '😀').join();

      final composed = RolePromptComposer().compose(
        templateId: template.id,
        styleId: 'relaxed_casual',
        name: 'Mia',
        brief: brief,
      );

      expect(
        composed.directorFields.identity,
        '${template.identity}\n用户补充：$brief',
      );
      expect(composed.directorFields.userBrief, brief);
      expect(composed.tagline, List.filled(80, '😀').join());
      expect(composed.directorPrompt, contains('用户补充：$brief'));
    });

    test(
      'composes custom identity and style without neutral filler sections',
      () {
        final custom = RolePromptComposer().compose(
          templateId: customIdentityTemplateId,
          styleId: customStyleTemplateId,
          name: 'Mia',
          customIdentity: '一位在伦敦生活的独立书店老板。',
          customStyle: '像老朋友一样直接，偶尔冷幽默。',
        );

        expect(custom.directorFields.identity, '一位在伦敦生活的独立书店老板。');
        expect(custom.directorFields.conversationStyle, '像老朋友一样直接，偶尔冷幽默。');
        expect(custom.tagline, '自定义身份 · 自定义风格');
        expect(custom.directorPrompt, isNot(contains('【说话习惯】')));
        expect(custom.directorPrompt, isNot(contains('【表演】')));
        expect(custom.directorPrompt, isNot(contains('【语言练习】')));
        expect(custom.voiceDesignPrompt, '自然、清晰、贴近真实对话的声音，语速中等，不播音腔。');
      },
    );

    test('does not append an identity brief for a custom identity', () {
      final custom = RolePromptComposer().compose(
        templateId: customIdentityTemplateId,
        styleId: 'calm_analytical',
        name: 'Mia',
        brief: '这段补充不应进入自定义身份',
        customIdentity: '一位独立书店老板。',
      );

      expect(custom.directorFields.identity, '一位独立书店老板。');
      expect(custom.directorPrompt, isNot(contains('用户补充：')));
      expect(custom.directorPrompt, isNot(contains('这段补充不应进入自定义身份')));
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

    test('rejects empty, whitespace-only, or overlong custom style', () {
      for (final customStyle in ['', '   ', List.filled(301, '风').join()]) {
        expect(
          composer.validateCreationInput(
            templateId: 'peer_roommate',
            styleId: customStyleTemplateId,
            customStyle: customStyle,
          ),
          isNotNull,
          reason: 'custom style should be invalid: ${customStyle.runes.length}',
        );
      }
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

    test('compose rejects unknown ids and invalid custom input', () {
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
      expect(
        () => composer.compose(
          templateId: 'peer_roommate',
          styleId: customStyleTemplateId,
          name: 'Mia',
          customStyle: '   ',
        ),
        throwsArgumentError,
      );
    });
  });

  group('RolePromptComposer.buildDirectorPrompt', () {
    test('keeps the legacy four-section output byte-for-byte unchanged', () {
      const fields = DirectorFields(
        identity: '一位在中国生活的朋友。',
        speechHabits: '短句，先回应再追问。',
        performance: '语速自然，句尾轻。',
        languagePractice: '用目标语言，每次纠一个表达。',
      );

      final prompt = RolePromptComposer().buildDirectorPrompt(
        name: 'Mia',
        fields: fields,
      );

      expect(
        prompt,
        '【角色】\n'
        'Mia\n'
        '一位在中国生活的朋友。\n'
        '\n'
        '【说话习惯】\n'
        '短句，先回应再追问。\n'
        '\n'
        '【表演】\n'
        '语速自然，句尾轻。\n'
        '\n'
        '【语言练习】\n'
        '用目标语言，每次纠一个表达。',
      );
    });

    test('places style after the role and omits every empty section', () {
      const fields = DirectorFields(
        identity: '一位独立书店老板。',
        speechHabits: '',
        performance: '',
        languagePractice: '',
        conversationStyle: '直接，偶尔冷幽默。',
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
        '【对话风格】\n'
        '以下风格优先于其他段落中关于语气、节奏、幽默、施压、纠错和追问的描述。\n'
        '直接，偶尔冷幽默。',
      );
    });
  });

  group('RolePromptComposer.validateRoleDraft', () {
    const composer = RolePromptComposer();

    test('accepts every field at its upper boundary', () {
      expect(
        composer.validateRoleDraft(
          name: List.filled(40, '名').join(),
          tagline: List.filled(80, '简').join(),
          voiceDesignPrompt: List.filled(300, '声').join(),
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
          voiceDesignPrompt: '音色',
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
          voiceDesignPrompt: '音色',
          directorPrompt: '导演',
        ),
        isNotNull,
      );
      expect(
        composer.validateRoleDraft(
          name: '   ',
          tagline: '简介',
          voiceDesignPrompt: '音色',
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
          voiceDesignPrompt: '音色',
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
          voiceDesignPrompt: '音色',
          directorPrompt: '导演',
        ),
        isNotNull,
      );
    });

    test('rejects empty, whitespace-only, or overlong voice prompts', () {
      for (final prompt in ['', '   ', List.filled(301, '声').join()]) {
        expect(
          composer.validateRoleDraft(
            name: 'Mia',
            tagline: '简介',
            voiceDesignPrompt: prompt,
            directorPrompt: '导演',
          ),
          isNotNull,
          reason: 'voice prompt should be invalid: ${prompt.runes.length}',
        );
      }
    });

    test('rejects empty, whitespace-only, or overlong director prompts', () {
      for (final prompt in ['', '   ', List.filled(1201, '导').join()]) {
        expect(
          composer.validateRoleDraft(
            name: 'Mia',
            tagline: '简介',
            voiceDesignPrompt: '音色',
            directorPrompt: prompt,
          ),
          isNotNull,
          reason: 'director prompt should be invalid: ${prompt.runes.length}',
        );
      }
    });
  });
}
