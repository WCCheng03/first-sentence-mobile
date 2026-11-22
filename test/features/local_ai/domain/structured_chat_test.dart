import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_home_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_chat.dart';

void main() {
  const validJson = {
    'situation': '你刚到咖啡店。',
    'assistantRole': '咖啡店店员',
    'userRole': '第一次来这家店的顾客',
    'goal': '练习点单、询问饮品和确认价格。',
    'openingParty': 'assistant',
    'userOpeningHint': null,
  };

  test('valid scene round-trips through JSON', () {
    final scene = StructuredChatScene.fromJson(validJson);
    expect(scene.situation, '你刚到咖啡店。');
    expect(scene.assistantRole, '咖啡店店员');
    expect(scene.userRole, '第一次来这家店的顾客');
    expect(scene.goal, '练习点单、询问饮品和确认价格。');
    expect(scene.openingParty, StructuredChatOpeningParty.assistant);
    expect(scene.userOpeningHint, isNull);

    final decoded = StructuredChatScene.fromJson(scene.toJson());
    expect(decoded.situation, '你刚到咖啡店。');
    expect(decoded.assistantRole, '咖啡店店员');
    expect(decoded.userRole, '第一次来这家店的顾客');
    expect(decoded.goal, '练习点单、询问饮品和确认价格。');
    expect(decoded.openingParty, StructuredChatOpeningParty.assistant);
    expect(decoded.userOpeningHint, isNull);
  });

  test('user opening requires and keeps a Chinese hint', () {
    final scene = StructuredChatScene.fromJson({
      ...validJson,
      'openingParty': 'user',
      'userOpeningHint': '先说你好',
    });
    expect(scene.openingParty, StructuredChatOpeningParty.user);
    expect(scene.userOpeningHint, '先说你好');
    final decoded = StructuredChatScene.fromJson(scene.toJson());
    expect(decoded.userOpeningHint, '先说你好');
  });

  test('assistant scene must not carry a user hint', () {
    expect(
      () => StructuredChatScene.fromJson({
        ...validJson,
        'openingParty': 'assistant',
        'userOpeningHint': '先说你好',
      }),
      throwsFormatException,
    );
  });

  test('user scene without a hint is rejected', () {
    expect(
      () =>
          StructuredChatScene.fromJson({...validJson, 'openingParty': 'user'}),
      throwsFormatException,
    );
  });

  test('unknown opening party is rejected', () {
    expect(
      () => StructuredChatScene.fromJson({
        ...validJson,
        'openingParty': 'narrator',
      }),
      throwsFormatException,
    );
  });

  test('missing, blank or overlong text fields are rejected', () {
    for (final field in const [
      'situation',
      'assistantRole',
      'userRole',
      'goal',
    ]) {
      expect(
        () => StructuredChatScene.fromJson({...validJson, field: null}),
        throwsFormatException,
        reason: '$field must not be null',
      );
      expect(
        () => StructuredChatScene.fromJson({...validJson, field: '   '}),
        throwsFormatException,
        reason: '$field must not be blank',
      );
      expect(
        () => StructuredChatScene.fromJson({...validJson, field: 'a' * 501}),
        throwsFormatException,
        reason: '$field must be at most 500 characters',
      );
    }
  });

  test('fields must contain at least one Han character', () {
    expect(
      () => StructuredChatScene.fromJson({
        ...validJson,
        'situation': 'You arrive at a coffee shop.',
      }),
      throwsFormatException,
    );
  });

  test('overlong user opening hint is rejected', () {
    final hint = '你好，请用中文提示我如何开场。${'很' * 300}';
    expect(hint.length, greaterThan(300));
    expect(
      () => StructuredChatScene.fromJson({
        ...validJson,
        'openingParty': 'user',
        'userOpeningHint': hint,
      }),
      throwsFormatException,
    );
  });

  test(
    'structured draft and local session carry language, level and topic',
    () {
      final now = DateTime.utc(2026, 11, 4);
      const draft = StructuredChatDraft(
        languageCode: 'en',
        languageName: '英语',
        level: 'B1',
        topic: '在咖啡店点单',
      );
      final session = LocalSession(
        id: 'session',
        spaceId: SpaceId.guest(),
        title: '对话 1',
        mode: LocalChatMode.structured,
        languageCode: draft.languageCode,
        languageName: draft.languageName,
        level: draft.level,
        topic: draft.topic,
        voiceSnapshot: VoiceSnapshot.forTest(),
        autoPlay: true,
        status: 'active',
        createdAt: now,
        updatedAt: now,
      );

      expect(session.languageCode, 'en');
      expect(session.languageName, '英语');
      expect(session.level, 'B1');
      expect(session.topic, '在咖啡店点单');
    },
  );
  test('text fields are trimmed before validation and storage', () {
    final scene = StructuredChatScene.fromJson({
      ...validJson,
      'situation': '  你刚到咖啡店。  ',
      'userOpeningHint': null,
    });
    expect(scene.situation, '你刚到咖啡店。');
  });
}
