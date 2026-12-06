import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/conversation_role_audition_service.dart';
import 'package:first_sentence_mobile/features/local_ai/application/conversation_role_editor_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart'
    as role_repo;
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_style.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/conversation_role_editor_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/conversation_role_library_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/conversation_role_audition_view.dart';

import '../../../support/harness.dart';

import '../../../support/local_ai_fakes.dart';

void main() {
  late Directory root;
  late app_db.AppDatabase db;
  late LocalAiFileStore files;
  late role_repo.ConversationRoleRepository roles;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('role-editor-screen-');
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    files = LocalAiFileStore(root);
    roles = role_repo.ConversationRoleRepository(db);
  });

  tearDown(() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  List<Override> baseOverrides() => [
    appDatabaseProvider.overrideWithValue(db),
    localAiFileStoreProvider.overrideWithValue(files),
  ];

  Widget editorApp({
    String? templateId,
    String? styleId,
    String? name,
    String? tagline,
    String? brief,
    String? customIdentity,
    String? customStyle,
    String? styleFieldsJson,
    bool audition = false,
    bool returnRoleId = false,
    String? roleId,
    List<Override> extraOverrides = const [],
  }) {
    return ProviderScope(
      overrides: [...baseOverrides(), ...extraOverrides],
      child: MaterialApp(
        theme: buildAppTheme(),
        navigatorObservers: [conversationRoleEditorRouteObserver],
        home: ConversationRoleEditorScreen(
          space: SpaceId.guest(),
          roleId: roleId,
          templateId: templateId,
          styleId: styleId,
          name: name,
          tagline: tagline,
          brief: brief,
          customIdentity: customIdentity,
          customStyle: customStyle,
          styleFieldsJson: styleFieldsJson,
          startInAudition: audition,
          returnRoleId: returnRoleId,
        ),
      ),
    );
  }

  /// A launcher page so the AppBar back button is available for the
  /// unsaved-changes confirmation test.
  Widget launcherApp(Widget page, {List<Override> extraOverrides = const []}) {
    return ProviderScope(
      overrides: [...baseOverrides(), ...extraOverrides],
      child: MaterialApp(
        theme: buildAppTheme(),
        navigatorObservers: [conversationRoleEditorRouteObserver],
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () =>
                    Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: (_) => page)),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget selectionLauncher({
    required ValueChanged<String?> onResult,
    List<Override> extraOverrides = const [],
  }) {
    return ProviderScope(
      overrides: [...baseOverrides(), ...extraOverrides],
      child: MaterialApp(
        theme: buildAppTheme(),
        navigatorObservers: [conversationRoleEditorRouteObserver],
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  final roleId = await Navigator.of(context).push<String>(
                    MaterialPageRoute<String>(
                      builder: (_) => ConversationRoleEditorScreen(
                        space: SpaceId.guest(),
                        templateId: 'peer_roommate',
                        returnRoleId: true,
                      ),
                    ),
                  );
                  onResult(roleId);
                },
                child: const Text('打开新建角色'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> generateDraft(WidgetTester tester) async {
    // The editor composes the draft before its first interactive frame.
    await tester.pumpAndSettle();
  }

  Future<void> openEditTab(WidgetTester tester) async {
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
  }

  Future<void> openRoleSettings(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('role-settings-tile')));
    await tester.pumpAndSettle();
  }

  Future<void> openPrompt(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('role-prompt-tile')));
    await tester.pumpAndSettle();
  }

  testWidgets('role settings starts collapsed and becomes customized', (
    tester,
  ) async {
    await tester.pumpWidget(editorApp(templateId: 'peer_roommate'));
    await tester.pumpAndSettle();

    expect(find.textContaining('基于「同龄室友」创建'), findsOneWidget);
    expect(find.text('角色名称（必填）'), findsOneWidget);
    expect(find.text('一句话简介（选填）'), findsOneWidget);
    final tagline = tester.widget<TextFormField>(
      find.byKey(const Key('role-tagline')),
    );
    expect(
      tagline.controller!.text,
      conversationRoleTemplateById('peer_roommate')!.tagline,
    );
    await tester.enterText(find.byKey(const Key('role-tagline')), '');
    await tester.pumpAndSettle();
    expect(find.text('预设音色'), findsNothing);
    expect(find.text('声音克隆'), findsNothing);

    expect(find.text('已继承「同龄室友」与「轻松平常」'), findsOneWidget);
    expect(find.byKey(const Key('role-identity')), findsNothing);

    await tester.tap(find.byKey(const Key('role-settings-tile')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('role-identity')), findsOneWidget);
    expect(find.text('表达习惯'), findsOneWidget);
    expect(find.text('对话表现'), findsOneWidget);
    expect(find.text('“表达习惯”和“对话表现”只影响文字回复，不代表声音表演。'), findsOneWidget);
    expect(find.text('表达方式只影响文字回复，不代表声音表演。'), findsOneWidget);
    expect(find.text('语言练习'), findsOneWidget);
    expect(find.text('身份补充'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('role-user-brief')), '在伦敦读设计');
    await tester.pumpAndSettle();
    expect(find.text('已自定义'), findsOneWidget);
  });

  testWidgets('a different style preset is not reported as inherited', (
    tester,
  ) async {
    await tester.pumpWidget(
      editorApp(
        templateId: 'peer_roommate',
        styleId: 'pressure_strict',
        name: 'Mia',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('已自定义'), findsOneWidget);
    expect(find.textContaining('已继承'), findsNothing);
  });

  testWidgets('custom identity auto-opens role settings with blank intro', (
    tester,
  ) async {
    await tester.pumpWidget(editorApp(templateId: customIdentityTemplateId));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('role-identity')), findsOneWidget);
    final tagline = tester.widget<TextFormField>(
      find.byKey(const Key('role-tagline')),
    );
    expect(tagline.controller!.text, isEmpty);
  });

  testWidgets(
    'new custom identity is visible and focused on a short viewport',
    (tester) async {
      tester.view.physicalSize = const Size(400, 420);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(editorApp(templateId: customIdentityTemplateId));
      await tester.pumpAndSettle();

      final identityEditor = find.descendant(
        of: find.byKey(const Key('role-identity')),
        matching: find.byType(EditableText),
      );
      expect(
        tester.widget<EditableText>(identityEditor).focusNode.hasFocus,
        isTrue,
      );
      final rect = tester.getRect(find.byKey(const Key('role-identity')));
      expect(rect.top, lessThan(420));
      expect(rect.bottom, greaterThan(0));
    },
  );

  testWidgets(
    'custom style preserves current fields and preset change confirms',
    (tester) async {
      await tester.pumpWidget(
        editorApp(templateId: 'peer_roommate', styleId: 'pressure_strict'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('role-settings-tile')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('role-expression-style')),
        '先短问一句',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('role-style-preset')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('自定义风格').last);
      await tester.pumpAndSettle();
      expect(find.text('先短问一句'), findsOneWidget);

      await tester.tap(find.byKey(const Key('role-style-preset')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('轻松平常').last);
      await tester.pumpAndSettle();
      expect(find.text('替换当前风格设置？'), findsOneWidget);
    },
  );

  testWidgets('new custom draft opens edit without throwing', (tester) async {
    await tester.pumpWidget(editorApp(templateId: customIdentityTemplateId));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 0);
    final tagline = tester.widget<TextFormField>(
      find.byKey(const Key('role-tagline')),
    );
    expect(tagline.controller!.text, isEmpty);
    expect(find.text('快速开始'), findsNothing);
  });

  testWidgets('missing new template shows recoverable error', (tester) async {
    await tester.pumpWidget(editorApp());
    await tester.pumpAndSettle();
    expect(find.text('模板不可用'), findsOneWidget);
    expect(find.text('返回角色库'), findsOneWidget);
  });

  testWidgets('existing role with retired template remains editable', (
    tester,
  ) async {
    useTallSurface(tester);
    final role = await roles.createRole(
      SpaceId.guest(),
      role_repo.ConversationRoleDraft(
        name: '旧角色',
        tagline: '仍然可用',
        templateId: 'retired_template',
        directorPrompt: '【角色】\n旧角色',
        directorFields: const DirectorFields(identity: '旧角色'),
      ),
    );

    await tester.pumpWidget(editorApp(roleId: role.id));
    await tester.pumpAndSettle();

    expect(find.text('原模板不可用'), findsNWidgets(2));
    expect(find.text('已自定义'), findsNothing);
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('role-name')))
          .initialValue,
      '旧角色',
    );
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('role-tagline')))
          .controller!
          .text,
      '仍然可用',
    );
    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();
    expect(find.byType(ConversationRoleEditorScreen), findsOneWidget);
  });

  testWidgets('existing customized role keeps role settings collapsed', (
    tester,
  ) async {
    useTallSurface(tester);
    final role = await roles.createRole(SpaceId.guest(), _savedDraft('Mia'));

    await tester.pumpWidget(editorApp(roleId: role.id));
    await tester.pumpAndSettle();

    expect(find.text('已自定义'), findsOneWidget);
    expect(find.byKey(const Key('role-identity')), findsNothing);
  });
  testWidgets('root editor recovery explicitly opens the role library', (
    tester,
  ) async {
    useTallSurface(tester);
    final router = GoRouter(
      initialLocation: '/local-ai/conversation-role-editor',
      routes: [
        GoRoute(
          path: '/local-ai/conversation-role-editor',
          builder: (_, __) =>
              ConversationRoleEditorScreen(space: SpaceId.guest()),
        ),
        GoRoute(
          path: '/local-ai/conversation-roles',
          builder: (_, __) =>
              ConversationRoleLibraryScreen(space: SpaceId.guest()),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: baseOverrides(),
        child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('模板不可用'), findsOneWidget);

    await tester.tap(find.text('返回角色库'));
    await tester.pumpAndSettle();

    expect(find.text('对话角色'), findsOneWidget);
    expect(find.text('模板不可用'), findsNothing);
  });

  testWidgets('built-in template auto composes the default draft on edit', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(editorApp(templateId: 'peer_roommate'));
    await tester.pumpAndSettle();

    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 0);
    expect(find.text('快速开始'), findsNothing);
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('role-name')))
          .initialValue,
      isEmpty,
    );
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('role-tagline')))
          .controller!
          .text,
      '像熟悉的朋友一样日常聊天',
    );
    await openRoleSettings(tester);
    expect(
      tester
          .widget<DropdownButtonFormField<String>>(
            find.byKey(const Key('role-style-preset')),
          )
          .initialValue,
      relaxedCasualStyleId,
    );

    await tester.enterText(find.byKey(const Key('role-name')), 'Mia');
    await tester.enterText(find.byKey(const Key('role-tagline')), '伦敦设计学生');
    await tester.pumpAndSettle();
    expect(find.text('有未保存修改'), findsOneWidget);
    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();

    final saved = await roles.listRoles(SpaceId.guest());
    expect(saved, isNotEmpty);
    expect(saved.first.name, 'Mia');
    expect(saved.first.tagline, '伦敦设计学生');
    expect(saved.first.templateId, 'peer_roommate');
  });

  testWidgets('editor omits MiMo-only feature prose', (tester) async {
    useTallSurface(tester);

    await tester.pumpWidget(editorApp(templateId: 'peer_roommate'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('conversation-role-editor-mimo-only-notice')),
      findsNothing,
    );
    expect(find.textContaining('对话角色仅用于 MiMo'), findsNothing);
  });

  testWidgets('legacy brief maps to DirectorFields.userBrief', (tester) async {
    useTallSurface(tester);

    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', name: 'Mia', brief: '在伦敦读设计'),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ConversationRoleEditorScreen)),
    );
    final draft = container
        .read(conversationRoleEditorControllerProvider(SpaceId.guest()))
        .draft;
    expect(draft.name, 'Mia');
    expect(draft.tagline, '像熟悉的朋友一样日常聊天');
    expect(draft.directorFields.userBrief, '在伦敦读设计');
  });

  testWidgets('legacy custom identity auto composes an editable draft', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(
      editorApp(
        templateId: customIdentityTemplateId,
        styleId: relaxedCasualStyleId,
        customIdentity: '书店老板',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('快速开始'), findsNothing);
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('role-name')))
          .initialValue,
      isEmpty,
    );
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('role-identity')))
          .initialValue,
      '书店老板',
    );
  });

  testWidgets('legacy preset style auto composes the selected style', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(
      editorApp(
        templateId: 'peer_roommate',
        styleId: 'dramatic_expressive',
        name: 'Mia',
      ),
    );
    await tester.pumpAndSettle();
    await openRoleSettings(tester);

    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 0);
    expect(
      tester
          .widget<DropdownButtonFormField<String>>(
            find.byKey(const Key('role-style-preset')),
          )
          .initialValue,
      'dramatic_expressive',
    );
  });

  testWidgets('tagline parameter seeds the editable draft', (tester) async {
    useTallSurface(tester);

    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', name: 'Mia', tagline: '伦敦设计学生'),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('role-tagline')))
          .controller!
          .text,
      '伦敦设计学生',
    );
  });

  testWidgets('built-in role prompt contains no audio delivery guidance', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(
      editorApp(
        templateId: 'storyteller',
        styleId: 'dramatic_expressive',
        name: 'Mia',
      ),
    );
    await tester.pumpAndSettle();
    await openEditTab(tester);
    await openPrompt(tester);

    final prompt = tester
        .widget<TextField>(find.byKey(const Key('director-prompt')))
        .controller!
        .text;
    for (final term in const [
      '播音',
      '朗读',
      '语速',
      '音色',
      '停顿',
      '重音',
      '吐字',
      '低音',
      '情绪',
    ]) {
      expect(prompt, isNot(contains(term)), reason: term);
    }
  });

  testWidgets('custom identity and style populate prompt and style fields', (
    tester,
  ) async {
    useTallSurface(tester);
    const customIdentity = '书店老板';
    const customStyle = '偶尔冷幽默';

    await tester.pumpWidget(
      editorApp(
        templateId: customIdentityTemplateId,
        styleId: customStyleTemplateId,
        name: 'Mia',
        customIdentity: customIdentity,
        customStyle: customStyle,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('试演'), findsOneWidget);
    await openEditTab(tester);
    await openPrompt(tester);

    final prompt = tester
        .widget<TextField>(find.byKey(const Key('director-prompt')))
        .controller!
        .text;
    expect(prompt, contains(customIdentity));
    expect(prompt, contains(customStyle));

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ConversationRoleEditorScreen)),
    );
    final state = container.read(
      conversationRoleEditorControllerProvider(SpaceId.guest()),
    );
    expect(state.draft.directorFields.identity, customIdentity);
    expect(state.draft.directorFields.expressionStyle, customStyle);
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('role-expression-style')))
          .controller!
          .text,
      customStyle,
    );
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('role-identity')))
          .initialValue,
      customIdentity,
    );
  });

  testWidgets('custom role exposes reusable style controls without voice UI', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(
      editorApp(
        templateId: customIdentityTemplateId,
        styleId: customStyleTemplateId,
        name: 'Mia',
        customIdentity: '独立书店老板',
        customStyle: '先接住对方，再给一个具体表达',
      ),
    );
    await tester.pumpAndSettle();
    await openEditTab(tester);

    for (final key in const [
      'role-style-preset',
      'role-expression-style',
      'role-relationship',
      'role-personality',
      'role-tone',
      'role-response-length',
      'role-initiative',
      'role-follow-up',
      'role-humor',
      'role-correction',
      'role-boundaries',
    ]) {
      expect(find.byKey(Key(key)), findsOneWidget, reason: key);
    }
    expect(find.text('声音克隆'), findsNothing);
    expect(find.text('音色描述'), findsNothing);
    expect(find.text('预设音色'), findsNothing);
  });

  testWidgets('preset style opens the same editable structured controls', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(
      editorApp(
        templateId: 'peer_roommate',
        styleId: 'humorous_banter',
        name: 'Mia',
      ),
    );
    await tester.pumpAndSettle();
    await openEditTab(tester);
    await openRoleSettings(tester);

    expect(
      tester
          .widget<DropdownButtonFormField<String>>(
            find.byKey(const Key('role-style-preset')),
          )
          .initialValue,
      'humorous_banter',
    );
    await tester.enterText(
      find.byKey(const Key('role-relationship')),
      '一起住了三年的朋友',
    );
    await tester.enterText(find.byKey(const Key('role-boundaries')), '不拿隐私开玩笑');
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ConversationRoleEditorScreen)),
    );
    final fields = container
        .read(conversationRoleEditorControllerProvider(SpaceId.guest()))
        .draft
        .directorFields;
    expect(fields.stylePresetId, 'humorous_banter');
    expect(fields.followUp, RoleFollowUp.balanced);
    expect(fields.humor, RoleHumor.light);
    expect(fields.correction, RoleCorrection.gentle);
    expect(fields.relationship, '一起住了三年的朋友');
    expect(fields.boundaries, '不拿隐私开玩笑');
  });

  testWidgets('selecting a preset applies matching structured defaults', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(
      editorApp(
        templateId: customIdentityTemplateId,
        styleId: customStyleTemplateId,
        name: 'Mia',
        customIdentity: '独立书店老板',
        customStyle: '先接住对方，再给一个具体表达',
      ),
    );
    await tester.pumpAndSettle();
    await openEditTab(tester);

    await tester.tap(find.byKey(const Key('role-style-preset')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('压力严厉').last);
    await tester.pumpAndSettle();
    expect(find.text('替换当前风格设置？'), findsOneWidget);
    await tester.tap(find.text('替换'));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ConversationRoleEditorScreen)),
    );
    final fields = container
        .read(conversationRoleEditorControllerProvider(SpaceId.guest()))
        .draft
        .directorFields;
    expect(fields.stylePresetId, 'pressure_strict');
    expect(fields.responseLength, RoleResponseLength.concise);
    expect(fields.initiative, RoleInitiative.leading);
    expect(fields.followUp, RoleFollowUp.frequent);
    expect(fields.humor, RoleHumor.none);
    expect(fields.correction, RoleCorrection.direct);
  });

  testWidgets('structured custom style seeds the draft and full prompt', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(
      editorApp(
        templateId: customIdentityTemplateId,
        styleId: customStyleTemplateId,
        name: 'Mia',
        customIdentity: '独立书店老板',
        styleFieldsJson:
            '{"stylePresetId":"custom_style","expressionStyle":"句子短一些",'
            '"relationship":"认识多年的朋友","personality":"耐心直接",'
            '"tone":"自然轻松","responseLength":"detailed",'
            '"initiative":"leading","followUp":"frequent","humor":"light",'
            '"correction":"gentle","correctionNote":"只提醒一次",'
            '"boundaries":"不聊隐私"}',
      ),
    );
    await tester.pumpAndSettle();
    await openEditTab(tester);
    await openPrompt(tester);

    final prompt = tester
        .widget<TextField>(find.byKey(const Key('director-prompt')))
        .controller!
        .text;
    expect(prompt, contains('认识多年的朋友'));
    expect(prompt, contains('【回复长度】\n充分'));
    expect(prompt, contains('不聊隐私'));

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ConversationRoleEditorScreen)),
    );
    final fields = container
        .read(conversationRoleEditorControllerProvider(SpaceId.guest()))
        .draft
        .directorFields;
    expect(fields.stylePresetId, customStyleTemplateId);
    expect(fields.expressionStyle, '句子短一些');
    expect(fields.relationship, '认识多年的朋友');
    expect(fields.responseLength, RoleResponseLength.detailed);
    expect(fields.boundaries, '不聊隐私');
  });

  testWidgets('tab=audition opens the audition tab and edit stays reachable', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(
      editorApp(
        templateId: 'peer_roommate',
        name: 'Mia',
        brief: '在伦敦读设计',
        audition: true,
      ),
    );
    await tester.pumpAndSettle();

    final tabBar = tester.widget<TabBar>(find.byType(TabBar));
    expect(tabBar.controller!.index, 1);
    // Template quick-create composes the draft before the first frame.
    expect(find.byKey(const Key('audition-input')), findsOneWidget);
    expect(find.text('请先生成角色初稿，再开始试演'), findsNothing);
    expect(
      tester.widget<Text>(find.byKey(const Key('editor-role-title'))).data,
      'Mia',
    );

    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(find.text('角色设定'), findsOneWidget);
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('role-name')))
          .initialValue,
      'Mia',
    );
  });

  testWidgets('only explicit audition overrides the new edit default', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', name: 'Mia', brief: '在伦敦读设计'),
    );
    await tester.pumpAndSettle();

    final tabBar = tester.widget<TabBar>(find.byType(TabBar));
    expect(tabBar.controller!.index, 0);
    expect(find.byKey(const Key('role-tagline')), findsOneWidget);
  });

  testWidgets('audition accepts a sample line and shows the text reply', (
    tester,
  ) async {
    useTallSurface(tester);
    final controller = ConversationRoleEditorController(
      space: SpaceId.guest(),
      repository: roles,
      auditionService: ConversationRoleAuditionService(
        llm: RecordingLlmClient('你好呀！最近怎么样？'),
      ),
    );
    final role = await roles.createRole(SpaceId.guest(), _savedDraft('Mia'));

    await tester.pumpWidget(
      editorApp(
        roleId: role.id,
        extraOverrides: [
          conversationRoleEditorControllerProvider(SpaceId.guest())
              .overrideWith((ref) => controller),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('试演'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('audition-input')), '你好');
    await tester.pump();
    await tester.tap(find.text('开始试演'));
    for (var i = 0; i < 50; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      if (!controller.state.auditionRunning) {
        break;
      }
    }

    expect(find.byKey(const Key('audition-text')), findsOneWidget);
    expect(find.text('你好呀！最近怎么样？'), findsOneWidget);
    expect(find.text('共 1 段'), findsNothing);
    expect(find.text('播放'), findsNothing);
    expect(find.text('重新试演'), findsOneWidget);
    expect(find.text('正在播放'), findsNothing);
  });

  testWidgets('structured style edits auto-sync the untouched prompt', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(editorApp(templateId: 'peer_roommate'));
    await tester.pumpAndSettle();
    await generateDraft(tester);
    await openRoleSettings(tester);
    await openPrompt(tester);

    final promptField = tester.widget<TextField>(
      find.byKey(const Key('director-prompt')),
    );
    final before = promptField.controller!.text;
    expect(before, contains('【角色】'));

    await tester.enterText(
      find.byKey(const Key('role-relationship')),
      '你是用户认识多年的朋友。',
    );
    await tester.enterText(
      find.byKey(const Key('role-expression-style')),
      '像朋友一样直接，偶尔冷幽默。',
    );
    await tester.pumpAndSettle();

    final afterEdit = tester.widget<TextField>(
      find.byKey(const Key('director-prompt')),
    );
    expect(afterEdit.controller!.text, isNot(before));
    expect(afterEdit.controller!.text, contains('认识多年的朋友'));
    expect(afterEdit.controller!.text, contains('像朋友一样直接，偶尔冷幽默。'));
    expect(find.text('导演字段已修改，可重新生成完整提示词'), findsNothing);
  });

  testWidgets('prompt sync waits until the field loses focus', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', name: 'Mia'),
    );
    await tester.pumpAndSettle();
    await openPrompt(tester);
    await tester.tap(find.byKey(const Key('director-prompt')));
    await tester.pump();

    final promptField = tester.widget<TextField>(
      find.byKey(const Key('director-prompt')),
    );
    final before = promptField.controller!.text;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ConversationRoleEditorScreen)),
    );
    final controller = container.read(
      conversationRoleEditorControllerProvider(SpaceId.guest()).notifier,
    );
    controller.setName('Mia2');
    await tester.pump();

    expect(promptField.controller!.text, before);

    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pumpAndSettle();
    expect(promptField.controller!.text, contains('Mia2'));
  });

  testWidgets('manual prompt is preserved and stale state is summarized', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', name: 'Mia'),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('role-prompt-tile')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('director-prompt')), '手动提示词');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('role-settings-tile')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('role-relationship')),
      '认识多年的朋友',
    );
    await tester.pumpAndSettle();

    expect(find.text('手动提示词'), findsOneWidget);
    expect(find.text('与上方设定不同步'), findsOneWidget);
  });

  testWidgets('restoring the generated prompt resumes automatic updates', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', name: 'Mia'),
    );
    await tester.pumpAndSettle();
    await openPrompt(tester);

    final promptField = tester.widget<TextField>(
      find.byKey(const Key('director-prompt')),
    );
    final generatedPrompt = promptField.controller!.text;

    await tester.enterText(
      find.byKey(const Key('director-prompt')),
      '$generatedPrompt\n手动补充',
    );
    await tester.pumpAndSettle();
    expect(find.text('与上方设定不同步'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('director-prompt')),
      generatedPrompt,
    );
    await tester.pumpAndSettle();
    expect(find.text('自动生成'), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ConversationRoleEditorScreen)),
    );
    final controller = container.read(
      conversationRoleEditorControllerProvider(SpaceId.guest()).notifier,
    );
    await tester.ensureVisible(find.byKey(const Key('role-settings-tile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('role-settings-tile')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('role-relationship')),
      '认识多年的朋友',
    );
    await tester.pumpAndSettle();

    expect(controller.state.draft.directorPrompt, contains('认识多年的朋友'));
    expect(controller.state.draft.isDirectorManuallyEdited, isFalse);
  });

  testWidgets('regenerate asks before replacing manual prompt', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', name: 'Mia'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('role-prompt-tile')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('director-prompt')), '手动提示词');
    await tester.tap(find.text('根据上方重新生成'));
    await tester.pumpAndSettle();
    expect(find.text('重新生成完整提示词？'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('手动提示词'), findsOneWidget);

    await tester.tap(find.text('根据上方重新生成'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('prompt-regenerate-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('手动提示词'), findsNothing);
    expect(find.text('自动生成'), findsOneWidget);
  });

  testWidgets('empty prompt shows validation and restore action', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', name: 'Mia'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('role-prompt-tile')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('director-prompt')), '');
    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();
    expect(find.text('完整提示词不能为空'), findsOneWidget);
    expect(find.text('恢复自动生成'), findsOneWidget);
  });

  testWidgets('over-limit prompt is kept and rejected', (tester) async {
    useTallSurface(tester);
    final tooLong = List.filled(1201, '提').join();
    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', name: 'Mia'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('role-prompt-tile')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('director-prompt')), tooLong);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('director-prompt')))
          .controller!
          .text,
      tooLong,
    );

    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();
    expect(find.text('完整提示词不能超过 1200 个字符'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('director-prompt')))
          .controller!
          .text,
      tooLong,
    );
  });

  testWidgets('collapsed advanced text limit expands with a visible error', (
    tester,
  ) async {
    useTallSurface(tester);
    final tooLong = List.filled(301, '长').join();
    final styleFields = DirectorFields(
      identity: '同龄室友',
      stylePresetId: relaxedCasualStyleId,
      expressionStyle: '自然直接',
      relationship: tooLong,
    );

    await tester.pumpWidget(
      editorApp(
        templateId: 'peer_roommate',
        name: 'Mia',
        styleFieldsJson: jsonEncode(styleFields.toJson()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('role-relationship')), findsNothing);

    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('role-relationship')), findsOneWidget);
    expect(find.text('“与用户的关系”不能超过 300 个字符'), findsOneWidget);
  });

  testWidgets('editing a preset style shows the customized state', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', styleId: relaxedCasualStyleId),
    );
    await tester.pumpAndSettle();
    await generateDraft(tester);
    await openRoleSettings(tester);

    expect(find.byKey(const Key('role-style-customized')), findsNothing);

    await tester.enterText(
      find.byKey(const Key('role-expression-style')),
      '更短、更直接，偶尔追问细节。',
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('role-style-customized')), findsOneWidget);
    expect(find.text('已自定义'), findsOneWidget);
  });

  testWidgets('switching to custom style preserves current fields', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', styleId: 'pressure_strict'),
    );
    await tester.pumpAndSettle();
    await generateDraft(tester);
    await openRoleSettings(tester);

    await tester.tap(find.byKey(const Key('role-style-preset')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义风格').last);
    await tester.pumpAndSettle();

    expect(find.text('替换当前风格设置？'), findsNothing);
    expect(
      tester
          .widget<DropdownButtonFormField<String>>(
            find.byKey(const Key('role-style-preset')),
          )
          .initialValue,
      customStyleTemplateId,
    );
    expect(
      tester
          .widget<DropdownButtonFormField<RoleResponseLength>>(
            find.byKey(const Key('role-response-length')),
          )
          .initialValue,
      RoleResponseLength.concise,
    );
    expect(
      tester
          .widget<DropdownButtonFormField<RoleInitiative>>(
            find.byKey(const Key('role-initiative')),
          )
          .initialValue,
      RoleInitiative.leading,
    );
    expect(
      tester
          .widget<DropdownButtonFormField<RoleFollowUp>>(
            find.byKey(const Key('role-follow-up')),
          )
          .initialValue,
      RoleFollowUp.frequent,
    );
    expect(
      tester
          .widget<DropdownButtonFormField<RoleCorrection>>(
            find.byKey(const Key('role-correction')),
          )
          .initialValue,
      RoleCorrection.direct,
    );
  });

  testWidgets('clean draft leaves without confirmation', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      launcherApp(
        ConversationRoleEditorScreen(
          space: SpaceId.guest(),
          templateId: 'peer_roommate',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.text('尚未保存'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    expect(find.text('离开编辑？'), findsNothing);
    expect(find.text('打开'), findsOneWidget);
  });

  testWidgets('library-mode save returns without a role id', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      launcherApp(
        ConversationRoleEditorScreen(
          space: SpaceId.guest(),
          templateId: 'peer_roommate',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('role-name')), 'Mia');
    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();

    expect(find.text('打开'), findsOneWidget);
    expect(find.byType(ConversationRoleEditorScreen), findsNothing);
  });

  testWidgets('selection-mode save from audition returns the role id', (
    tester,
  ) async {
    useTallSurface(tester);
    String? returnedId;
    await tester.pumpWidget(
      selectionLauncher(onResult: (id) => returnedId = id),
    );
    await tester.tap(find.text('打开新建角色'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('role-name')), 'Mia');
    await tester.tap(find.text('试演'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();

    final saved = await roles.listRoles(SpaceId.guest());
    expect(saved, hasLength(1));
    expect(returnedId, saved.single.id);
  });

  testWidgets('new role save locks content until persistence completes', (
    tester,
  ) async {
    useTallSurface(tester);
    final gatedRoles = _GatedSaveRolesRepository(db);
    final controller = ConversationRoleEditorController(
      space: SpaceId.guest(),
      repository: gatedRoles,
      auditionService: ConversationRoleAuditionService(
        llm: RecordingLlmClient(''),
      ),
    );

    await tester.pumpWidget(
      launcherApp(
        ConversationRoleEditorScreen(
          space: SpaceId.guest(),
          templateId: 'peer_roommate',
        ),
        extraOverrides: [
          conversationRoleEditorControllerProvider(SpaceId.guest())
              .overrideWith((ref) => controller),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('role-name')), 'Mia');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pump();

    expect(gatedRoles.createStarted.isCompleted, isTrue);
    await tester.tap(find.byKey(const Key('role-name')), warnIfMissed: false);
    await tester.pump();
    tester.testTextInput.enterText('Mia Later');
    await tester.pump();
    expect(controller.state.draft.name, 'Mia');
    expect(tester.testTextInput.hasAnyClients, isFalse);
    expect(
      tester
          .widget<AbsorbPointer>(find.byKey(const Key('editor-saving-barrier')))
          .absorbing,
      isTrue,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('离开编辑？'), findsNothing);

    gatedRoles.releaseCreate.complete();
    await tester.pumpAndSettle();

    expect(find.text('打开'), findsOneWidget);
    final saved = await roles.listRoles(SpaceId.guest());
    expect(saved, hasLength(1));
    expect(saved.single.name, 'Mia');
  });

  testWidgets('save completion waits for a covering dialog before leaving', (
    tester,
  ) async {
    useTallSurface(tester);
    final gatedRoles = _GatedSaveRolesRepository(db);
    final controller = ConversationRoleEditorController(
      space: SpaceId.guest(),
      repository: gatedRoles,
      auditionService: ConversationRoleAuditionService(
        llm: RecordingLlmClient(''),
      ),
    );

    await tester.pumpWidget(
      launcherApp(
        ConversationRoleEditorScreen(
          space: SpaceId.guest(),
          templateId: 'peer_roommate',
        ),
        extraOverrides: [
          conversationRoleEditorControllerProvider(SpaceId.guest())
              .overrideWith((ref) => controller),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('role-name')), 'Mia');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pump();
    expect(gatedRoles.createStarted.isCompleted, isTrue);

    final editorContext = tester.element(
      find.byType(ConversationRoleEditorScreen),
    );
    unawaited(
      Navigator.of(editorContext).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const AlertDialog(
            title: Text('上层对话框'),
            content: Text('保存完成只能作用于编辑器路由'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('上层对话框'), findsOneWidget);

    gatedRoles.releaseCreate.complete();
    await tester.pumpAndSettle();

    expect(find.text('上层对话框'), findsOneWidget);
    Navigator.of(tester.element(find.text('上层对话框'))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(ConversationRoleEditorScreen), findsNothing);
    expect(find.text('打开'), findsOneWidget);
  });

  testWidgets('selection result survives until a covering route is dismissed', (
    tester,
  ) async {
    useTallSurface(tester);
    String? returnedId;
    final gatedRoles = _GatedSaveRolesRepository(db);
    final controller = ConversationRoleEditorController(
      space: SpaceId.guest(),
      repository: gatedRoles,
      auditionService: ConversationRoleAuditionService(
        llm: RecordingLlmClient(''),
      ),
    );

    await tester.pumpWidget(
      selectionLauncher(
        onResult: (id) => returnedId = id,
        extraOverrides: [
          conversationRoleEditorControllerProvider(SpaceId.guest())
              .overrideWith((ref) => controller),
        ],
      ),
    );
    await tester.tap(find.text('打开新建角色'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('role-name')), 'Mia');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pump();
    expect(gatedRoles.createStarted.isCompleted, isTrue);

    final editorContext = tester.element(
      find.byType(ConversationRoleEditorScreen),
    );
    unawaited(
      Navigator.of(editorContext).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const AlertDialog(
            title: Text('覆盖选择页'),
            content: Text('关闭后应返回新角色 ID'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    gatedRoles.releaseCreate.complete();
    await tester.pumpAndSettle();
    expect(find.text('覆盖选择页'), findsOneWidget);
    expect(returnedId, isNull);

    Navigator.of(tester.element(find.text('覆盖选择页'))).pop();
    await tester.pumpAndSettle();

    final saved = await roles.listRoles(SpaceId.guest());
    expect(find.byType(ConversationRoleEditorScreen), findsNothing);
    expect(returnedId, saved.single.id);
  });

  testWidgets('existing role save stays in editor', (tester) async {
    useTallSurface(tester);
    final role = await roles.createRole(SpaceId.guest(), _savedDraft('Mia'));
    await tester.pumpWidget(editorApp(roleId: role.id));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('role-tagline')), '新的简介');
    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();

    expect(find.byType(ConversationRoleEditorScreen), findsOneWidget);
    expect(find.text('已保存'), findsOneWidget);
  });

  testWidgets('unsaved back shows a confirmation dialog', (tester) async {
    useTallSurface(tester);

    await tester.pumpWidget(
      launcherApp(
        ConversationRoleEditorScreen(
          space: SpaceId.guest(),
          templateId: 'peer_roommate',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await generateDraft(tester);
    await tester.enterText(find.byKey(const Key('role-name')), 'Mia');
    await tester.pumpAndSettle();
    expect(find.text('有未保存修改'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('离开编辑？'), findsOneWidget);

    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(find.text('离开编辑？'), findsNothing);
    expect(find.text('完整提示词'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(find.text('打开'), findsOneWidget);
    expect(find.text('完整提示词'), findsNothing);
  });

  testWidgets('save failure shows a banner on the audition tab', (
    tester,
  ) async {
    useTallSurface(tester);
    final failingRoles = _FailingSaveRolesRepository(db);
    final controller = ConversationRoleEditorController(
      space: SpaceId.guest(),
      repository: failingRoles,
      auditionService: ConversationRoleAuditionService(
        llm: RecordingLlmClient(''),
      ),
    );

    await tester.pumpWidget(
      editorApp(
        templateId: 'peer_roommate',
        extraOverrides: [
          conversationRoleEditorControllerProvider(SpaceId.guest())
              .overrideWith((ref) => controller),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await generateDraft(tester);
    await tester.enterText(find.byKey(const Key('role-name')), 'Mia');

    // Save stays available on the audition tab and its failure is visible there.
    await tester.tap(find.text('试演'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(find.text('保存失败，请稍后重试'), findsOneWidget);
    expect(find.text('请先生成角色初稿，再开始试演'), findsNothing);
    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 1);
  });

  testWidgets('missing text model audition offers a settings entry', (
    tester,
  ) async {
    useTallSurface(tester);
    final controller = ConversationRoleEditorController(
      space: SpaceId.guest(),
      repository: roles,
      auditionService: ConversationRoleAuditionService(
        llm: ThrowingLlmClient(
          const LlmException(LlmFailureKind.configuration),
        ),
      ),
    );
    final role = await roles.createRole(SpaceId.guest(), _savedDraft('Mia'));

    await tester.pumpWidget(
      editorApp(
        roleId: role.id,
        audition: true,
        extraOverrides: [
          conversationRoleEditorControllerProvider(SpaceId.guest())
              .overrideWith((ref) => controller),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('audition-input')), 'hello');
    await tester.pump();
    await tester.tap(find.byKey(const Key('audition-run')));
    await tester.pumpAndSettle();

    expect(
      find.text(llmSafeMessageForKind(LlmFailureKind.configuration)),
      findsOneWidget,
    );
    expect(find.byKey(const Key('audition-open-settings')), findsOneWidget);
  });

  testWidgets('role-load failure replaces the audition placeholder', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(editorApp(roleId: 'missing-role', audition: true));
    await tester.pumpAndSettle();

    expect(find.text('未找到该对话角色'), findsOneWidget);
    expect(find.text('请先生成角色初稿，再开始试演'), findsNothing);
  });

  testWidgets('saving blank name focuses name and shows inline error', (
    tester,
  ) async {
    await tester.pumpWidget(editorApp(templateId: 'peer_roommate'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('role-name')), '');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final nameEditor = find.descendant(
      of: find.byKey(const Key('role-name')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(nameEditor).focusNode.hasFocus, isFalse);

    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();

    expect(find.text('请填写角色名称'), findsOneWidget);
    expect(tester.widget<EditableText>(nameEditor).focusNode.hasFocus, isTrue);
  });

  testWidgets('over-limit tagline focuses the tagline field', (tester) async {
    useTallSurface(tester);
    final tooLong = List.filled(81, '简').join();
    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', name: 'Mia', tagline: tooLong),
    );
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();

    expect(find.text('一句话简介不能超过 80 个字符'), findsOneWidget);
    final editable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const Key('role-tagline')),
        matching: find.byType(EditableText),
      ),
    );
    expect(editable.focusNode.hasFocus, isTrue);
  });

  testWidgets(
    'validation on audition tab returns to edit and opens role settings',
    (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(editorApp(templateId: customIdentityTemplateId));
      await tester.pumpAndSettle();
      await tester.tap(find.text('试演'));
      await tester.pumpAndSettle();

      expect(find.text('填写角色名称和身份后再试演'), findsOneWidget);
      final input = tester.widget<TextField>(
        find.byKey(const Key('audition-input')),
      );
      expect(input.enabled, isNot(false));
      await tester.enterText(find.byKey(const Key('audition-input')), '你好');
      await tester.pump();
      final runButton = tester.widget<FilledButton>(
        find.byKey(const Key('audition-run')),
      );
      expect(runButton.onPressed, isNull);

      await tester.tap(find.byKey(const Key('editor-save')));
      await tester.pumpAndSettle();

      expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 0);
      expect(find.byKey(const Key('role-identity')), findsOneWidget);
      expect(find.text('请填写角色身份'), findsOneWidget);
    },
  );

  testWidgets('collapsed role settings opens and focuses identity error', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(editorApp(templateId: 'peer_roommate'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('role-name')), 'Mia');
    await openRoleSettings(tester);
    await tester.enterText(find.byKey(const Key('role-identity')), '');
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.tap(find.text('角色设定'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('role-identity')), findsNothing);

    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('role-identity')), findsOneWidget);
    expect(find.text('请填写角色身份'), findsOneWidget);
    final editable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const Key('role-identity')),
        matching: find.byType(EditableText),
      ),
    );
    expect(editable.focusNode.hasFocus, isTrue);
  });

  testWidgets(
    'audition validation expands collapsed identity after returning',
    (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(
        editorApp(templateId: customIdentityTemplateId, name: 'Mia'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('角色设定'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('role-identity')), findsNothing);

      await tester.tap(find.text('试演'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('audition-disabled-reason')), findsOneWidget);
      await tester.tap(find.byKey(const Key('editor-save')));
      await tester.pumpAndSettle();

      expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 0);
      expect(find.byKey(const Key('role-identity')), findsOneWidget);
      expect(find.text('请填写角色身份'), findsOneWidget);
      final editable = tester.widget<EditableText>(
        find.descendant(
          of: find.byKey(const Key('role-identity')),
          matching: find.byType(EditableText),
        ),
      );
      expect(editable.focusNode.hasFocus, isTrue);
    },
  );

  testWidgets('collapsed role settings opens and focuses expression error', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(editorApp(templateId: 'peer_roommate'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('role-name')), 'Mia');
    await openRoleSettings(tester);
    await tester.tap(find.byKey(const Key('role-style-preset')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义风格').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('role-expression-style')), '');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.tap(find.text('角色设定'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('role-expression-style')), findsNothing);

    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('role-expression-style')), findsOneWidget);
    expect(find.text('自定义风格的表达方式不能为空'), findsOneWidget);
    final editable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const Key('role-expression-style')),
        matching: find.byType(EditableText),
      ),
    );
    expect(editable.focusNode.hasFocus, isTrue);
  });

  testWidgets('audition validation expands collapsed prompt after returning', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', name: 'Mia'),
    );
    await tester.pumpAndSettle();
    await openPrompt(tester);
    await tester.enterText(find.byKey(const Key('director-prompt')), '');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('role-prompt-tile')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完整提示词'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('director-prompt')), findsNothing);

    await tester.tap(find.text('试演'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('audition-disabled-reason')), findsOneWidget);
    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();

    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 0);
    expect(find.byKey(const Key('director-prompt')), findsOneWidget);
    expect(find.text('完整提示词不能为空'), findsOneWidget);
    final field = tester.widget<TextField>(
      find.byKey(const Key('director-prompt')),
    );
    expect(field.focusNode?.hasFocus, isTrue);
  });

  testWidgets('collapsed prompt opens and focuses prompt error', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', name: 'Mia'),
    );
    await tester.pumpAndSettle();
    await openPrompt(tester);
    await tester.enterText(find.byKey(const Key('director-prompt')), '');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('role-prompt-tile')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完整提示词'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('director-prompt')), findsNothing);

    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('director-prompt')), findsOneWidget);
    expect(find.text('完整提示词不能为空'), findsOneWidget);
    final field = tester.widget<TextField>(
      find.byKey(const Key('director-prompt')),
    );
    expect(field.focusNode?.hasFocus, isTrue);
  });

  testWidgets('short viewport audition validation reveals a collapsed prompt', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 420);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      editorApp(templateId: 'peer_roommate', name: 'Mia'),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('role-settings-tile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('role-settings-tile')));
    await tester.pumpAndSettle();

    final editorScrollable = find
        .byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        )
        .first;
    await tester.scrollUntilVisible(
      find.byKey(const Key('role-prompt-tile')),
      300,
      scrollable: editorScrollable,
    );
    await tester.drag(editorScrollable, const Offset(0, -120));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完整提示词'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('director-prompt')), '');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('完整提示词'));
    await tester.drag(editorScrollable, const Offset(0, 100));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完整提示词'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('director-prompt')), findsNothing);

    await tester.drag(editorScrollable, const Offset(0, 5000));
    await tester.pumpAndSettle();
    await tester.tap(find.text('试演'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 0);
    expect(find.byKey(const Key('director-prompt')), findsOneWidget);
    expect(find.text('完整提示词不能为空'), findsOneWidget);
    final field = tester.widget<TextField>(
      find.byKey(const Key('director-prompt')),
    );
    expect(field.focusNode?.hasFocus, isTrue);
    final fieldRect = tester.getRect(find.byKey(const Key('director-prompt')));
    expect(fieldRect.top, lessThan(420));
    expect(fieldRect.bottom, greaterThan(0));
  });

  testWidgets('audition content scrolls safely on a short viewport', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 420);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: ConversationRoleAuditionView(
            disabledReason: null,
            running: false,
            text: [for (var i = 0; i < 8; i++) '第 ${i + 1} 段角色回复'].join('\n'),
            error: null,
            onRun: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView), const Offset(0, -900));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('第 8 段角色回复'), findsOneWidget);
  });
}

