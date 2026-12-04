import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart'
    hide VoiceProfile, ConversationRole;
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_language_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_language_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_language_management_screen.dart';

class _FakeLanguageRepository extends LearningLanguageRepository {
  _FakeLanguageRepository(super.db);

  final List<String> calls = <String>[];
  LearningLanguageException? throwOnDelete;
  LearningLanguageException? throwOnRename;

  @override
  Future<List<LearningLanguageSummary>> listLanguageSummaries() async {
    return const [
      LearningLanguageSummary(
        language: LearningLanguage(code: 'en', name: '英语'),
        materialCount: 2,
      ),
      LearningLanguageSummary(
        language: LearningLanguage(code: 'ja', name: '日语'),
        materialCount: 0,
      ),
    ];
  }

  @override
  Future<void> addLanguage({
    required String code,
    required String name,
    String? nativeName,
  }) async {
    calls.add('addLanguage:$code');
  }

  @override
  Future<void> renameLanguage({
    required String code,
    required String name,
  }) async {
    calls.add('renameLanguage:$code/$name');
    final error = throwOnRename;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<void> deleteLanguage(String code, {bool force = false}) async {
    calls.add('deleteLanguage:$code/force=$force');
    final error = throwOnDelete;
    if (error != null && !force) {
      throw error;
    }
  }
}

void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1000, 2200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

GoRouter _router() {
  return GoRouter(
    initialLocation: '/learning/data/languages',
    routes: [
      GoRoute(
        path: '/learning/data/languages',
        builder: (_, __) => const LearningLanguageManagementScreen(),
      ),
    ],
  );
}

Widget _screen(_FakeLanguageRepository repository) {
  return ProviderScope(
    overrides: [
      learningLanguageRepositoryProvider.overrideWithValue(repository),
      learningCatalogLanguageSummariesProvider.overrideWith(
        (ref) => Stream.fromFuture(repository.listLanguageSummaries()),
      ),
    ],
    child: MaterialApp.router(theme: buildAppTheme(), routerConfig: _router()),
  );
}

void main() {
  testWidgets('language list shows material counts and no domain copy', (
    tester,
  ) async {
    _useTallSurface(tester);
    final repository = _FakeLanguageRepository(
      AppDatabase.forTesting(NativeDatabase.memory()),
    );
    await tester.pumpWidget(_screen(repository));
    await tester.pumpAndSettle();

    expect(find.text('学习语言'), findsOneWidget);
    expect(find.text('英语 (en)'), findsOneWidget);
    expect(find.text('2 份资源素材'), findsOneWidget);
    expect(find.text('日语 (ja)'), findsOneWidget);
    expect(find.text('0 份资源素材'), findsOneWidget);
    expect(find.textContaining('领域'), findsNothing);
    expect(find.textContaining('学习语言是学习计划'), findsNothing);
  });

  testWidgets('add language dialog submits only a language', (tester) async {
    _useTallSurface(tester);
    final repository = _FakeLanguageRepository(
      AppDatabase.forTesting(NativeDatabase.memory()),
    );
    await tester.pumpWidget(_screen(repository));
    await tester.pumpAndSettle();

    await tester.tap(find.text('+ 添加语言'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('法语 (fr)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();

    expect(repository.calls, contains('addLanguage:fr'));
    expect(repository.calls.where((call) => call.contains('domain')), isEmpty);
  });

  testWidgets('language tile offers rename through a dialog', (tester) async {
    _useTallSurface(tester);
    final repository = _FakeLanguageRepository(
      AppDatabase.forTesting(NativeDatabase.memory()),
    );
    await tester.pumpWidget(_screen(repository));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('language-rename-en')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'English');
    await tester.tap(find.text('改名').last);
    await tester.pumpAndSettle();

    expect(repository.calls, contains('renameLanguage:en/English'));
  });

  testWidgets('deleting a language with materials asks for force confirm', (
    tester,
  ) async {
    _useTallSurface(tester);
    final repository = _FakeLanguageRepository(
      AppDatabase.forTesting(NativeDatabase.memory()),
    );
    repository.throwOnDelete = const LearningLanguageException(
      LearningLanguageErrorKind.wordsExist,
      wordCount: 2,
    );
    await tester.pumpWidget(_screen(repository));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('language-delete-en')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    // The copy shows in the force dialog (and once as the page error).
    expect(find.textContaining('删除将同时移除这些单词及其学习记录'), findsWidgets);
    expect(find.text('连内容一起删'), findsOneWidget);
    await tester.tap(find.text('连内容一起删'));
    await tester.pumpAndSettle();

    expect(repository.calls, contains('deleteLanguage:en/force=true'));
  });

  testWidgets('builtin material blocks deletion with clear copy', (
    tester,
  ) async {
    _useTallSurface(tester);
    final repository = _FakeLanguageRepository(
      AppDatabase.forTesting(NativeDatabase.memory()),
    );
    repository.throwOnDelete = const LearningLanguageException(
      LearningLanguageErrorKind.builtinContent,
    );
    await tester.pumpWidget(_screen(repository));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('language-delete-en')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(find.text('该语言包含不可删除的内置示例资料，无法删除该语言。'), findsOneWidget);
    expect(
      repository.calls.where((call) => call.contains('force=true')),
      isEmpty,
    );
  });

  testWidgets('plan-occupied language delete offers a forced reselection', (
    tester,
  ) async {
    _useTallSurface(tester);
    final repository = _FakeLanguageRepository(
      AppDatabase.forTesting(NativeDatabase.memory()),
    );
    repository.throwOnDelete = const LearningLanguageException(
      LearningLanguageErrorKind.planInUse,
    );
    await tester.pumpWidget(_screen(repository));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('language-delete-en')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(find.text('删除并清空计划选择'), findsOneWidget);
    expect(find.textContaining('强制删除会删除该语言的资源素材'), findsOneWidget);
    await tester.tap(find.text('删除并清空计划选择'));
    await tester.pumpAndSettle();

    expect(repository.calls, contains('deleteLanguage:en/force=true'));
  });
}
