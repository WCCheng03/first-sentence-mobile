import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/llm_settings_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/llm_provider_settings_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/llm_profile_editor_sheet.dart';

import '../../../support/local_ai_fakes.dart';

void main() {
  late AppDatabase db;
  late MemorySecureValueStore secure;
  late ProviderContainer container;

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    db = AppDatabase.forTesting(NativeDatabase.memory());
    secure = MemorySecureValueStore();
    container = ProviderContainer(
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
          home: const LlmProviderSettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('text settings expose drafts and hide connection tests', (
    tester,
  ) async {
    await pumpScreen(tester);
    await tester.tap(find.byKey(const Key('settings-text-add')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('llm-save-draft')), findsOneWidget);
    expect(find.byKey(const Key('llm-save')), findsOneWidget);
    expect(find.byKey(const Key('llm-test')), findsNothing);
    expect(find.text('测试连接'), findsNothing);
  });

  testWidgets('incomplete draft saves without activation or network', (
    tester,
  ) async {
    await pumpScreen(tester);
    await tester.tap(find.byKey(const Key('settings-text-add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('llm-name')), 'Draft only');
    await tester.enterText(find.byKey(const Key('llm-base-url')), '');
    await tester.enterText(find.byKey(const Key('llm-model')), '');

    final saveDraft = find.byKey(const Key('llm-save-draft'));
    await tester.ensureVisible(saveDraft);
    await tester.tap(saveDraft);
    await tester.pumpAndSettle();

    final profiles = await LlmProviderRepository(db)
        .listProfiles(SpaceId.guest());
    expect(profiles.single.isReady, isFalse);
    expect(secure.values.keys.where((key) => key.contains('llm')), isEmpty);
    expect(
      await LlmProviderRepository(db).activeProfile(SpaceId.guest()),
      isNull,
    );
  });

  testWidgets('text HTTP keeps the cleartext warning', (tester) async {
    await pumpScreen(tester);
    await tester.tap(find.byKey(const Key('settings-text-add')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('llm-base-url')),
      'http://localhost:8080/v1',
    );
    await tester.pump();

    expect(find.text(CleartextHttpWarning.message), findsOneWidget);
  });

  test('unknown notices are still styled as errors', () {
    expect(
      llmStatusLine(const LlmSettingsState().copyWith(notice: '配置失败'))?.isError,
      isTrue,
    );
    expect(
      llmStatusLine(const LlmSettingsState().copyWith(notice: '草稿已保存'))
          ?.isError,
      isFalse,
    );
  });
}
