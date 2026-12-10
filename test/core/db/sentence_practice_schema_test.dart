import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';

void main() {
  group('sentence practice schema', () {
    test('schema v25 creates practice tables and indexes', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      expect(db.schemaVersion, 27);
      expect(await db.select(db.sentencePracticeSessions).get(), isEmpty);
      expect(await db.select(db.sentencePracticeItems).get(), isEmpty);
      expect(await db.select(db.sentencePracticeAttempts).get(), isEmpty);
    });

    test(
      'practice schema enforces ownership indexes and no audio fields',
      () async {
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        addTearDown(db.close);
        await db.customSelect('SELECT 1').get();

        Future<Set<String>> columnNames(String table) async {
          final rows = await db.customSelect('PRAGMA table_info($table)').get();
          return rows.map((row) => row.read<String>('name')).toSet();
        }

        Future<Map<String, int>> indexUniqueness(String table) async {
          final rows = await db.customSelect('PRAGMA index_list($table)').get();
          return {
            for (final row in rows)
              row.read<String>('name'): row.read<int>('unique'),
          };
        }

        Future<Map<String, Map<String, Object?>>> foreignKeys(
          String table,
        ) async {
          final rows = await db
              .customSelect('PRAGMA foreign_key_list($table)')
              .get();
          return {
            for (final row in rows)
              row.read<String>('from'): {
                'table': row.read<String>('table'),
                'to': row.read<String>('to'),
                'on_delete': row.read<String>('on_delete'),
              },
          };
        }

        final sessionColumns = await columnNames('sentence_practice_sessions');
        expect(
          sessionColumns,
          containsAll(<String>[
            'id',
            'language_code',
            'language_name',
            'exercise_mode',
            'difficulty',
            'topic',
            'content_source',
            'source_plan_id',
            'question_count',
            'status',
            'created_at',
            'updated_at',
            'completed_at',
          ]),
        );
        final itemColumns = await columnNames('sentence_practice_items');
        expect(
          itemColumns,
          containsAll(<String>[
            'id',
            'session_id',
            'sort_index',
            'exercise_type',
            'prompt_json',
            'status',
            'created_at',
            'completed_at',
          ]),
        );
        final attemptColumns = await columnNames('sentence_practice_attempts');
        expect(
          attemptColumns,
          containsAll(<String>[
            'id',
            'item_id',
            'attempt_number',
            'input_mode',
            'answer_text',
            'reference_viewed_before_attempt',
            'status',
            'feedback_json',
            'created_at',
            'graded_at',
          ]),
        );

        final forbiddenAudioColumns = <String>{
          'audio',
          'audio_path',
          'audio_bytes',
          'relative_path',
          'audio_duration_ms',
          'voice_duration_ms',
          'recording_path',
        };
        expect(sessionColumns.intersection(forbiddenAudioColumns), isEmpty);
        expect(itemColumns.intersection(forbiddenAudioColumns), isEmpty);
        expect(attemptColumns.intersection(forbiddenAudioColumns), isEmpty);

        expect(
          await indexUniqueness('sentence_practice_sessions'),
          containsPair('sentence_practice_sessions_created', 0),
        );
        expect(
          await indexUniqueness('sentence_practice_items'),
          containsPair('sentence_practice_items_session_sort', 1),
        );
        expect(
          await indexUniqueness('sentence_practice_attempts'),
          containsPair('sentence_practice_attempts_item_attempt', 1),
        );

        expect(
          await foreignKeys('sentence_practice_sessions'),
          isEmpty,
          reason: 'sourcePlanId records provenance without owning plan history',
        );
        expect(
          await foreignKeys('sentence_practice_items'),
          containsPair('session_id', {
            'table': 'sentence_practice_sessions',
            'to': 'id',
            'on_delete': 'CASCADE',
          }),
        );
        expect(
          await foreignKeys('sentence_practice_attempts'),
          containsPair('item_id', {
            'table': 'sentence_practice_items',
            'to': 'id',
            'on_delete': 'CASCADE',
          }),
        );
      },
    );
  });
}
