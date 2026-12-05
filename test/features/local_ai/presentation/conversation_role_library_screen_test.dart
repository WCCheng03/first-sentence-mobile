import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/conversation_role_library_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_style.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/conversation_role_editor_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/conversation_role_library_screen.dart';

import '../../../support/harness.dart';

final class _FailingRolesRepository extends ConversationRoleRepository {
  _FailingRolesRepository(super.db);

  @override
  Future<ConversationRole> ensureAtLeastOneRole(SpaceId space) async {
    throw StateError('repair boom');
  }
}

void main() {
  late Directory root;
  late app_db.AppDatabase db;
  late LocalAiFileStore files;
  late ConversationRoleRepository roles;
  late ConversationRole starterRole;
  late ConversationRole presetRole;
  late ConversationRole thirdRole;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('role-library-screen-');
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    files = LocalAiFileStore(root);
    var now = DateTime.utc(2026, 10, 26, 12);
    roles = ConversationRoleRepository(
      db,
      clock: () {
        final value = now;
        now = now.add(const Duration(seconds: 1));
        return value;
      },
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
    localAiFileStoreProvider.overrideWithValue(files),
  ];

  Widget app({GoRouter? router}) {
    if (router == null) {
      return ProviderScope(
        overrides: overrides(),
        child: MaterialApp(
          theme: buildAppTheme(),
          home: ConversationRoleLibraryScreen(space: SpaceId.guest()),
        ),
      );
    }
    return ProviderScope(
      overrides: overrides(),
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
    );
  }

  GoRouter routerWithScreen() {
    return GoRouter(
      initialLocation: '/local-ai/conversation-roles',
      routes: [
        GoRoute(
          path: '/local-ai/conversation-roles',
          builder: (_, __) => const ConversationRoleLibraryScreen(),
        ),
        GoRoute(
          path: '/local-ai/conversation-role-editor',
          builder: (_, state) {
            final query = state.uri.queryParameters;
            return Scaffold(
              body: Center(
                child: Text(
                  'tab=${query['tab'] ?? ''}'
                  ';templateId=${query['templateId'] ?? ''}'
                  ';styleId=${query['styleId'] ?? ''}'
                  ';name=${query['name'] ?? ''}'
                  ';brief=${query['brief'] ?? ''}'
                  ';customIdentity=${query['customIdentity'] ?? ''}'
                  ';customStyle=${query['customStyle'] ?? ''}'
                  ';styleFields=${query['styleFields'] ?? ''}'
                  ';roleId=${query['roleId'] ?? ''}',
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  ConversationRoleDraft draft(
    String name, {
    String stylePresetId = relaxedCasualStyleId,
  }) {
    return ConversationRoleDraft(
      name: name,
      tagline: '温柔、慢一点，先接住你的意思',
      templateId: 'patient_tutor',
      directorPrompt: '【角色】\n$name\n你是一位耐心的语言练习伙伴。',
      directorFields: DirectorFields(
        identity: '耐心的语言练习伙伴',
        stylePresetId: stylePresetId,
        expressionStyle: '先接住对方，再给一个短提示',
        speechHabits: '先回应，再给一个短提示',
        performance: '语速自然，停顿放松',
        languagePractice: '用目标语言交流',
      ),
    );
  }

  Future<void> seedRoles() async {
    starterRole = await roles.ensureAtLeastOneRole(SpaceId.guest());
    presetRole = await roles.createRole(
      SpaceId.guest(),
      draft('面试陪练', stylePresetId: 'pressure_strict'),
    );
    thirdRole = await roles.createRole(
      SpaceId.guest(),
      draft('口语搭子', stylePresetId: 'humorous_banter'),
    );
  }

  // Cards are keyed by role id because role names are not unique.
  Finder cardOf(ConversationRole role) =>
      find.byKey(Key('conversation-role-card-${role.id}'));

  String editorDestinationText(WidgetTester tester) {
    return tester.widget<Text>(find.textContaining('tab=')).data!;
  }

  testWidgets(
    'shows the role library and template entry without feature prose',
    (tester) async {
      useTallSurface(tester);

      await tester.pumpWidget(app());
      await tester.pumpAndSettle();

      expect(find.text('对话角色'), findsOneWidget);
      expect(find.text('声音偏好'), findsNothing);
      expect(
        find.byKey(const Key('conversation-role-mimo-only-notice')),
        findsNothing,
      );
      expect(find.textContaining('对话角色仅用于 MiMo'), findsNothing);
      expect(find.text('默认角色'), findsNothing);
      expect(find.text('设为默认'), findsNothing);
      expect(find.text('新建对话角色'), findsOneWidget);

      await tester.tap(find.text('新建对话角色'));
      await tester.pumpAndSettle();

      expect(find.text('先选身份'), findsOneWidget);
      expect(
        find.byKey(const Key('role-identity-patient_tutor')),
        findsOneWidget,
      );
      expect(find.text('面试官'), findsOneWidget);
      expect(find.text('同龄室友'), findsOneWidget);
      expect(find.text('故事讲述者'), findsOneWidget);
      expect(find.text('自定义身份'), findsOneWidget);
    },
  );

  testWidgets('lists roles by recency without a default badge or ordering', (
    tester,
  ) async {
    useTallSurface(tester);
    await seedRoles();

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    final starterCard = tester.getRect(cardOf(starterRole));
    final thirdCard = tester.getRect(cardOf(thirdRole));
    final presetCard = tester.getRect(cardOf(presetRole));
    expect(thirdCard.top, lessThan(presetCard.top));
    expect(presetCard.top, lessThan(starterCard.top));

    expect(find.text('文本角色 · 轻松平常'), findsOneWidget);
    expect(find.text('文本角色 · 压力严厉'), findsOneWidget);
    expect(find.text('文本角色 · 幽默打趣'), findsOneWidget);
    expect(find.text('预置'), findsNothing);
    expect(find.text('克隆'), findsNothing);
    expect(find.text('文字设计'), findsNothing);
    expect(find.text('编辑'), findsNWidgets(3));
    expect(find.text('试演'), findsNWidgets(3));
    expect(find.byIcon(Icons.volume_up_outlined), findsNothing);
    expect(find.byIcon(Icons.chat_bubble_outline), findsNWidgets(3));
    expect(find.text('删除'), findsNothing);
    expect(find.text('默认角色'), findsNothing);
    expect(find.text('设为默认'), findsNothing);
    expect(find.byKey(Key('role-more-${starterRole.id}')), findsOneWidget);
    expect(find.byKey(Key('role-more-${thirdRole.id}')), findsOneWidget);
    expect(find.byKey(Key('role-more-${presetRole.id}')), findsOneWidget);
  });

  testWidgets('role menu offers delete but no default action', (tester) async {
    useTallSurface(tester);
    await seedRoles();

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(Key('role-more-${presetRole.id}')));
    await tester.pumpAndSettle();

    expect(find.byKey(Key('role-delete-${presetRole.id}')), findsOneWidget);
    expect(find.byKey(Key('role-set-default-${presetRole.id}')), findsNothing);
    expect(find.text('设为默认'), findsNothing);
  });

  testWidgets('delete asks for confirmation and removes the role', (
    tester,
  ) async {
    useTallSurface(tester);
    await seedRoles();

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(Key('role-more-${thirdRole.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('role-delete-${thirdRole.id}')));
    await tester.pumpAndSettle();

    expect(find.text('删除角色？'), findsOneWidget);
    final tokens = tester.element(find.byType(AlertDialog)).tokens;
    final confirm = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '删除'),
    );
    expect(
      confirm.style?.backgroundColor?.resolve(<WidgetState>{}),
      tokens.red,
    );
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();

    expect(cardOf(thirdRole), findsNothing);
    expect(await roles.getRole(SpaceId.guest(), thirdRole.id), isNull);
  });

  testWidgets('delete confirmation keeps voice and clone data accurate', (
    tester,
  ) async {
    useTallSurface(tester);
    await seedRoles();

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(Key('role-more-${starterRole.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('role-delete-${starterRole.id}')));
    await tester.pumpAndSettle();

    expect(find.textContaining('成为新的默认角色'), findsNothing);
    expect(find.text('将删除角色“学习搭子”。声音库中的声音和克隆样本不会被删除。'), findsOneWidget);
  });

  testWidgets('last role delete is disabled with an explanation', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('role-delete-disabled-reason')),
      findsOneWidget,
    );
    final role = (await roles.listRoles(SpaceId.guest())).single;
    await tester.tap(find.byKey(Key('role-more-${role.id}')));
    await tester.pumpAndSettle();
    final deleteItem = tester.widget<PopupMenuItem<dynamic>>(
      find.byKey(Key('role-delete-${role.id}')),
    );
    expect(deleteItem.enabled, isFalse);
  });

  testWidgets('empty library creates one selectable role without a default', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    final role = (await roles.listRoles(SpaceId.guest())).single;
    expect(cardOf(role), findsOneWidget);
    expect(find.text('默认角色'), findsNothing);
    expect(find.text('设为默认'), findsNothing);
  });

  testWidgets('template selection is one tap and carries only template id', (
    tester,
  ) async {
    await tester.pumpWidget(app(router: routerWithScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建对话角色'));
    await tester.pumpAndSettle();

    expect(find.text('先选身份'), findsOneWidget);
    expect(find.text('默认风格 · 轻松平常'), findsWidgets);
    await tester.tap(find.text('同龄室友'));
    await tester.pumpAndSettle();

    final destination = editorDestinationText(tester);
    expect(destination, contains('templateId=peer_roommate;'));
    expect(destination, contains('styleId=;'));
    expect(destination, contains('name=;'));
    expect(destination, contains('tab=;'));
  });

  testWidgets('new role save returns to the library and refreshes the list', (
    tester,
  ) async {
    useTallSurface(tester);
    final router = GoRouter(
      initialLocation: '/local-ai/conversation-roles',
      routes: [
        GoRoute(
          path: '/local-ai/conversation-roles',
          builder: (_, __) =>
              ConversationRoleLibraryScreen(space: SpaceId.guest()),
        ),
        GoRoute(
          path: '/local-ai/conversation-role-editor',
          builder: (_, state) => ConversationRoleEditorScreen(
            space: SpaceId.guest(),
            templateId: state.uri.queryParameters['templateId'],
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(app(router: router));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建对话角色'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('同龄室友'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('role-name')), 'Mia');
    await tester.tap(find.byKey(const Key('editor-save')));
    await tester.pumpAndSettle();

    expect(find.byType(ConversationRoleEditorScreen), findsNothing);
    expect(find.text('Mia'), findsOneWidget);
  });

  testWidgets('template cards show each identity default style', (
    tester,
  ) async {
    useTallSurface(tester);

    await tester.pumpWidget(app(router: routerWithScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建对话角色'));
    await tester.pumpAndSettle();

    expect(find.text('默认风格 · 压力严厉'), findsOneWidget);
    expect(find.text('默认风格 · 轻松平常'), findsNWidgets(3));
    expect(find.text('默认风格 · 戏剧夸张'), findsOneWidget);
  });

  testWidgets('custom identity is one tap and carries only template id', (
    tester,
  ) async {
    await tester.pumpWidget(app(router: routerWithScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建对话角色'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('role-identity-custom_identity')));
    await tester.pumpAndSettle();

    final destination = editorDestinationText(tester);
    expect(destination, contains('templateId=custom_identity;'));
    expect(destination, contains('styleId=;'));
    expect(destination, contains('name=;'));
    expect(destination, contains('customIdentity=;'));
    expect(destination, contains('tab=;'));
  });

  testWidgets('selection flow returns a newly created role id', (tester) async {
    useTallSurface(tester);
    ConversationRole? returnedRole;
    String? returnedId;
    final router = GoRouter(
      initialLocation: '/selection-host',
      routes: [
        GoRoute(
          path: '/selection-host',
          builder: (context, __) => Scaffold(
            body: Center(
              child: TextButton(
                key: const Key('open-role-selection'),
                onPressed: () async {
                  returnedId = await context.push<String>(
                    '/local-ai/conversation-roles?returnSelection=true',
                  );
                },
                child: const Text('打开角色选择'),
              ),
            ),
          ),
        ),
        GoRoute(
          path: '/local-ai/conversation-roles',
          builder: (_, state) => ConversationRoleLibraryScreen(
            space: SpaceId.guest(),
            returnSelection:
                state.uri.queryParameters['returnSelection'] == 'true',
          ),
        ),
        GoRoute(
          path: '/local-ai/conversation-role-editor',
          builder: (context, __) => Scaffold(
            body: Center(
              child: TextButton(
                key: const Key('complete-new-role'),
                onPressed: () async {
                  returnedRole = await roles.createRole(
                    SpaceId.guest(),
                    draft('返回角色'),
                  );
                  if (context.mounted) {
                    context.pop(returnedRole!.id);
                  }
                },
                child: const Text('完成新建角色'),
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(app(router: router));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open-role-selection')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建对话角色'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('同龄室友'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('complete-new-role')));
    await tester.pumpAndSettle();

    expect(returnedRole, isNotNull);
    expect(returnedId, returnedRole!.id);
    expect(find.byKey(const Key('open-role-selection')), findsOneWidget);
  });

  testWidgets('single-step template sheet scrolls on a narrow viewport', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(app(router: routerWithScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建对话角色'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('先选身份'), findsOneWidget);
    expect(find.text('自定义身份'), findsOneWidget);
  });

  testWidgets('audition opens the editor with the audition tab parameter', (
    tester,
  ) async {
    useTallSurface(tester);
    final router = routerWithScreen();

    await tester.pumpWidget(app(router: router));
    await tester.pumpAndSettle();

    await tester.tap(find.text('试演'));
    await tester.pumpAndSettle();

    final destination = editorDestinationText(tester);
    expect(destination, contains('tab=audition;'));
    expect(destination, contains('templateId=;'));
    expect(RegExp('roleId=[0-9a-fA-F-]{20,}').hasMatch(destination), isTrue);
  });

  testWidgets(
    'load failure shows a retryable error instead of an empty state',
    (tester) async {
      useTallSurface(tester);
      final failingRoles = _FailingRolesRepository(db);
      final failingApp = ProviderScope(
        overrides: [
          ...overrides(),
          conversationRoleLibraryControllerProvider(SpaceId.guest())
              .overrideWith(
                (ref) => ConversationRoleLibraryController(
                  space: SpaceId.guest(),
                  roles: failingRoles,
                ),
              ),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: ConversationRoleLibraryScreen(space: SpaceId.guest()),
        ),
      );

      await tester.pumpWidget(failingApp);
      await tester.pumpAndSettle();

      expect(find.text('读取对话角色失败，请重试'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
    },
  );
}
