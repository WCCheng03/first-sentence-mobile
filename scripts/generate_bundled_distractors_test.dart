import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/bundled_learning_resources.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_content_sqlite_decoder.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/generated_questions.dart';

void main() {
  test('generate bundled distractor indexes', () async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final indexes = <String, Object>{};
    for (final resource in bundledLearningResources) {
      final bytes = await File(resource.assetPath).readAsBytes();
      final content = await decodeLearningContentSqlite(
        bytes,
        currentDatabaseSchemaVersion: database.schemaVersion,
      );
      final pack = validateLearningContentFile(content).packs.single;
      indexes[resource.assetPath] = {
        'sha256': sha256.convert(bytes).toString(),
        'rows': buildQuestionDistractorIndexes(pack),
      };
    }
    final output = [
      '{',
      for (final (index, entry) in indexes.entries.indexed)
        '  ${jsonEncode(entry.key)}: ${jsonEncode(entry.value)}'
            '${index + 1 == indexes.length ? '' : ','}',
      '}',
      '',
    ];
    await File(bundledDistractorIndexAsset).writeAsString(output.join('\n'));
  }, timeout: const Timeout(Duration(minutes: 3)));
}
