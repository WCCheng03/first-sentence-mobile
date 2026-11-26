/// Persisted product policy for automatic retries after network failures.
class GenerationRetryPolicy {
  const GenerationRetryPolicy({
    this.networkAutoRetryEnabled = true,
    int maxNetworkAutoRetriesPerChunk = 1,
    this.retryDelay = const Duration(seconds: 8),
  }) : maxNetworkAutoRetriesPerChunk = maxNetworkAutoRetriesPerChunk < 0
           ? 0
           : maxNetworkAutoRetriesPerChunk > 1
           ? 1
           : maxNetworkAutoRetriesPerChunk;

  final bool networkAutoRetryEnabled;
  final int maxNetworkAutoRetriesPerChunk;
  final Duration retryDelay;

  /// Fixed budgets for one component's format-recovery ladder.
  int get formatRepairAttempts => 1;

  int get formatFreshRetryAttempts => 1;

  /// Minimum completed-word ratio required before a task may be finalized.
  double get minimumSuccessRatio => 0.5;

  bool canAutoRetry({
    required int usedRetries,
    required bool requestDefinitelyNotSent,
  }) {
    return networkAutoRetryEnabled &&
        requestDefinitelyNotSent &&
        usedRetries < maxNetworkAutoRetriesPerChunk;
  }

  GenerationRetryPolicy copyWith({bool? networkAutoRetryEnabled}) {
    return GenerationRetryPolicy(
      networkAutoRetryEnabled:
          networkAutoRetryEnabled ?? this.networkAutoRetryEnabled,
      maxNetworkAutoRetriesPerChunk: maxNetworkAutoRetriesPerChunk,
      retryDelay: retryDelay,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'networkAutoRetryEnabled': networkAutoRetryEnabled,
    'maxNetworkAutoRetriesPerChunk': maxNetworkAutoRetriesPerChunk,
    'retryDelayMilliseconds': retryDelay.inMilliseconds,
  };

  factory GenerationRetryPolicy.fromJson(Map<String, Object?> json) {
    return GenerationRetryPolicy(
      networkAutoRetryEnabled: json['networkAutoRetryEnabled'] as bool? ?? true,
      maxNetworkAutoRetriesPerChunk:
          json['maxNetworkAutoRetriesPerChunk'] as int? ?? 1,
      retryDelay: Duration(
        milliseconds: json['retryDelayMilliseconds'] as int? ?? 8000,
      ),
    );
  }
}
