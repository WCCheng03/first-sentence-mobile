import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  // Infrastructure providers live in core; learning-side and core sources must
  // not reach back into the local_ai feature assembly to obtain them.
  const monitoredRoots = [
    'lib/core',
    'lib/features/local_learning',
    'lib/features/learning_generation',
  ];

  // Config transfer consumes AI-domain providers on purpose: moving LLM
  // profiles and voice keys is its own job, not an infrastructure shortcut.
  // Learning generation keeps its LLM access for the same reason: generating
  // study material is AI business; only the database provider moved to core.
  const allowedFiles = <String>{
    'lib/features/local_learning/application/config_transfer_providers.dart',
    'lib/features/local_learning/presentation/config_transfer_import_screen.dart',
    'lib/features/local_learning/presentation/config_transfer_export_screen.dart',
    'lib/features/learning_generation/application/learning_generation_providers.dart',
  };

  test('learning and core sources never import local_ai provider assembly', () {
    final offenders = <String>[];
    for (final root in monitoredRoots) {
      final dir = Directory(root);
      if (!dir.existsSync()) continue;
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final normalized = entity.path.replaceAll('\\', '/');
        if (allowedFiles.contains(normalized)) continue;
        final source = entity.readAsStringSync();
        if (RegExp(
          r"""import\s+['"]"""
          r"""[^'"]*local_ai/application/local_ai_providers\.dart"""
          """['"]""",
        ).hasMatch(source)) {
          offenders.add(normalized);
        }
      }
    }

    expect(offenders, isEmpty);
  });
}
