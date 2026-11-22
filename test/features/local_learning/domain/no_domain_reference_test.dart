import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('presentation files contain no user-visible domain copy', () {
    final presentation = Directory('lib/features/local_learning/presentation');
    final offenders = <String>[];
    for (final entity in presentation.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.readAsStringSync().contains('领域')) {
        offenders.add(entity.path);
      }
    }
    expect(offenders, isEmpty, reason: 'Remove legacy domain copy.');
  });

  test('learning declarations have no domain member', () {
    final declarations = <String, String>{
      'LearningWord': 'lib/features/local_learning/domain/learning_models.dart',
      'CanonicalWord':
          'lib/features/local_learning/domain/learning_models.dart',
      'LearningPlan': 'lib/features/local_learning/domain/learning_models.dart',
      'LearningPlanEditorState': 'lib/features/local_learning/application/learning_library_controller.dart',
      'LocalSession': 'lib/features/local_ai/domain/local_ai_models.dart',
      'LearningBackup': 'lib/features/local_learning/domain/backup_codec.dart',
    };
    final sources = <String, String>{};
    for (final name in declarations.keys) {
      final path = declarations[name]!;
      final source = sources.putIfAbsent(
        path,
        () => File(path).readAsStringSync(),
      );
      final body = _classBody(source, name);
      expect(body, isNotNull, reason: '$name declaration must exist');
      expect(
        RegExp(r'(?<![A-Za-z_])domain(?![A-Za-z_])').hasMatch(body!),
        isFalse,
        reason: '$name must not retain a transitional domain member.',
      );
    }
  });

  test('v6 backup model has no public legacy domain record type', () {
    final source = File('lib/features/local_learning/domain/backup_codec.dart')
        .readAsStringSync();
    expect(source.contains('class BackupLearningDomain'), isFalse);
  });

  test('legacy domain taxonomy files are removed', () {
    expect(
      File('lib/features/local_learning/domain/learning_domains.dart')
          .existsSync(),
      isFalse,
    );
    expect(
      File('test/features/local_learning/domain/learning_domains_test.dart')
          .existsSync(),
      isFalse,
    );
  });

  test('physical learning_domains references remain only in v14 migration', () {
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.endsWith('learning_materials_migration_v14.dart')) {
        continue;
      }
      if (entity.readAsStringSync().contains('learning_domains')) {
        offenders.add(entity.path);
      }
    }
    expect(offenders, isEmpty);
  });
}

String? _classBody(String source, String name) {
  final match = RegExp('class $name\\b').firstMatch(source);
  if (match == null) return null;
  final start = source.indexOf('{', match.end);
  if (start < 0) return null;
  var depth = 0;
  for (var index = start; index < source.length; index++) {
    final character = source[index];
    if (character == '{') depth++;
    if (character == '}') {
      depth--;
      if (depth == 0) return source.substring(start, index + 1);
    }
  }
  return null;
}
