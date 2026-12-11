import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/diagnostics/app_diagnostics.dart';
import 'package:first_sentence_mobile/core/diagnostics/diagnostics_providers.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway_provider.dart';
import 'package:first_sentence_mobile/features/home/presentation/profile_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_reminder_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder.dart';

import '../../support/fakes.dart';
import '../../support/harness.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  List<Override> overrides() => [
    appDatabaseProvider.overrideWithValue(db),
    learningReminderConfigProvider.overrideWith(
      (_) => Stream.value(LearningReminderConfig.defaults),
    ),
  ];

  testWidgets('renders the local data hub without account actions', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 1800));
    await tester.pumpWidget(
      wrapApp(const ProfileScreen(), overrides: overrides()),
    );
    await tester.pumpAndSettle();

    expect(find.text('我的'), findsNothing);
    expect(find.text('本机学习资料'), findsNothing);
    expect(find.text('学习统计'), findsOneWidget);
    expect(find.text('学习提醒'), findsOneWidget);
    expect(find.text('数据管理'), findsOneWidget);
    expect(find.text('学习语言'), findsOneWidget);
    expect(find.text('语言与领域'), findsNothing);
    expect(find.text('对话角色'), findsOneWidget);
    expect(find.text('文本模型'), findsOneWidget);
    expect(find.text('语音识别'), findsOneWidget);
    expect(find.text('语音合成'), findsOneWidget);
    expect(find.text('AI 服务设置'), findsNothing);
    expect(find.text('功能说明'), findsOneWidget);
    expect(find.text('导出诊断信息'), findsOneWidget);
    expect(find.text('查看本地学习进度、掌握与待复习'), findsNothing);
    expect(find.text('学习资料库'), findsNothing);
    expect(find.textContaining('版本 '), findsNothing);
    expect(find.text('用于对话、造句与学习材料生成'), findsNothing);
    expect(find.text('录音上传时生效'), findsNothing);
    expect(find.text('新对话与单词发音'), findsNothing);
    expect(find.text('退出登录'), findsNothing);
    expect(find.textContaining('登录'), findsNothing);
    expect(find.textContaining('@'), findsNothing);
  });

  testWidgets('exports diagnostics from the debug-only hub entry', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 1800));
    final gateway = QueueDeviceFileGateway();
    final diagnostics = AppDiagnostics(store: MemoryDiagnosticLogStore());
    await tester.pumpWidget(
      wrapApp(
        const ProfileScreen(),
        overrides: [
          ...overrides(),
          appDiagnosticsProvider.overrideWithValue(diagnostics),
          deviceFileGatewayProvider.overrideWithValue(gateway),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('导出诊断信息'));
    await tester.pumpAndSettle();

    expect(gateway.shareCalls, 1);
    expect(gateway.sharedName, startsWith('langrage-diagnostics-'));
  });

  testWidgets('opens every local hub destination', (tester) async {
    useTallSurface(tester, size: const Size(380, 1200));
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => const Scaffold(body: ProfileScreen()),
        ),
        for (final path in const [
          '/stats',
          '/learning/reminder',
          '/learning/data',
          '/learning/data/languages',
          '/local-ai/settings',
          '/local-ai/settings/voice',
          '/local-ai/conversation-roles',
          '/features',
        ])
          GoRoute(
            path: path,
            builder: (_, state) =>
                Scaffold(body: Center(child: Text(state.uri.toString()))),
          ),
      ],
    );
    await pumpRouted(tester, router, overrides: overrides());

    final orderedDestinations = const [
      ('学习统计', '/stats'),
      ('学习提醒', '/learning/reminder'),
      ('对话角色', '/local-ai/conversation-roles'),
      ('文本模型', '/local-ai/settings?tab=text'),
      ('语音识别', '/local-ai/settings/voice?modality=asr'),
      ('语音合成', '/local-ai/settings/voice?modality=tts'),
      ('学习语言', '/learning/data/languages'),
      ('数据管理', '/learning/data'),
      ('功能说明', '/features'),
    ];
    final topOffsets = orderedDestinations
        .map((destination) => tester.getTopLeft(find.text(destination.$1)).dy)
        .toList(growable: false);
    expect(topOffsets, orderedEquals(topOffsets));

    for (final destination in orderedDestinations) {
      await tester.ensureVisible(find.text(destination.$1));
      await tester.tap(find.text(destination.$1));
      await tester.pumpAndSettle();
      expect(find.text(destination.$2), findsOneWidget);

      router.go('/');
      await tester.pumpAndSettle();
    }
  });
}
