import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_transfer_service.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_data_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/resource_material_import_screen.dart';

import '../../../support/fakes.dart';
import '../../../support/harness.dart';
import '../../../support/learning_generation_fakes.dart';

final DateTime _now = DateTime.utc(2026, 11, 3, 8);

LearningPack _pack({
  String id = 'material.imported',
  String title = '旅行英语',
  String headword = 'journey',
  String languageCode = 'en',
  String languageName = '英语',
  bool withQuestions = true,
}) {
  return LearningPack(
    id: id,
    version: 1,
    title: title,
    language: LearningLanguage(code: languageCode, name: languageName),
    words: [
      LearningWord(
        id: headword,
        headword: headword,
        senseKey: headword,
        definitions: const ['旅行'],
        forms: [LearningForm(key: 'base', text: headword)],
        questions: withQuestions
            ? [
                LearningQuestion(
                  id: '$headword.choice',
                  type: LearningQuestionType.choice,
                  stem: '选择 $headword 的释义',
                  options: const ['旅行', '工作'],
                  answers: const ['旅行'],
                ),
                LearningQuestion(
                  id: '$headword.base.fill',
                  type: LearningQuestionType.dictation,
                  stem: '朗读 $headword 的形式',
                  formKey: 'base',
                  answers: [headword],
                ),
                LearningQuestion(
                  id: '$headword.base.spell',
                  type: LearningQuestionType.dictation,
                  stem: '拼写 $headword',
                  formKey: 'base',
                  answers: [headword],
                ),
              ]
            : const [],
      ),
    ],
  );
}

class _FakeContentTransfer extends LearningTransferService {
  _FakeContentTransfer(this.file)
    : super(
        gateway: QueueDeviceFileGateway(),
        contentGateway: QueueLearningContentFileGateway(),
        currentDatabaseSchemaVersion: 20,
      );

  final PickedDeviceFile? file;
  int pickCalls = 0;

  @override
  Future<PickedLearningContent?> pickContent() async {
    pickCalls++;
    final picked = file;
    if (picked == null) return null;
    final decoded = decodeLearningContent(utf8.decode(picked.bytes));
    return PickedLearningContent(file: decoded, source: picked);
  }
}

PickedDeviceFile _contentFile(List<LearningPack> packs) {
  final source = encodeLearningContent(
    LearningContentFile(exportedAt: _now, packs: packs),
  );
  return PickedDeviceFile(
    fileName: 'materials.json',
    bytes: Uint8List.fromList(utf8.encode(source)),
  );
}

typedef _Harness = ({
  AppDatabase database,
  FakeLearningLibraryRepository repository,
  _FakeContentTransfer transfer,
  GoRouter router,
});

