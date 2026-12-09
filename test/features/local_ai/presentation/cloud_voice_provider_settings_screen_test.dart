import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/cloud_voice_provider_settings_screen.dart';

import '../../../support/local_ai_fakes.dart';

void main() {
  Future<void> pumpScreen(WidgetTester tester, AiModality modality) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final secure = MemorySecureValueStore();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureValueStoreProvider.overrideWithValue(secure),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(db.close);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildAppTheme(),
          home: CloudVoiceProviderSettingsScreen(modality: modality),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('ASR settings expose add and no connection test', (tester) async {
    await pumpScreen(tester, AiModality.asr);

    expect(find.byKey(const Key('cloud-voice-add')), findsOneWidget);
    expect(find.text('测试连接'), findsNothing);
    expect(find.textContaining('下次开始录音时生效'), findsOneWidget);
  });

  testWidgets('TTS settings retain voice library and preview entry', (
    tester,
  ) async {
    await pumpScreen(tester, AiModality.tts);

    expect(find.byKey(const Key('tts-voice-library')), findsOneWidget);
    expect(find.text('声音库与试听'), findsOneWidget);
  });

  testWidgets('custom voice rejects http before saving', (tester) async {
    await pumpScreen(tester, AiModality.asr);
    await tester.tap(find.byKey(const Key('cloud-voice-add')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('cloud-voice-base-url')),
      'http://voice.example.com/v1',
    );
    await tester.enterText(
      find.byKey(const Key('cloud-voice-model')),
      'whisper-1',
    );
    await tester.enterText(
      find.byKey(const Key('cloud-voice-api-key')),
      'secret',
    );
    final save = find.byKey(const Key('cloud-voice-save-activate'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(find.text('语音配置只允许 HTTPS 地址'), findsOneWidget);
  });

  testWidgets('Fish default voice can be cleared without deleting config', (
    tester,
  ) async {
    await pumpScreen(tester, AiModality.tts);
    await tester.tap(find.byKey(const Key('cloud-voice-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cloud-voice-preset-fish_tts')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('fish-default-voice')), findsOneWidget);
    expect(find.text('清除默认'), findsOneWidget);
  });
}
