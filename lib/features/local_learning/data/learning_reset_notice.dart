import '../../../core/db/app_database.dart';

/// Reads the one-time v3 reset notice without consuming it.
///
/// Only the schema v10 upgrade writes [learningV3ResetNoticeKey], so a
/// brand-new install never has one and never shows a reset notice.
Future<bool> hasLearningV3ResetNotice(AppDatabase database) async {
  final row =
      await (database.select(database.syncState)
            ..where((table) => table.key.equals(learningV3ResetNoticeKey)))
          .getSingleOrNull();
  return row != null;
}

/// Consumes the one-time v3 reset notice so it is shown only once.
Future<void> consumeLearningV3ResetNotice(AppDatabase database) async {
  await (database.delete(
    database.syncState,
  )..where((table) => table.key.equals(learningV3ResetNoticeKey))).go();
}