Future<_Harness> _pumpScreen(
  WidgetTester tester, {
  required AppDatabase database,
  required FakeLearningLibraryRepository repository,
  required PickedDeviceFile? file,
}) async {
  useTallSurface(tester);
  final transfer = _FakeContentTransfer(file);
  final router = GoRouter(
    initialLocation: '/learning/data/materials/import',
    routes: [
      GoRoute(
        path: '/learning/data/materials/import',
        builder: (_, __) => const ResourceMaterialImportScreen(),
      ),
      GoRoute(
        path: '/home',
        builder: (_, __) => const Scaffold(body: Center(child: Text('/home'))),
      ),
      GoRoute(
        path: '/learning/data',
        builder: (_, __) =>
            const Scaffold(body: Center(child: Text('/learning/data'))),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        libraryRepositoryProvider.overrideWithValue(repository),
        learningTransferServiceProvider.overrideWithValue(transfer),
      ],
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  return (
    database: database,
    repository: repository,
    transfer: transfer,
    router: router,
  );
}

void main() {
  testWidgets('advertises json and sqlite material files', (tester) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final repository = FakeLearningLibraryRepository(database);
    await _pumpScreen(
      tester,
      database: database,
      repository: repository,
      file: null,
    );

    expect(find.textContaining('SQLite'), findsOneWidget);
    expect(find.textContaining('.json'), findsOneWidget);
    expect(find.textContaining('导入前会先显示内容和冲突'), findsNothing);
    expect(find.text('JSON (.json) / SQLite (.db / .sqlite)'), findsOneWidget);
  });

  testWidgets('previews then imports one material without selecting it', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final repository = FakeLearningLibraryRepository(database);
    final existing = _pack(id: 'material.existing', title: '现有资料');
    await repository.applyContentImport(
      ContentImportPlan.unchecked(LearningContentFile(packs: [existing])),
    );
    final plan = await repository.savePlan(
      languageCode: 'en',
      materialIds: [existing.id],
      dailyNewCount: 10,
    );
    repository.applyCalls = 0;

    final harness = await _pumpScreen(
      tester,
      database: database,
      repository: repository,
      file: _contentFile([_pack()]),
    );

    await tester.tap(find.byKey(const Key('pick-resource-material-file')));
    await tester.pumpAndSettle();

    expect(harness.transfer.pickCalls, 1);
    expect(find.text('旅行英语'), findsOneWidget);
    expect(find.text('英语'), findsOneWidget);
    expect(find.text('1 个词 · 3 道题'), findsOneWidget);

    await tester.tap(find.byKey(const Key('confirm-resource-material-import')));
    await tester.pumpAndSettle();

    expect(harness.repository.applyCalls, 1);
    expect(find.text('已添加 1 份资源素材'), findsOneWidget);
    expect((await repository.currentPlan())!.materialIds, [existing.id]);
    expect(plan.materialIds, [existing.id]);

    await tester.tap(
      find.byKey(const Key('complete-resource-material-import')),
    );
    await tester.pumpAndSettle();
    expect(find.text('/home'), findsOneWidget);
  });

  testWidgets(
    'preview card counts generated questions for empty-question words',
    (tester) async {
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      final repository = FakeLearningLibraryRepository(database);
      await _pumpScreen(
        tester,
        database: database,
        repository: repository,
        file: _contentFile([_pack(withQuestions: false)]),
      );
      await tester.tap(find.byKey(const Key('pick-resource-material-file')));
      await tester.pumpAndSettle();
      expect(find.text('1 个词 · 3 道题'), findsOneWidget);
    },
  );

  testWidgets('requires an explicit conflict choice before import', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final repository = FakeLearningLibraryRepository(database);
    await repository.applyContentImport(
      ContentImportPlan.unchecked(
        LearningContentFile(
          packs: [
            _pack(id: 'material.conflict', title: '旧资料', headword: 'old'),
          ],
        ),
      ),
    );
    repository.applyCalls = 0;
    final harness = await _pumpScreen(
      tester,
      database: database,
      repository: repository,
      file: _contentFile([
        _pack(id: 'material.conflict', title: '新资料', headword: 'new'),
      ]),
    );

    await tester.tap(find.byKey(const Key('pick-resource-material-file')));
    await tester.pumpAndSettle();

    expect(find.text('发现 1 个导入冲突'), findsOneWidget);
    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('confirm-resource-material-import')),
    );
    expect(confirm.onPressed, isNull);

    await tester.tap(
      find.byKey(const Key('import-conflict-material.conflict-skip')),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const Key('confirm-resource-material-import')),
          )
          .onPressed,
      isNotNull,
    );

    await tester.tap(find.byKey(const Key('confirm-resource-material-import')));
    await tester.pumpAndSettle();
    expect(harness.repository.applyCalls, 1);
    expect(find.text('已跳过所选资源素材'), findsOneWidget);
    expect(find.text('已添加 0 份资源素材'), findsNothing);
  });

  testWidgets('invalid content shows a recoverable error state', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final repository = FakeLearningLibraryRepository(database);
    await _pumpScreen(
      tester,
      database: database,
      repository: repository,
      file: PickedDeviceFile(
        fileName: 'broken.json',
        bytes: Uint8List.fromList(utf8.encode('{}')),
      ),
    );

    await tester.tap(find.byKey(const Key('pick-resource-material-file')));
    await tester.pumpAndSettle();

    expect(find.text('无法导入学习资料'), findsOneWidget);
    expect(
      find.byKey(const Key('retry-resource-material-import')),
      findsOneWidget,
    );
  });

  testWidgets('equal-hash import reports no change', (tester) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final repository = FakeLearningLibraryRepository(database);
    final pack = _pack(id: 'material.same', title: '相同资料');
    await repository.applyContentImport(
      ContentImportPlan.unchecked(LearningContentFile(packs: [pack])),
    );
    repository.applyCalls = 0;
    final harness = await _pumpScreen(
      tester,
      database: database,
      repository: repository,
      file: _contentFile([pack]),
    );

    await tester.tap(find.byKey(const Key('pick-resource-material-file')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-resource-material-import')));
    await tester.pumpAndSettle();

    expect(harness.repository.applyCalls, 1);
    expect(find.text('资源素材没有变化'), findsOneWidget);
    expect(find.text('已添加 0 份资源素材'), findsNothing);
  });
  testWidgets(
    'completing an import keeps the back stack for edge-swipe return',
    (tester) async {
      useTallSurface(tester);
      final database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      final repository = FakeLearningLibraryRepository(database);
      final transfer = _FakeContentTransfer(_contentFile([_pack()]));
      final router = GoRouter(
        initialLocation: '/home',
        routes: [
          GoRoute(
            path: '/home',
            builder: (context, state) => Scaffold(
              body: Center(
                child: OutlinedButton(
                  key: const Key('test-open-data'),
                  onPressed: () => context.push('/learning/data'),
                  child: const Text('open data'),
                ),
              ),
            ),
          ),
          GoRoute(
            path: '/learning/data',
            builder: (_, __) => const LearningDataScreen(),
          ),
          GoRoute(
            path: '/learning/data/materials/import',
            builder: (_, __) => const ResourceMaterialImportScreen(),
          ),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(database),
            libraryRepositoryProvider.overrideWithValue(repository),
            learningTransferServiceProvider.overrideWithValue(transfer),
            learningBootstrapProvider.overrideWith((ref) async {}),
          ],
          child: MaterialApp.router(
            theme: buildAppTheme(),
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('test-open-data')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('add-resource-material')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import-resource-material')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pick-resource-material-file')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('confirm-resource-material-import')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('complete-resource-material-import')),
      );
      await tester.pumpAndSettle();

      // Back on the data screen with the caller's stack intact: '/home' is still
      // beneath, so an edge swipe returns instead of exiting the app.
      expect(find.text('旅行英语'), findsOneWidget);
      expect(router.routerDelegate.currentConfiguration.matches, hasLength(2));
    },
  );

  testWidgets('completing an import refreshes the resource material list', (
    tester,
  ) async {
    useTallSurface(tester);
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final repository = FakeLearningLibraryRepository(database);
    final transfer = _FakeContentTransfer(_contentFile([_pack()]));
    final router = GoRouter(
      initialLocation: '/learning/data',
      routes: [
        GoRoute(
          path: '/learning/data',
          builder: (_, __) => const LearningDataScreen(),
        ),
        GoRoute(
          path: '/learning/data/materials/import',
          builder: (_, __) => const ResourceMaterialImportScreen(),
        ),
        GoRoute(
          path: '/plan',
          builder: (_, __) =>
              const Scaffold(body: Center(child: Text('/plan'))),
        ),
        GoRoute(
          path: '/learning/generate',
          builder: (_, __) =>
              const Scaffold(body: Center(child: Text('/learning/generate'))),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(database),
          libraryRepositoryProvider.overrideWithValue(repository),
          learningTransferServiceProvider.overrideWithValue(transfer),
          learningBootstrapProvider.overrideWith((ref) async {}),
        ],
        child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('还没有资源素材。'), findsOneWidget);
    await tester.tap(find.byKey(const Key('add-resource-material')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import-resource-material')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-resource-material-file')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-resource-material-import')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const Key('complete-resource-material-import')),
    );
    await tester.pumpAndSettle();

    expect(find.text('旅行英语'), findsOneWidget);
    expect(find.text('英语 · 1 个词 · 3 道题'), findsOneWidget);
  });
}
