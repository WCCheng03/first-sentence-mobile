import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway_provider.dart';
import 'package:first_sentence_mobile/core/diagnostics/app_diagnostics.dart';
import 'package:first_sentence_mobile/core/diagnostics/diagnostics_providers.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/startup_recovery_banner.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';

import '../../../support/fakes.dart';

void main() {
  testWidgets('shows a retryable banner when startup recovery fails', (
    tester,
  ) async {
    var attempts = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          learningHomeReadyProvider.overrideWith((ref) async => null),
          localAiBootstrapProvider.overrideWith((ref) async {
            attempts++;
            if (attempts == 1) {
              throw StateError('startup failure');
            }
            return const LocalRecoveryReport(
              interruptedMessages: 0,
              missingAudioSegments: 0,
              removedOrphanFiles: 0,
            );
          }),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          builder: (context, child) =>
              StartupRecoveryBanner(child: child ?? const SizedBox.shrink()),
          home: const Scaffold(body: Text('app content')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('startup-recovery-banner')), findsOneWidget);
    expect(find.text('app content'), findsOneWidget);
    expect(find.textContaining('startup failure'), findsNothing);

    await tester.tap(find.byKey(const Key('startup-recovery-retry')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('startup-recovery-banner')), findsNothing);
    expect(attempts, 2);
  });

  testWidgets('exports diagnostics from the recovery banner', (tester) async {
    final gateway = QueueDeviceFileGateway();
    final diagnostics = AppDiagnostics(store: MemoryDiagnosticLogStore());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          learningHomeReadyProvider.overrideWith((ref) async => null),
          localAiBootstrapProvider.overrideWith(
            (ref) async => throw StateError('startup failure'),
          ),
          appDiagnosticsProvider.overrideWithValue(diagnostics),
          deviceFileGatewayProvider.overrideWithValue(gateway),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          builder: (context, child) =>
              StartupRecoveryBanner(child: child ?? const SizedBox.shrink()),
          home: const Scaffold(body: Text('app content')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('startup-recovery-diagnostics')));
    await tester.pumpAndSettle();

    expect(gateway.shareCalls, 1);
    expect(gateway.sharedName, startsWith('langrage-diagnostics-'));
    expect(gateway.sharedBytes, isNotNull);
  });

  testWidgets('defers startup recovery until learning home settles', (
    tester,
  ) async {
    final home = Completer<LearningHomeData?>();
    var attempts = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          learningHomeReadyProvider.overrideWith((ref) => home.future),
          localAiBootstrapProvider.overrideWith((ref) async {
            attempts++;
            return const LocalRecoveryReport(
              interruptedMessages: 0,
              missingAudioSegments: 0,
              removedOrphanFiles: 0,
            );
          }),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          builder: (context, child) =>
              StartupRecoveryBanner(child: child ?? const SizedBox.shrink()),
          home: const Scaffold(body: Text('app content')),
        ),
      ),
    );

    await tester.pump();
    expect(attempts, 0);

    home.complete(null);
    await tester.pumpAndSettle();

    expect(attempts, 1);
  });

  test('does not rerun recovery when the home refreshes later', () async {
    final home = Completer<LearningHomeData?>();
    var attempts = 0;
    final container = ProviderContainer(
      overrides: [
        learningHomeReadyProvider.overrideWith((ref) => home.future),
        localAiBootstrapProvider.overrideWith((ref) async {
          attempts++;
          return const LocalRecoveryReport(
            interruptedMessages: 0,
            missingAudioSegments: 0,
            removedOrphanFiles: 0,
          );
        }),
      ],
    );
    addTearDown(container.dispose);

    final recovery = container.read(localAiStartupRecoveryProvider.future);
    expect(attempts, 0);

    home.complete(null);
    await recovery;
    expect(attempts, 1);

    container.invalidate(learningHomeReadyProvider);
    await container.read(learningHomeReadyProvider.future);
    await Future<void>.delayed(Duration.zero);

    expect(attempts, 1);
  });

  test('reruns recovery when the local AI bootstrap is invalidated', () async {
    final home = Completer<LearningHomeData?>();
    var attempts = 0;
    final container = ProviderContainer(
      overrides: [
        learningHomeReadyProvider.overrideWith((ref) => home.future),
        localAiBootstrapProvider.overrideWith((ref) async {
          attempts++;
          return const LocalRecoveryReport(
            interruptedMessages: 0,
            missingAudioSegments: 0,
            removedOrphanFiles: 0,
          );
        }),
      ],
    );
    addTearDown(container.dispose);

    final first = container.read(localAiStartupRecoveryProvider.future);
    home.complete(null);
    await first;
    expect(attempts, 1);

    container.invalidate(localAiBootstrapProvider);
    await container.read(localAiStartupRecoveryProvider.future);

    expect(attempts, 2);
  });

  test('runs recovery after the learning home fails', () async {
    var attempts = 0;
    final container = ProviderContainer(
      overrides: [
        learningHomeReadyProvider.overrideWith(
          (ref) async => throw StateError('home failed'),
        ),
        localAiBootstrapProvider.overrideWith((ref) async {
          attempts++;
          return const LocalRecoveryReport(
            interruptedMessages: 0,
            missingAudioSegments: 0,
            removedOrphanFiles: 0,
          );
        }),
      ],
    );
    addTearDown(container.dispose);

    await container.read(localAiStartupRecoveryProvider.future);

    expect(attempts, 1);
  });
}
