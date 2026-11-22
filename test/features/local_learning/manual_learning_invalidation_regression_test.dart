import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Task 8 static regression: manual learning invalidation plumbing must stay
/// removed from the local learning feature.
void main() {
  test('local learning sources contain no manual invalidation paths', () {
    const bannedTokens = [
      'learningDataRevisionProvider',
      'LearningDataArea',
      'notifyLearningDataChanged',
      'refreshLearningStateAfterLibraryChange',
      'refreshLearningSessionAfterLibraryChange',
      'flushLibraryChanges',
    ];
    final offenders = <String, String>{};
    for (final entity in Directory(
      'lib/features/local_learning',
    ).listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) {
        continue;
      }
      final source = entity.readAsStringSync();
      for (final token in bannedTokens) {
        if (source.contains(token)) {
          offenders[entity.path] = token;
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: 'Remove manual learning invalidation paths.',
    );
  });
}
