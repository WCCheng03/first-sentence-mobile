import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway_provider.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_home_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/application/structured_chat_scene_designer.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_chat.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/new_conversation_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/structured_chat_form.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/local_ai_fakes.dart';

final class _Gateway implements DeviceFileGateway {
  @override
  Future<PickedDeviceFile?> pickAudioFile() async => null;

  @override
  Future<PickedDeviceFile?> pickJsonFile() async => null;

  @override
  Future<void> shareFile({
    required String fileName,
    required Uint8List bytes,
  }) async {}
}

final class _NeverLlmClient implements LlmClient {
  @override
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async* {
    throw StateError('the stub designer must be used instead');
  }

  @override
  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    throw StateError('the stub designer must be used instead');
  }
}

final class _StubDesigner extends StructuredChatSceneDesigner {
  _StubDesigner() : super(llm: _NeverLlmClient());

  Completer<StructuredChatScene>? gate;
  int calls = 0;

  @override
  Future<StructuredChatScene> design({
    required SpaceId space,
    required ConversationRoleSnapshot role,
    required String languageCode,
    required String languageName,
    required String level,
    String? topic,
    CancelToken? cancelToken,
  }) async {
    calls++;
    if (gate != null) {
      return gate!.future;
    }
    return _scene;
  }
}

const StructuredChatScene _scene = StructuredChatScene(
  situation: '你刚到一家咖啡店。',
  assistantRole: '咖啡店店员',
  userRole: '顾客',
  goal: '练习点单。',
  openingParty: StructuredChatOpeningParty.assistant,
);

const _enPack = LearningPack(
  id: 'new.en',
  version: 1,
  title: '结构化英语',
  language: LearningLanguage(code: 'en', name: '英语', nativeName: 'English'),
  words: [
    LearningWord(
      id: 'new.daily',
      headword: 'hello',
      senseKey: 'greeting',
      forms: [LearningForm(key: 'base', text: 'hello')],
      definitions: ['你好'],
      questions: [
        LearningQuestion(
          id: 'new.daily.choice',
          type: LearningQuestionType.choice,
          stem: '“hello”最接近哪个意思？',
          options: ['你好', '再见'],
          answers: ['你好'],
        ),
        LearningQuestion(
          id: 'new.daily.fill',
          type: LearningQuestionType.fillBlank,
          stem: 'I say hello every day at ___.',
          formKey: 'base',
          answers: ['hello'],
        ),
        LearningQuestion(
          id: 'new.daily.dictation',
          type: LearningQuestionType.dictation,
          stem: '听写：你好',
          formKey: 'base',
          answers: ['hello'],
        ),
      ],
    ),
  ],
);

final class _Fixture {
  _Fixture({
    required this.root,
    required this.db,
    required this.files,
    required this.roles,
    required this.sessions,
    required this.controller,
    required this.designer,
  });

  final Directory root;
  final app_db.AppDatabase db;
  final LocalAiFileStore files;
  final ConversationRoleRepository roles;
  final LocalSessionRepository sessions;
  final LocalAiHomeController controller;
  final _StubDesigner designer;
}

Future<_Fixture> _createFixture({_StubDesigner? designer}) async {
  final root = await Directory.systemTemp.createTemp('new-conversation-');
  final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
  final files = LocalAiFileStore(root);
  final roles = ConversationRoleRepository(db);
  final assets = VoiceAssetRepository(db, files);
  final sessions = LocalSessionRepository(db, files, assets);
  await LearningLibraryRepository(db).applyContentImport(
    ContentImportPlan.unchecked(
      LearningContentFile(
        exportedAt: DateTime.utc(2026, 10, 24, 8),
        packs: const [_enPack],
      ),
    ),
  );
  final stub = designer ?? _StubDesigner();
  final controller = LocalAiHomeController(
    space: SpaceId.guest(),
    sessions: sessions,
    sceneDesigner: stub,
    roles: roles,
    assets: assets,
    learning: LearningLibraryRepository(db),
  );
  return _Fixture(
    root: root,
    db: db,
    files: files,
    roles: roles,
    sessions: sessions,
    controller: controller,
    designer: stub,
  );
}

