import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_retry_policy.dart';

void main() {
  group('GenerationRetryPolicy', () {
    test('default policy allows one definite pre-send retry per chunk', () {
      const policy = GenerationRetryPolicy();

      expect(policy.networkAutoRetryEnabled, isTrue);
      expect(policy.maxNetworkAutoRetriesPerChunk, 1);
      expect(policy.retryDelay, const Duration(seconds: 8));
      expect(
        policy.canAutoRetry(usedRetries: 0, requestDefinitelyNotSent: true),
        isTrue,
      );
      expect(
        policy.canAutoRetry(usedRetries: 1, requestDefinitelyNotSent: true),
        isFalse,
      );
      expect(
        policy.canAutoRetry(usedRetries: 0, requestDefinitelyNotSent: false),
        isFalse,
      );
    });

    test('disabled policy never auto retries', () {
      const policy = GenerationRetryPolicy(networkAutoRetryEnabled: false);

      expect(
        policy.canAutoRetry(usedRetries: 0, requestDefinitelyNotSent: true),
        isFalse,
      );
    });

    test('constructor clamps the retry cap to one per chunk', () {
      const policy = GenerationRetryPolicy(maxNetworkAutoRetriesPerChunk: 2);

      expect(policy.maxNetworkAutoRetriesPerChunk, 1);
      expect(
        policy.canAutoRetry(usedRetries: 1, requestDefinitelyNotSent: true),
        isFalse,
      );
    });

    test('JSON round-trip preserves the complete policy', () {
      const policy = GenerationRetryPolicy(
        networkAutoRetryEnabled: false,
        maxNetworkAutoRetriesPerChunk: 1,
        retryDelay: Duration(seconds: 12),
      );

      final json = policy.toJson();
      final decoded = GenerationRetryPolicy.fromJson(json);

      expect(json, <String, Object?>{
        'networkAutoRetryEnabled': false,
        'maxNetworkAutoRetriesPerChunk': 1,
        'retryDelayMilliseconds': 12000,
      });
      expect(decoded.networkAutoRetryEnabled, isFalse);
      expect(decoded.maxNetworkAutoRetriesPerChunk, 1);
      expect(decoded.retryDelay, const Duration(seconds: 12));
    });

    test('JSON decoding clamps an oversized retry cap to one', () {
      final decoded = GenerationRetryPolicy.fromJson(const {
        'networkAutoRetryEnabled': false,
        'maxNetworkAutoRetriesPerChunk': 4,
        'retryDelayMilliseconds': 12000,
      });

      expect(decoded.maxNetworkAutoRetriesPerChunk, 1);
      expect(decoded.networkAutoRetryEnabled, isFalse);
      expect(decoded.retryDelay, const Duration(seconds: 12));
    });

    test('JSON decoding uses safe product defaults for missing values', () {
      final decoded = GenerationRetryPolicy.fromJson(const {});

      expect(decoded.networkAutoRetryEnabled, isTrue);
      expect(decoded.maxNetworkAutoRetriesPerChunk, 1);
      expect(decoded.retryDelay, const Duration(seconds: 8));
    });

    test('exposes fixed component recovery budgets and success threshold', () {
      const policy = GenerationRetryPolicy();

      expect(policy.formatRepairAttempts, 1);
      expect(policy.formatFreshRetryAttempts, 1);
      expect(policy.minimumSuccessRatio, 0.5);
    });
  });
}