final class _GatedSaveRolesRepository
    extends role_repo.ConversationRoleRepository {
  _GatedSaveRolesRepository(super.db);

  final Completer<void> createStarted = Completer<void>();
  final Completer<void> releaseCreate = Completer<void>();

  @override
  Future<ConversationRole> createRole(
    SpaceId space,
    role_repo.ConversationRoleDraft draft,
  ) async {
    if (!createStarted.isCompleted) {
      createStarted.complete();
    }
    await releaseCreate.future;
    return super.createRole(space, draft);
  }
}

final class _FailingSaveRolesRepository
    extends role_repo.ConversationRoleRepository {
  _FailingSaveRolesRepository(super.db);

  @override
  Future<ConversationRole> createRole(
    SpaceId space,
    role_repo.ConversationRoleDraft draft,
  ) async {
    throw StateError('database boom');
  }
}

role_repo.ConversationRoleDraft _savedDraft(String name) {
  return role_repo.ConversationRoleDraft(
    name: name,
    tagline: '温柔、慢一点',
    templateId: 'peer_roommate',
    directorPrompt: '【角色】\n$name\n你是一位同龄室友。',
    directorFields: const DirectorFields(
      identity: '同龄室友',
      speechHabits: '轻松随意',
      performance: '语速中等',
      languagePractice: '用目标语言聊天',
    ),
  );
}
