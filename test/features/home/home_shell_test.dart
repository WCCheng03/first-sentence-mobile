import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/home/home_shell.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_home_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/local_ai_home_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_reminder_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_home_screen.dart';

import '../../support/harness.dart';

void main() {
  late Directory root;
  late app_db.AppDatabase db;
  late LocalAiHomeController localHome;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('home-shell-test-');
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    final roles = ConversationRoleRepository(db);
    final assets = VoiceAssetRepository(db, files);
    final sessions = LocalSessionRepository(db, files, assets);
    localHome = LocalAiHomeController(
      space: SpaceId.guest(),
      sessions: sessions,
      roles: roles,
      voices: LocalVoiceRepository(db),
      fishVoices: FishVoiceRepository(db),
      assets: assets,
    );
  });

  tearDown(() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  List<Override> overrides() => [
    appDatabaseProvider.overrideWithValue(db),
    spaceIdProvider.overrideWithValue(SpaceId.guest()),
    learningBootstrapProvider.overrideWith((ref) async {}),
    localAiHomeControllerProvider(SpaceId.guest())
        .overrideWith((ref) => localHome),
    learningHomeProvider.overrideWithValue(const AsyncData(null)),
    learningReminderConfigProvider.overrideWith(
      (ref) => Stream.value(LearningReminderConfig.defaults),
    ),
  ];

  testWidgets('opens directly on local learning with three tabs', (
    tester,
  ) async {
    await tester.pumpWidget(wrapApp(const HomeShell(), overrides: overrides()));
    await tester.pumpAndSettle();

    expect(find.text('学习'), findsWidgets);
    expect(find.text('AI 对话'), findsWidgets);
    expect(find.text('更多'), findsWidgets);
    expect(find.byType(LearningHomeScreen), findsOneWidget);
    expect(find.textContaining('登录'), findsNothing);
    // Practice is part of the study run now, so there is no tab for it.
    expect(find.text('练习'), findsNothing);
  });

  testWidgets('AI tab keeps the tab bar and opens local AI home', (
    tester,
  ) async {
    await tester.pumpWidget(wrapApp(const HomeShell(), overrides: overrides()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('AI 对话').last);
    await tester.pumpAndSettle();

    expect(find.byType(LocalAiHomeScreen), findsOneWidget);
    expect(find.text('学习'), findsOneWidget);
    expect(find.text('更多'), findsOneWidget);
  });

  testWidgets('opens directly on the tab requested by a reminder', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrapApp(const HomeShell(initialTab: 1), overrides: overrides()),
    );
    await tester.pumpAndSettle();

    expect(find.byType(LocalAiHomeScreen), findsOneWidget);
    final navigation = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(navigation.selectedIndex, 1);
  });

  testWidgets('switching to 更多 shows the local data hub', (tester) async {
    await tester.pumpWidget(wrapApp(const HomeShell(), overrides: overrides()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('更多').last);
    await tester.pumpAndSettle();

    expect(find.text('学习统计'), findsOneWidget);
    expect(find.text('数据管理'), findsOneWidget);
    expect(find.text('学习资料库'), findsNothing);
    expect(find.text('退出登录'), findsNothing);
    expect(find.textContaining('登录'), findsNothing);
  });

  testWidgets('home swipes need a second one inside the window to exit', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final methods = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemNavigator.pop') {
          methods.add(call.method);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      await tester.pumpWidget(
        wrapApp(const HomeShell(), overrides: overrides()),
      );
      await tester.pumpAndSettle();

      final navigator = Navigator.of(tester.element(find.byType(HomeShell)));
      await navigator.maybePop();
      await tester.pumpAndSettle();

      expect(find.text('再操作一遍退出'), findsOneWidget);
      expect(find.byKey(const Key('exit-confirmation-hint')), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(methods, isEmpty);

      await navigator.maybePop();
      await tester.pumpAndSettle();
      expect(methods, ['SystemNavigator.pop']);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('expanded width uses a navigation rail instead of a bottom bar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrapApp(const HomeShell(), overrides: overrides()));
    await tester.pumpAndSettle();

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
  });
}
