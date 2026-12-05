import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/conversation_type_tag.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/fish_voice_display.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

LocalSession _session({
  String profileName = 'Fish Audio',
  String? fishReferenceId = 'ref_ab12_34567890',
  TtsProviderKind provider = TtsProviderKind.fish,
  FishVoiceNameSource? fishVoiceNameSource,
}) {
  final now = DateTime.utc(2026, 12, 5);
  return LocalSession(
    id: 'session-1',
    spaceId: SpaceId.guest(),
    title: '测试对话',
    mode: LocalChatMode.general,
    voiceSnapshot: VoiceSnapshot.forTest(
      profileName: profileName,
      fishVoiceNameSource: fishVoiceNameSource,
    ),
    ttsContext: provider == TtsProviderKind.fish
        ? TtsExecutionContext.fish(
            model: FishTtsModel.s3Pro,
            referenceId: fishReferenceId ?? '',
          )
        : const TtsExecutionContext.mimo(),
    autoPlay: false,
    status: 'active',
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  test('uses the frozen Fish voice name', () {
    final session = _session(profileName: '小明的声音');

    expect(fishVoiceNameLabel(session), '小明的声音');
    expect(fishProviderDisplayLabel(session), 'Fish Audio · 小明的声音');
  });

  test('keeps user-selected names that resemble legacy placeholders', () {
    for (final profileName in ['Fish Audio', '旧版音色']) {
      final session = _session(
        profileName: profileName,
        fishVoiceNameSource: FishVoiceNameSource.userSelected,
      );

      expect(fishVoiceNameLabel(session), profileName);
      expect(fishProviderDisplayLabel(session), 'Fish Audio · $profileName');
    }
  });

  test('falls back to a truncated reference ID for legacy Fish sessions', () {
    final session = _session(profileName: 'Fish Audio');

    expect(fishVoiceNameLabel(session), 'ref_ab12…');
    expect(fishProviderDisplayLabel(session), 'Fish Audio · ref_ab12…');
  });

  test('treats the legacy loader placeholder as a missing Fish name', () {
    final session = _session(profileName: '旧版音色');

    expect(fishVoiceNameLabel(session), 'ref_ab12…');
    expect(fishProviderDisplayLabel(session), 'Fish Audio · ref_ab12…');
  });

  test('keeps the MiMo display label unchanged', () {
    final session = _session(
      profileName: 'MiMo 默认',
      fishReferenceId: null,
      provider: TtsProviderKind.mimo,
    );

    expect(fishProviderDisplayLabel(session), 'MiMo');
  });

  testWidgets('bounded tag ellipsizes a 40-character voice name', (
    tester,
  ) async {
    final label = List.filled(40, '声').join();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Center(child: ConversationTypeTag(label: label, maxWidth: 120)),
      ),
    );

    final tag = find.byType(ConversationTypeTag);
    final text = tester.widget<Text>(find.text(label));
    expect(tester.getSize(tag).width, lessThanOrEqualTo(120));
    expect(text.overflow, TextOverflow.ellipsis);
    expect(text.maxLines, 1);
    expect(tester.takeException(), isNull);
  });
}
