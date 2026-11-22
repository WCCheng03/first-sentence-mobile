import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role_prompt_composer.dart';

void main() {
  group('RolePromptComposer.compose', () {
    test('all built-in templates produce valid prompts', () {
      const composer = RolePromptComposer();

      for (final template in conversationRoleTemplates) {
        final composed = composer.compose(
          template: template,
          name: 'Mia',
          brief: '',
        );

        expect(composed.voiceDesignPrompt, template.voiceSeed);
        expect(
          composer.validateRoleDraft(
            name: 'Mia',
            tagline: composed.tagline,
            voiceDesignPrompt: composed.voiceDesignPrompt,
            directorPrompt: composed.directorPrompt,
          ),
          isNull,
          reason: '${template.id} should produce a valid role draft',
        );
      }
    });

    test('combines the template seed with a user brief', () {
      final template = conversationRoleTemplateById('peer_roommate')!;
      const brief = '在伦敦读设计的中国留学生室友';

      final composed = RolePromptComposer().compose(
        template: template,
        name: 'Mia',
        brief: brief,
      );

      expect(composed.voiceDesignPrompt, template.voiceSeed);
      expect(composed.tagline, brief);
      expect(
        composed.directorFields.identity,
        '${template.identity}\n用户补充：$brief',
      );
      expect(composed.directorFields.speechHabits, template.speechHabits);
      expect(composed.directorFields.performance, template.performance);
      expect(
        composed.directorFields.languagePractice,
        template.languagePractice,
      );
      expect(composed.directorFields.userBrief, brief);

      final prompt = composed.directorPrompt;
      expect(prompt, contains('【角色】'));
      expect(prompt, contains('Mia'));
      expect(prompt, contains('用户补充：$brief'));
      expect(prompt, contains('【说话习惯】'));
      expect(prompt, contains('【表演】'));
      expect(prompt, contains('【语言练习】'));
      expect(prompt.indexOf('【角色】'), lessThan(prompt.indexOf('【说话习惯】')));
      expect(prompt.indexOf('【说话习惯】'), lessThan(prompt.indexOf('【表演】')));
      expect(prompt.indexOf('【表演】'), lessThan(prompt.indexOf('【语言练习】')));
    });

    test('uses the template identity and tagline when the brief is empty', () {
      final template = conversationRoleTemplateById('patient_tutor')!;

      final composed = RolePromptComposer().compose(
        template: template,
        name: '小夏',
        brief: '',
      );

      expect(composed.tagline, template.tagline);
      expect(composed.directorFields.identity, template.identity);
      expect(composed.directorFields.userBrief, isEmpty);
      expect(composed.directorPrompt, isNot(contains('用户补充：')));
    });

    test('truncates a non-empty tagline to the first 80 runes', () {
      final brief = List.filled(81, '😀').join();

      final composed = RolePromptComposer().compose(
        template: conversationRoleTemplateById('storyteller')!,
        name: '阿远',
        brief: brief,
      );

      expect(composed.tagline, List.filled(80, '😀').join());
      expect(composed.tagline.runes.length, 80);
      expect(composed.directorFields.identity, endsWith('用户补充：$brief'));
    });
  });

  group('RolePromptComposer.buildDirectorPrompt', () {
    test('emits the four sections in the required order', () {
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
