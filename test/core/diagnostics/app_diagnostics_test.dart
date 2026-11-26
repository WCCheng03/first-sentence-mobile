import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/diagnostics/app_diagnostics.dart';

void main() {
  test('export contains redacted error types and stack frames only', () async {
    final diagnostics = AppDiagnostics(
      store: MemoryDiagnosticLogStore(),
      clock: () => DateTime.utc(2026, 10, 29, 12, 30),
    );
    diagnostics.record(
      Exception('super-secret API key'),
      StackTrace.fromString('frame one\nframe two'),
      source: 'unit test',
    );
    await diagnostics.flush();

    final bytes = await diagnostics.exportBundle(
      appVersion: 'test-version',
      now: DateTime.utc(2026, 10, 29, 12, 31),
    );
    final text = utf8.decode(bytes);
    expect(text, isNot(contains('super-secret API key')));
    expect(text, contains('unit_test'));
    expect(text, contains('frame one'));
    expect(text, contains('"appVersion": "test-version"'));
    expect(text, contains('"kind": "langrage.diagnostics"'));
  });

  test('file store persists events and clear removes them', () async {
    final root = await Directory.systemTemp.createTemp('diagnostics-test-');
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final store = FileDiagnosticLogStore(root);
    final diagnostics = AppDiagnostics(store: store);
    diagnostics.record(StateError('private message'), null, source: 'file');
    await diagnostics.flush();

    final exported = utf8.decode(
      await diagnostics.exportBundle(appVersion: 'test'),
    );
    expect(exported, contains('StateError'));
    expect(exported, isNot(contains('private message')));

    await diagnostics.clear();
    expect(await diagnostics.events(), isEmpty);
  });

  test('generation diagnostics include counts but never content', () async {
    final diagnostics = AppDiagnostics(
      store: MemoryDiagnosticLogStore(),
      clock: () => DateTime.utc(2026, 10, 29, 12, 30),
    );
    diagnostics.recordStructuredEvent(
      source: 'learning-generation',
      eventType: 'retryScheduled',
      context: {
        'phase': 'retryScheduled',
        'chunkIndex': 2,
        'attempt': 1,
        'failureKind': 'network',
        'compatibilityFallback': 1,
      },
    );
    await diagnostics.flush();

    final bytes = await diagnostics.exportBundle(
      appVersion: 'test',
      now: DateTime.utc(2026, 10, 29, 12, 31),
    );
    final text = utf8.decode(bytes);
    expect(text, contains('retryScheduled'));
    expect(text, contains('"chunkIndex": 2'));
    expect(text, contains('"attempt": 1'));
    expect(text, contains('"failureKind": "network"'));
    expect(text, contains('"compatibilityFallback": 1'));
    expect(text, isNot(contains('private source text')));
    expect(text, isNot(contains('secret-api-key')));
  });

  test('structured events drop unsafe context keys', () async {
    final diagnostics = AppDiagnostics(
      store: MemoryDiagnosticLogStore(),
      clock: () => DateTime.utc(2026, 10, 29, 12, 30),
    );
    diagnostics.recordStructuredEvent(
      source: 'learning-generation',
      eventType: 'taskStarted',
      context: {
        'phase': 'preparing',
        'sourceText': 'private source text',
        'fileName': 'private-notes.pdf',
        'prompt': 'you are a helpful assistant',
        'response': 'model response body',
        'apiKey': 'secret-api-key',
        'headers': {'authorization': 'Bearer secret-api-key'},
        'endpoint': 'https://api.example.com/v1/chat/completions',
      },
    );
    await diagnostics.flush();

    final bytes = await diagnostics.exportBundle(
      appVersion: 'test',
      now: DateTime.utc(2026, 10, 29, 12, 31),
    );
    final text = utf8.decode(bytes);
    expect(text, contains('"phase": "preparing"'));
    expect(text, isNot(contains('private source text')));
    expect(text, isNot(contains('private-notes')));
    expect(text, isNot(contains('you are a helpful assistant')));
    expect(text, isNot(contains('model response body')));
    expect(text, isNot(contains('secret-api-key')));
    expect(text, isNot(contains('api.example.com')));
  });

  test('full generation diagnostics fit the structured context cap', () {
    final context = <String, Object?>{
      'phase': 'ready',
      'chunkIndex': 2,
      'attempt': 3,
      'failureKind': 'invalidJson',
      'failureCategory': 'format',
      'retryState': 'scheduled',
      'retryDelayMs': 8000,
      'nextRetryInMs': 4000,
      'retryingChunkCount': 1,
      'elapsedMs': 12000,
      'reviewChangedCount': 2,
      'generationCalls': 1,
      'generationRepairCalls': 1,
      'extractionCalls': 1,
      'extractionRepairCalls': 1,
      'wordGenerationCalls': 1,
      'wordGenerationRepairCalls': 1,
      'reviewCalls': 1,
      'reviewRepairCalls': 1,
      'compatibilityFallback': 1,
      'networkRetry': 1,
      'manualWordReview': 1,
      'wordCoreCalls': 1,
      'wordCoreRepairCalls': 1,
      'wordCoreFreshRetryCalls': 1,
      'wordQuestionsCalls': 1,
      'wordQuestionsRepairCalls': 1,
      'wordQuestionsFreshRetryCalls': 1,
      'wordReviewCalls': 1,
      'wordReviewCorrectionCalls': 1,
      'validationIssueTotal': 4,
      'validationIssueTop': 'invalidJson',
      'validationIssueTopCount': 2,
      'validationIssueBreakdown': 'invalidJson:2-other:1',
      'structuredOutputMode': 'toolCall',
      'structuredOutputFallbackFrom': 'jsonSchema',
      'structuredOutputFallbackTo': 'toolCall',
      'outputTruncated': true,
      'wordCompletedCount': 7,
      'wordSkippedCount': 2,
      'skipReasonTop': 'questionCoverageInvalid',
      'reviewUnavailableCount': 1,
      'repairRecoveredCount': 1,
      'freshRetryRecoveredCount': 1,
      'rawModelOutput': '{"headword":"secret"}',
    };

    final sanitized = AppDiagnostics.sanitizeStructuredContext(context);

    expect(sanitized.length, 44);
    for (final entry in context.entries.where(
      (entry) => entry.key != 'rawModelOutput',
    )) {
      expect(sanitized, containsPair(entry.key, entry.value));
    }
    expect(sanitized.containsKey('rawModelOutput'), isFalse);
  });
}