ConversationRoleDraft _roleDraft(String name, String tagline) {
  return ConversationRoleDraft(
    name: name,
    tagline: tagline,
    templateId: 'peer_roommate',
    directorPrompt: '【角色】\n$name\n你是一位合租的室友。',
    directorFields: const DirectorFields(
      identity: '合租的室友',
      speechHabits: '先回应，再带出自然的说法',
      performance: '语速自然，情绪真实',
      languagePractice: '用目标语言聊天',
    ),
    sourceKind: VoiceSourceKind.design,
    designPrompt: '清晰自然的测试音色',
    style: const VoiceStyle(),
  );
}

Future<ProviderContainer> _pumpScreen(
  WidgetTester tester, {
  required _Fixture fixture,
  LlmTextReadiness readiness = LlmTextReadiness.ready,
  ValueChanged<String>? onSessionOpened,
}) async {
  tester.view.physicalSize = const Size(1000, 2200);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final router = GoRouter(
    initialLocation: '/local-ai/new',
    routes: [
      GoRoute(
        path: '/local-ai/new',
        builder: (_, __) => NewConversationScreen(space: SpaceId.guest()),
      ),
      GoRoute(
        path: '/local-ai/conversation',
        builder: (_, state) {
          final sessionId = state.uri.queryParameters['sessionId'] ?? '';
          onSessionOpened?.call(sessionId);
          return Scaffold(
            appBar: AppBar(title: const Text('会话占位')),
            body: Text('session:$sessionId'),
          );
        },
      ),
      GoRoute(
        path: '/local-ai/settings',
        builder: (_, __) => const Scaffold(body: Center(child: Text('设置页'))),
      ),
    ],
  );
  addTearDown(router.dispose);

  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(fixture.db),
      localAiFileStoreProvider.overrideWithValue(fixture.files),
      localAiHomeControllerProvider(SpaceId.guest())
          .overrideWith((ref) => fixture.controller),
      llmTextReadinessProvider(SpaceId.guest())
          .overrideWith((ref) async => readiness),
      mimoTtsClientProvider.overrideWithValue(FakeTtsSynthesizer([])),
      audioOutputProvider.overrideWithValue(RecordingAudioOutput()),
      deviceFileGatewayProvider.overrideWithValue(_Gateway()),
      learningBootstrapProvider.overrideWith((ref) async {}),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<void> _openStructuredStep(WidgetTester tester) async {
  await tester.tap(find.text('下一步'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('结构化聊天'));
  await tester.pumpAndSettle();
}

void main() {
  late _Fixture fixture;
  late _Fixture designing;
  setUp(() async {
    fixture = await _createFixture();
    designing = await _createFixture();
  });

  tearDown(() async {
    if (fixture.controller.mounted) {
      fixture.controller.dispose();
    }
    await fixture.db.close();
    if (await fixture.root.exists()) {
      await fixture.root.delete(recursive: true);
    }
    if (designing.controller.mounted) {
      designing.controller.dispose();
    }
    await designing.db.close();
    if (await designing.root.exists()) {
      await designing.root.delete(recursive: true);
    }
  });

  testWidgets('not-ready model blocks the role step', (tester) async {
    await _pumpScreen(
      tester,
      fixture: fixture,
      readiness: LlmTextReadiness.missingProfile,
    );

    expect(
      find.byKey(const Key('new-conversation-model-required')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('new-conversation-open-settings')),
      findsOneWidget,
    );
    expect(find.text('这次和谁聊？'), findsNothing);
  });

  testWidgets('ready model keeps the role-first flow', (tester) async {
    await fixture.roles.ensureDefaultRole(SpaceId.guest());
    await _pumpScreen(tester, fixture: fixture);

    expect(find.text('这次和谁聊？'), findsOneWidget);
    expect(
      find.byKey(const Key('new-conversation-model-required')),
      findsNothing,
    );
  });

  testWidgets('role step lists roles with the default preselected', (
    tester,
  ) async {
    final defaultRole = await fixture.roles.ensureDefaultRole(SpaceId.guest());
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    await _pumpScreen(tester, fixture: fixture);

    expect(find.text('这次和谁聊？'), findsOneWidget);
    expect(find.text('Mia · 留学生室友'), findsOneWidget);
    expect(find.text('文字设计'), findsOneWidget);
    expect(find.text('预置'), findsOneWidget);
    expect(
      tester
          .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
          .groupValue,
      defaultRole.id,
    );
    final nextButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '下一步'),
    );
    expect(nextButton.onPressed, isNotNull);
  });

  testWidgets('role step refreshes preselected default after it changes', (
    tester,
  ) async {
    final initial = await fixture.roles.ensureDefaultRole(SpaceId.guest());
    final mia = await fixture.roles.createRole(
      SpaceId.guest(),
      _roleDraft('Mia', '留学生室友'),
    );
    await _pumpScreen(tester, fixture: fixture);

    expect(
      tester
          .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
          .groupValue,
      initial.id,
    );

    await fixture.roles.setDefaultRole(SpaceId.guest(), mia.id);
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
          .groupValue,
      mia.id,
    );
  });

  testWidgets('selecting a role never changes the stored default', (
    tester,
  ) async {
    final defaultRole = await fixture.roles.ensureDefaultRole(SpaceId.guest());
    final mia = await fixture.roles.createRole(
      SpaceId.guest(),
      _roleDraft('Mia', '留学生室友'),
    );
    await _pumpScreen(tester, fixture: fixture);

    await tester.tap(find.text('Mia · 留学生室友'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
          .groupValue,
      mia.id,
    );

    expect(
      (await fixture.roles.getDefaultRole(SpaceId.guest()))!.id,
      defaultRole.id,
    );
  });

  testWidgets('general mode creates immediately with the selected role', (
    tester,
  ) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    final opened = <String>[];
    await _pumpScreen(tester, fixture: fixture, onSessionOpened: opened.add);

    await tester.tap(find.text('Mia · 留学生室友'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('普通聊天'));
    await tester.pumpAndSettle();
    expect(find.text('开始聊天'), findsOneWidget);
    await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
    await tester.pumpAndSettle();

    final session = (await fixture.sessions.listSessions(SpaceId.guest()))
        .single;
    expect(opened, [session.id]);
    expect(session.mode, LocalChatMode.general);
    expect(session.roleSnapshot!.name, 'Mia');
    expect(session.roleSnapshot!.tagline, '留学生室友');
  });

  testWidgets('structured mode expands its form without another next step', (
    tester,
  ) async {
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('Mia', '留学生室友'));
    final opened = <String>[];
    await _pumpScreen(tester, fixture: fixture, onSessionOpened: opened.add);

    await tester.tap(find.text('Mia · 留学生室友'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('结构化聊天'));
    await tester.pumpAndSettle();
    expect(find.text('下一步'), findsNothing);
    expect(find.text('设置结构化对话'), findsOneWidget);
    expect(find.byType(StructuredChatForm), findsOneWidget);
    expect(find.text('开始聊天'), findsOneWidget);
    expect(
      find.byKey(const Key('new-conversation-start-chat')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('start-structured-chat')), findsNothing);

    await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
    await tester.pumpAndSettle();

    final session = (await fixture.sessions.listSessions(SpaceId.guest()))
        .single;
    expect(opened, [session.id]);
    expect(session.mode, LocalChatMode.structured);
    expect(session.roleSnapshot!.name, 'Mia');
  });

  testWidgets(
    'structured start shows designing state and keeps the form on failure',
    (tester) async {
      final gate = Completer<StructuredChatScene>();
      designing.designer.gate = gate;
      // The provider scope disposes this controller when the test ends.
      await _pumpScreen(tester, fixture: designing);
      await _openStructuredStep(tester);

      await tester.enterText(
        find.byKey(const Key('structured-topic')),
        '在咖啡店点单',
      );
      await tester.tap(find.byKey(const Key('new-conversation-start-chat')));
      await tester.pump();

      expect(find.text('正在设计场景…'), findsOneWidget);

      // Taps while designing are ignored: no second scene design may start.
      await tester.tap(
        find.byKey(const Key('new-conversation-start-chat')),
        warnIfMissed: false,
      );
      await tester.pump();

      // The synchronous guard stops the second tap before any rebuild can.
      expect(designing.designer.calls, 1);

      gate.completeError(
        const StructuredChatSceneDesignException('场景生成失败，请重试'),
      );
      await tester.pumpAndSettle();

      expect(find.text('场景生成失败，请重试'), findsOneWidget);
      expect(find.text('正在设计场景…'), findsNothing);
      final topicField = tester.widget<TextField>(
        find.byKey(const Key('structured-topic')),
      );
      expect(topicField.controller?.text, '在咖啡店点单');
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const Key('new-conversation-start-chat')),
            )
            .onPressed,
        isNotNull,
      );
      expect(designing.controller.state.sessions, isEmpty);
    },
  );
}
